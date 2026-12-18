import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../core/ipc/connection_file.dart';
import '../core/ipc/daemon_client.dart';
import '../core/ipc/messages.dart';

/// デーモンへの口。画面・状態はこれだけを見る（テストでは偽物に差し替える）。
abstract interface class DaemonApi {
  Future<Object> request(String method, [Map<String, Object?> params]);
  Stream<IpcEvent> get events;
  Future<void> get done;
  String get daemonVersion;
  Future<void> close();
}

class _ClientApi implements DaemonApi {
  _ClientApi(this._c);
  final DaemonClient _c;
  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) => _c.request(method, params);
  @override
  Stream<IpcEvent> get events => _c.events;
  @override
  Future<void> get done => _c.done;
  @override
  String get daemonVersion => _c.daemonVersion;
  @override
  Future<void> close() => _c.close();
}

/// 接続を作る関数。テストで差し替える。
typedef DaemonConnector = Future<DaemonApi> Function();

final daemonConnectorProvider = Provider<DaemonConnector>((ref) {
  return () async => _ClientApi(await DaemonClient.connect(await readConnectionFile()));
});

/// 接続の段階。
enum DaemonPhase {
  /// 接続を試している。
  connecting,

  /// 繋がっている（hello 済み）。
  connected,

  /// デーモンが動いていない（接続ファイルが無い・繋がらない）。しばらくして試し直す。
  unavailable,

  /// トークン・バージョンが合わない。デーモンを再起動 / 更新するまで直らない。
  incompatible,
}

class DaemonConnectionState {
  const DaemonConnectionState(this.phase, {this.api, this.message});
  final DaemonPhase phase;
  final DaemonApi? api;
  final String? message;
}

/// 再接続の間隔。
const reconnectInterval = Duration(seconds: 3);

/// デーモンとの接続を保ち、切れたら繋ぎ直す。
///
/// デーモンの自動起動（docs/directory-structure.md の daemon_launcher.dart）はまだ作っていない。
/// 繋がらない間は画面に起動方法を出す。
class DaemonConnectionNotifier extends Notifier<DaemonConnectionState> {
  Timer? _retry;
  bool _disposed = false;
  DaemonApi? _api;

  @override
  DaemonConnectionState build() {
    ref.onDispose(() {
      _disposed = true;
      _retry?.cancel();
      _api?.close();
    });
    scheduleMicrotask(_connect);
    return const DaemonConnectionState(DaemonPhase.connecting);
  }

  /// 今すぐ繋ぎ直す（「再試行」ボタン）。
  void retry() {
    _retry?.cancel();
    if (state.phase == DaemonPhase.connected) return;
    state = const DaemonConnectionState(DaemonPhase.connecting);
    _connect();
  }

  Future<void> _connect() async {
    if (_disposed) return;
    try {
      final api = await ref.read(daemonConnectorProvider)();
      if (_disposed) {
        await api.close();
        return;
      }
      _api = api;
      state = DaemonConnectionState(DaemonPhase.connected, api: api);
      api.done.then((_) {
        if (_disposed || _api != api) return;
        _api = null;
        state = const DaemonConnectionState(DaemonPhase.unavailable, message: 'デーモンとの接続が切れました');
        _schedule();
      });
    } on IpcError catch (e) {
      final incompatible = e.code == IpcError.versionMismatch || e.code == IpcError.unauthorized;
      state = DaemonConnectionState(
        incompatible ? DaemonPhase.incompatible : DaemonPhase.unavailable,
        message: switch (e.code) {
          IpcError.versionMismatch => 'デーモンとアプリのバージョンが合いません（${e.message}）。どちらかを更新してください',
          IpcError.unauthorized => '接続ファイルのトークンが合いません。デーモンを再起動してください',
          _ => e.message,
        },
      );
      // トークン不一致は再起動したデーモンなら直るので、間隔をあけて試し直す
      if (e.code == IpcError.unauthorized || !incompatible) _schedule();
    } on ConnectionFileMissing catch (e) {
      state = DaemonConnectionState(DaemonPhase.unavailable, message: 'デーモンが起動していません（${e.path} がありません）');
      _schedule();
    } on SocketException {
      state = const DaemonConnectionState(DaemonPhase.unavailable, message: 'デーモンに接続できません（起動していない可能性があります）');
      _schedule();
    } catch (e) {
      state = DaemonConnectionState(DaemonPhase.unavailable, message: 'デーモンに接続できません: $e');
      _schedule();
    }
  }

  void _schedule() {
    if (_disposed) return;
    _retry?.cancel();
    _retry = Timer(reconnectInterval, _connect);
  }
}

final daemonConnectionProvider = NotifierProvider<DaemonConnectionNotifier, DaemonConnectionState>(
  DaemonConnectionNotifier.new,
);
