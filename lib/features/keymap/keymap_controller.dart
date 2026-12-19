import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../core/ipc/messages.dart';
import '../../data/daemon_connection.dart';
import '../../data/keyboard_repository.dart';
import '../../data/keymap_repository.dart';
import 'keymap_draft.dart';

/// 選択中のキー。
typedef KeyPos = ({int row, int col});

/// キーマップ画面の状態。
class KeymapViewState {
  const KeymapViewState({
    this.loading = false,
    this.draft,
    this.error,
    this.layer = 0,
    this.selected,
    this.applying = false,
    this.vialMode = false,
    this.conflicts = const [],
  });

  final bool loading;

  /// 読み込んだ実機（`draft.base`）と、その上の下書き。読めるまでは `null`。
  final KeymapDraft? draft;
  final String? error;
  final int layer;
  final KeyPos? selected;

  /// ［適用］の書き込み中。編集できない。
  final bool applying;

  /// Vialモード中（読み取り専用）。
  final bool vialMode;

  /// 実機が外で変わり、どちらを残すか聞く必要があるキー。
  final List<DraftConflict> conflicts;

  /// 読み込んだ実機のキーマップ。
  KeymapData? get data => draft?.base;

  /// 下書きを編集できるか。
  bool get editable => draft != null && !applying && !vialMode;

  /// 選択中のキーの表示値（下書きがあればその値）。
  int? get selectedKeycode {
    final d = draft, s = selected;
    if (d == null || s == null) return null;
    return d.valueAt(layer, s.row, s.col);
  }

  /// 選択中のキーの実機の値。
  int? get selectedBaseKeycode {
    final d = draft, s = selected;
    if (d == null || s == null) return null;
    return d.base.keycodeAt(layer, s.row, s.col);
  }

  KeymapViewState copyWith({
    bool? loading,
    KeymapDraft? draft,
    String? error,
    bool clearError = false,
    int? layer,
    KeyPos? selected,
    bool clearSelected = false,
    bool? applying,
    bool? vialMode,
    List<DraftConflict>? conflicts,
  }) => KeymapViewState(
    loading: loading ?? this.loading,
    draft: draft ?? this.draft,
    error: clearError ? null : (error ?? this.error),
    layer: layer ?? this.layer,
    selected: clearSelected ? null : (selected ?? this.selected),
    applying: applying ?? this.applying,
    vialMode: vialMode ?? this.vialMode,
    conflicts: conflicts ?? this.conflicts,
  );
}

/// ［適用］の結果（画面にスナックバーで出す）。
class ApplyOutcome {
  const ApplyOutcome({required this.ok, required this.message});
  final bool ok;
  final String message;
}

/// キーマップ画面の状態を持つ。正はキーボードの EEPROM なので、
/// 繋がったとき・Vialモードを抜けたとき・書き込みが食い違ったときに読み直す（上位仕様 6.3）。
///
/// 編集は下書き（[KeymapDraft]）に溜め、［適用］（[apply]）でまとめて書く（上位仕様 7.3.2）。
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
    scheduleMicrotask(() async {
      await _fetchVialMode(api);
      await load();
    });
    return const KeymapViewState(loading: true);
  }

  KeymapRepository? get _repo {
    final api = ref.read(daemonConnectionProvider).api;
    return api == null ? null : KeymapRepository(api);
  }

  Future<void> _fetchVialMode(DaemonApi api) async {
    try {
      final r = await api.request(IpcMethods.vialModeGet);
      state = state.copyWith(vialMode: VialMode.fromJson((r as Map).cast()).active);
    } catch (_) {
      // 古いデーモン・切断。読み取り専用にはしない（書き込みはデーモン側でも弾かれる）
    }
  }

  void _onEvent(IpcEvent e) {
    switch (e) {
      case KeymapChangedEvent(:final change):
        final d = state.draft;
        if (d == null) return;
        final base = d.base;
        if (change.layer >= base.layers || change.row >= base.rows || change.col >= base.cols) return;
        _rebase(base.withKey(change.layer, change.row, change.col, change.keycode));
      case VialModeChanged(:final mode):
        state = state.copyWith(vialMode: mode.active);
        if (!mode.active) unawaited(load());
      default:
        break;
    }
  }

  /// 新しい実機の上に下書きを載せ直す。外で変わった下書きのキーは [KeymapViewState.conflicts] に足す。
  void _rebase(KeymapData newBase, {bool detectConflicts = true}) {
    final d = state.draft;
    if (d == null) {
      state = state.copyWith(draft: KeymapDraft(newBase));
      return;
    }
    final r = d.rebase(newBase, detectConflicts: detectConflicts);
    // まだ答えていない分は残し、同じキーは新しいほうで置き換える
    final keys = {for (final c in r.conflicts) c.key};
    final conflicts = [
      for (final c in state.conflicts)
        if (!keys.contains(c.key) && r.draft.isPending(c.key.layer, c.key.row, c.key.col)) c,
      ...r.conflicts,
    ];
    state = state.copyWith(draft: r.draft, conflicts: conflicts);
  }

  /// キーボードから読み直し、下書きを載せ直す。
  Future<void> load({bool detectConflicts = true}) async {
    final repo = _repo;
    if (repo == null || _loadedUid == null) return;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final data = await repo.fetch();
      final layer = state.layer < data.layers ? state.layer : 0;
      final sel = state.selected;
      final keepSel = sel != null && data.layout.keys.any((k) => k.row == sel.row && k.col == sel.col);
      _rebase(data, detectConflicts: detectConflicts);
      state = state.copyWith(loading: false, layer: layer, clearSelected: !keepSel);
    } on IpcError catch (e) {
      state = state.copyWith(loading: false, error: e.message);
    } catch (e) {
      state = state.copyWith(loading: false, error: '$e');
    }
  }

  void selectLayer(int layer) => state = state.copyWith(layer: layer);

  void select(KeyPos? pos) => state = pos == null ? state.copyWith(clearSelected: true) : state.copyWith(selected: pos);

  /// 選択中のキーに `keycode` を置く（下書きに入るだけ。書き込みは起きない）。
  void edit(int keycode) {
    final d = state.draft, sel = state.selected;
    if (!state.editable || d == null || sel == null) return;
    state = state.copyWith(draft: d.edit((layer: state.layer, row: sel.row, col: sel.col), keycode));
  }

  /// 下書きを1操作戻す。
  void undo() {
    final d = state.draft;
    if (!state.editable || d == null) return;
    final prev = d.undo();
    if (prev == null) {
      _onDraftUndoExhausted();
      return;
    }
    state = state.copyWith(draft: prev);
  }

  /// 下書きを1操作やり直す。
  void redo() {
    final d = state.draft;
    if (!state.editable || d == null) return;
    final next = d.redo();
    if (next != null) state = state.copyWith(draft: next);
  }

  /// 下書きの Undo が尽きたときに呼ばれる。
  ///
  /// 上位仕様 7.3.2 では、ここから「適用済みの履歴」（デーモンの `history.*`）へ続けて遡る。
  /// デーモンの履歴はまだ無いので、今は何もしない。
  void _onDraftUndoExhausted() {}

  /// 下書きを捨てる。
  void discard() {
    final d = state.draft;
    if (d == null || state.applying) return;
    state = state.copyWith(draft: d.discard(), conflicts: const []);
  }

  /// 外で変わったキーの答え。`keepDraft` が false なら実機の値にする。
  void resolveConflicts({required bool keepDraft}) {
    final d = state.draft;
    if (d == null) return;
    state = state.copyWith(
      draft: d.resolve(state.conflicts.map((c) => c.key), keepDraft: keepDraft),
      conflicts: const [],
    );
  }

  /// 下書きをまとめて書き込む（ipc.md §4.7）。
  Future<ApplyOutcome> apply() async {
    final repo = _repo, d = state.draft;
    if (repo == null || d == null) {
      return const ApplyOutcome(ok: false, message: 'キーボードが繋がっていません');
    }
    if (state.applying) return const ApplyOutcome(ok: false, message: '書き込み中です');
    if (state.vialMode) return const ApplyOutcome(ok: false, message: 'Vialモード中は書き込めません');
    if (d.isEmpty) return const ApplyOutcome(ok: true, message: '未適用の変更はありません');

    final changes = d.toChanges();
    state = state.copyWith(applying: true);
    try {
      final r = await repo.apply(changes);
      // 書けた値を実機として取り込み、下書きと Undo を空にする
      var base = state.draft!.base;
      for (final c in r.changes) {
        base = base.withKey(c.layer, c.row, c.col, c.after);
      }
      state = state.copyWith(applying: false, draft: KeymapDraft(base), conflicts: const []);
      final written = r.changes.where((c) => c.written).length;
      return ApplyOutcome(
        ok: true,
        message: written == r.changes.length
            ? '$written キーを書き込みました（読み直して一致を確認済み）'
            : '$written キーを書き込みました（${r.changes.length - written} キーは既に同じ値でした）',
      );
    } on IpcError catch (e) {
      state = state.copyWith(applying: false);
      switch (e.code) {
        case IpcError.conflict:
          // 何も書かれていない。読み直して載せ直す（食い違ったキーは conflicts で聞く）
          await load();
          return ApplyOutcome(ok: false, message: _explain(e));
        case IpcError.verifyFailed || IpcError.deviceError:
          return _afterPartialFailure(e, changes.length);
        default:
          return ApplyOutcome(ok: false, message: _explain(e));
      }
    } catch (e) {
      state = state.copyWith(applying: false);
      return ApplyOutcome(ok: false, message: '$e');
    }
  }

  /// 途中で止まったとき。書けた分を実機として取り込み、読み直す。残りは下書きに残る。
  Future<ApplyOutcome> _afterPartialFailure(IpcError e, int total) async {
    final data = e.data;
    final partial = data == null ? null : ApplyPartialData.fromJson(data);
    final d = state.draft;
    if (partial != null && d != null) {
      var base = d.base;
      for (final c in partial.applied) {
        base = base.withKey(c.layer, c.row, c.col, c.after);
      }
      // 自分が書いた結果なので「外で変わった」とは扱わない
      _rebase(base, detectConflicts: false);
    }
    await load(detectConflicts: false);
    final done = partial?.applied.length;
    final where = partial == null
        ? ''
        : 'レイヤー ${partial.failed.layer} の (${partial.failed.row}, ${partial.failed.col}) で';
    final reason = e.code == IpcError.verifyFailed ? '書いた後に読み直した値が一致しませんでした' : 'キーボードとの通信に失敗しました';
    return ApplyOutcome(
      ok: false,
      message: done == null
          ? '$reason。読み直したので、下書きに残ったキーを確認してください'
          : '$where止まりました（$reason）。$total キー中 $done キーは処理済みで、残りは下書きに残しています',
    );
  }

  String _explain(IpcError e) => switch (e.code) {
    IpcError.conflict => '別の場所（Vial など）で先に変更されていたキーがあったので、何も書き込んでいません。読み直しました',
    IpcError.forbiddenKeycode => '書き込めないキーコードが含まれています（${e.message}）。何も書き込んでいません',
    IpcError.vialModeActive => 'Vialモード中は書き込めません',
    IpcError.notConnected => 'キーボードが繋がっていません',
    IpcError.unknownMethod => 'デーモンが古いため［適用］できません。デーモンを更新してください',
    _ => e.message,
  };
}

final keymapControllerProvider = NotifierProvider<KeymapController, KeymapViewState>(KeymapController.new);
