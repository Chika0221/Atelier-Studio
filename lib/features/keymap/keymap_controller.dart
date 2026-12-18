import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../core/ipc/messages.dart';
import '../../data/daemon_connection.dart';
import '../../data/keyboard_repository.dart';
import '../../data/keymap_repository.dart';

/// 選択中のキー。
typedef KeyPos = ({int row, int col});

/// キーマップ画面の状態。
class KeymapViewState {
  const KeymapViewState({
    this.loading = false,
    this.data,
    this.error,
    this.layer = 0,
    this.selected,
    this.writing = false,
  });

  final bool loading;
  final KeymapData? data;
  final String? error;
  final int layer;
  final KeyPos? selected;
  final bool writing;

  int? get selectedKeycode {
    final d = data, s = selected;
    if (d == null || s == null) return null;
    return d.keycodeAt(layer, s.row, s.col);
  }

  KeymapViewState copyWith({
    bool? loading,
    KeymapData? data,
    String? error,
    bool clearError = false,
    int? layer,
    KeyPos? selected,
    bool clearSelected = false,
    bool? writing,
    bool clearData = false,
  }) => KeymapViewState(
    loading: loading ?? this.loading,
    data: clearData ? null : (data ?? this.data),
    error: clearError ? null : (error ?? this.error),
    layer: layer ?? this.layer,
    selected: clearSelected ? null : (selected ?? this.selected),
    writing: writing ?? this.writing,
  );
}

/// 書き込みの結果（画面にスナックバーで出す）。
class WriteOutcome {
  const WriteOutcome({required this.ok, required this.message, this.reloaded = false});
  final bool ok;
  final String message;
  final bool reloaded;
}

/// キーマップ画面の状態を持つ。正はキーボードの EEPROM なので、
/// 繋がったとき・Vialモードを抜けたとき・書き込みが食い違ったときに読み直す（上位仕様 6.3）。
class KeymapController extends Notifier<KeymapViewState> {
  StreamSubscription<IpcEvent>? _sub;
  String? _loadedUid;

  @override
  KeymapViewState build() {
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    // 繋がっているキーボードが変わったときだけ作り直す（UID で見分ける）
    final uid = ref.watch(
      keyboardStatusProvider.select((s) => s != null && s.isConnected ? s.keyboard!.keyboardUid : null),
    );
    ref.onDispose(() => _sub?.cancel());

    if (api == null || uid == null) {
      _loadedUid = null;
      return const KeymapViewState();
    }

    _sub = api.events.listen(_onEvent);
    _loadedUid = uid;
    scheduleMicrotask(load);
    return const KeymapViewState(loading: true);
  }

  KeymapRepository? get _repo {
    final api = ref.read(daemonConnectionProvider).api;
    return api == null ? null : KeymapRepository(api);
  }

  void _onEvent(IpcEvent e) {
    switch (e) {
      case KeymapChangedEvent(:final change):
        final d = state.data;
        if (d == null || change.layer >= d.layers || change.row >= d.rows || change.col >= d.cols) return;
        state = state.copyWith(data: d.withKey(change.layer, change.row, change.col, change.keycode));
      case VialModeChanged(:final mode) when !mode.active:
        unawaited(load());
      default:
        break;
    }
  }

  /// キーボードから読み直す。
  Future<void> load() async {
    final repo = _repo;
    if (repo == null || _loadedUid == null) return;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final data = await repo.fetch();
      final layer = state.layer < data.layers ? state.layer : 0;
      final sel = state.selected;
      final keepSel = sel != null && data.layout.keys.any((k) => k.row == sel.row && k.col == sel.col);
      state = state.copyWith(loading: false, data: data, layer: layer, clearSelected: !keepSel);
    } on IpcError catch (e) {
      state = state.copyWith(loading: false, error: e.message);
    } catch (e) {
      state = state.copyWith(loading: false, error: '$e');
    }
  }

  void selectLayer(int layer) => state = state.copyWith(layer: layer);

  void select(KeyPos? pos) => state = pos == null ? state.copyWith(clearSelected: true) : state.copyWith(selected: pos);

  /// 選択中のキーに `keycode` を書く。
  Future<WriteOutcome> write(int keycode) async {
    final repo = _repo, data = state.data, sel = state.selected;
    if (repo == null || data == null || sel == null) {
      return const WriteOutcome(ok: false, message: 'キーボードが繋がっていません');
    }
    final layer = state.layer;
    final expected = data.keycodeAt(layer, sel.row, sel.col);
    state = state.copyWith(writing: true);
    try {
      final r = await repo.setKey(
        SetKeyParams(layer: layer, row: sel.row, col: sel.col, keycode: keycode, expected: expected),
      );
      final current = state.data;
      state = state.copyWith(writing: false, data: current?.withKey(r.layer, r.row, r.col, r.after));
      return WriteOutcome(ok: true, message: r.written ? '書き込みました（読み直して一致を確認済み）' : '既に同じ値でした（書き込みなし）');
    } on IpcError catch (e) {
      state = state.copyWith(writing: false);
      if (e.code == IpcError.conflict || e.code == IpcError.verifyFailed) {
        // 実機と食い違っている。読み直して最新を見せる
        await load();
        return WriteOutcome(ok: false, message: _explain(e), reloaded: true);
      }
      return WriteOutcome(ok: false, message: _explain(e));
    } catch (e) {
      state = state.copyWith(writing: false);
      return WriteOutcome(ok: false, message: '$e');
    }
  }

  String _explain(IpcError e) => switch (e.code) {
    IpcError.conflict => '別の場所（Vial など）で先に変更されていました。読み直したので確認してください',
    IpcError.verifyFailed => '書いた後に読み直した値が一致しませんでした。読み直したので確認してください',
    IpcError.forbiddenKeycode => 'このキーコードは書き込めません（${e.message}）',
    IpcError.vialModeActive => 'Vialモード中は書き込めません',
    IpcError.notConnected => 'キーボードが繋がっていません',
    _ => e.message,
  };
}

final keymapControllerProvider = NotifierProvider<KeymapController, KeymapViewState>(KeymapController.new);
