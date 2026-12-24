import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../core/ipc/messages.dart';
import 'daemon_connection.dart';

/// 音量画面の状態。
class AudioViewState {
  const AudioViewState({
    this.apps = const [],
    this.loading = true,
    this.error,
    this.writeError,
    this.overrides = const {},
  });

  /// デーモンから最後に届いた一覧。
  final List<AudioApp> apps;
  final bool loading;

  /// 一覧を読めない理由。
  final IpcError? error;

  /// 直前の書き込みの失敗。
  final IpcError? writeError;

  /// つまみを操作中・送信中のアプリ（id → 画面に出す音量）。届いた一覧より優先する。
  final Map<String, int> overrides;

  int volumeOf(AudioApp app) => overrides[app.id] ?? app.volume;

  AudioViewState _copy({
    List<AudioApp>? apps,
    Map<String, int>? overrides,
    IpcError? writeError,
    bool clearWriteError = false,
  }) => AudioViewState(
    apps: apps ?? this.apps,
    loading: loading,
    error: error,
    writeError: clearWriteError ? null : writeError ?? this.writeError,
    overrides: overrides ?? this.overrides,
  );
}

/// 再生中のアプリの音量（ipc.md §4.32〜§4.34・§5.11）。
///
/// スライダーの送信は、前の応答を待つ間の値を捨てて最後の1つだけ送る（間引き。最後の値は必ず届く）。
class AudioNotifier extends Notifier<AudioViewState> {
  StreamSubscription<IpcEvent>? _sub;
  final _dragging = <String>{};
  final _sending = <String>{};

  /// 送信を待っている最新の値。
  final _pending = <String, int>{};

  @override
  AudioViewState build() {
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    ref.onDispose(() => _sub?.cancel());
    _dragging.clear();
    _sending.clear();
    _pending.clear();
    if (api == null) return const AudioViewState();
    _sub = api.events.listen((e) {
      if (e is AudioChangedEvent) _apply(e.state);
    });
    unawaited(_fetch(api));
    return const AudioViewState();
  }

  void _apply(AudioState s) {
    state = AudioViewState(
      apps: s.apps,
      loading: false,
      error: s.error,
      writeError: state.writeError,
      overrides: state.overrides,
    );
  }

  Future<void> _fetch(DaemonApi api) async {
    try {
      final r = await api.request(IpcMethods.audioList);
      if (!ref.mounted) return;
      _apply(AudioState.fromJson((r as Map).cast()));
    } on IpcError catch (e) {
      if (!ref.mounted) return;
      _apply(AudioState(apps: const [], error: e));
    } catch (_) {
      // 切断は daemonConnectionProvider が扱う
    }
  }

  /// 読み直す（「再試行」ボタン）。
  Future<void> refresh() async {
    final api = ref.read(daemonConnectionProvider).api;
    if (api == null) return;
    state = state._copy(clearWriteError: true);
    await _fetch(api);
  }

  void beginDrag(String id) => _dragging.add(id);

  /// つまみが動いた。
  void setVolume(String id, int volume) {
    if (state.overrides[id] == volume) return;
    state = state._copy(overrides: {...state.overrides, id: volume}, clearWriteError: true);
    _pending[id] = volume;
    if (!_sending.contains(id)) unawaited(_send(id));
  }

  void endDrag(String id) {
    _dragging.remove(id);
    _release(id);
  }

  Future<void> _send(String id) async {
    final api = ref.read(daemonConnectionProvider).api;
    if (api == null) return;
    _sending.add(id);
    // 待っている間に来た値は _pending の1つに上書きされる
    for (var volume = _pending.remove(id); volume != null; volume = _pending.remove(id)) {
      final ok = await _write(api, IpcMethods.audioSetVolume, {'id': id, 'volume': volume});
      if (!ref.mounted || ref.read(daemonConnectionProvider).api != api) return;
      if (!ok) _pending.remove(id);
    }
    _sending.remove(id);
    _release(id);
  }

  /// 操作も送信も終わったら、届いた一覧の値に戻す。
  void _release(String id) {
    if (_dragging.contains(id) || _sending.contains(id) || !state.overrides.containsKey(id)) return;
    state = state._copy(overrides: {...state.overrides}..remove(id));
  }

  Future<void> setMute(String id, bool muted) async {
    final api = ref.read(daemonConnectionProvider).api;
    if (api == null) return;
    state = state._copy(clearWriteError: true);
    await _write(api, IpcMethods.audioSetMute, {'id': id, 'muted': muted});
  }

  /// 書き込んで、返ってきた値を一覧に反映する。失敗したら理由を残して読み直す。
  Future<bool> _write(DaemonApi api, String method, Map<String, Object?> params) async {
    try {
      final r = await api.request(method, params);
      if (!ref.mounted) return false;
      final app = AudioApp.fromJson((r as Map).cast());
      state = state._copy(apps: [for (final a in state.apps) a.id == app.id ? app : a]);
      return true;
    } on IpcError catch (e) {
      if (!ref.mounted) return false;
      state = state._copy(writeError: e);
      await _fetch(api);
      return false;
    } catch (_) {
      return false;
    }
  }
}

final audioProvider = NotifierProvider<AudioNotifier, AudioViewState>(AudioNotifier.new);
