import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../core/ipc/connection_file.dart';
import '../core/ipc/daemon_client.dart';
import '../core/ipc/messages.dart';
import 'daemon_launcher.dart';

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

/// デーモンを起動したあと、繋がるまで試し直す間隔と、諦めるまでの時間。
const launchRetryInterval = Duration(milliseconds: 300);
const launchWaitLimit = Duration(seconds: 5);

/// デーモンとの接続を保ち、切れたら繋ぎ直す。
///
/// デーモンが動いていなければ起動する（[daemonLauncherProvider]）。自動で起動するのは GUI の1回の実行に
/// つき1回だけで、一度繋がった後に切れた場合は起動しない（ユーザーが意図して止めた可能性があるため）。
/// [retry] を押したときは改めて起動を試す。繋がらない間は画面に起動方法を出す。
class DaemonConnectionNotifier extends Notifier<DaemonConnectionState> {
  Timer? _retry;
  Timer? _launchTimeout;
  bool _disposed = false;
  DaemonApi? _api;

  /// 接続を試している最中か（二重に接続しないため）。
  bool _busy = false;

  /// 次に「動いていない」と分かったら起動してよいか。
  bool _mayLaunch = true;

  /// 起動して、繋がるのを待っている最中か。
  bool _launching = false;

  /// 起動がうまくいかなかった理由。繋がるか [retry] するまで案内に添える。
  String? _launchError;

  @override
  DaemonConnectionState build() {
    ref.onDispose(() {
      _disposed = true;
      _retry?.cancel();
      _launchTimeout?.cancel();
      _api?.close();
    });
    scheduleMicrotask(_connect);
    return const DaemonConnectionState(DaemonPhase.connecting);
  }

  /// 今すぐ繋ぎ直す（「再試行」ボタン）。動いていなければ起動も試す。
  void retry() {
    if (state.phase == DaemonPhase.connected || _launching) return;
    _mayLaunch = true;
    _launchError = null;
    state = const DaemonConnectionState(DaemonPhase.connecting);
    // 試行中なら、その結果が「動いていない」だったときに起動する
    if (_busy) return;
    _retry?.cancel();
    _connect();
  }

  Future<void> _connect() async {
    if (_disposed || _busy) return;
    _busy = true;
    try {
      await _attempt();
    } finally {
      _busy = false;
    }
  }

  Future<void> _attempt() async {
    try {
      final api = await ref.read(daemonConnectorProvider)();
      if (_disposed) {
        await api.close();
        return;
      }
      _api = api;
      _mayLaunch = false;
      _endLaunch();
      _launchError = null;
      state = DaemonConnectionState(DaemonPhase.connected, api: api);
      api.done.then((_) {
        if (_disposed || _api != api) return;
        _api = null;
        state = const DaemonConnectionState(DaemonPhase.unavailable, message: 'デーモンとの接続が切れました');
        _schedule();
      });
    } on IpcError catch (e) {
      if (_disposed) return;
      _endLaunch();
      final incompatible = e.code == IpcError.versionMismatch || e.code == IpcError.unauthorized;
      // 応答を返すデーモンが居るので、起動はしない
      if (incompatible) _mayLaunch = false;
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
      await _notRunning('デーモンが起動していません（${e.path} がありません）');
    } on SocketException {
      await _notRunning('デーモンに接続できません（起動していない可能性があります）');
    } catch (e) {
      if (_disposed) return;
      _endLaunch();
      state = DaemonConnectionState(DaemonPhase.unavailable, message: 'デーモンに接続できません: $e');
      _schedule();
    }
  }

  /// デーモンが動いていなかったとき。起動してよければ起動し、待っている間は短い間隔で試し直す。
  Future<void> _notRunning(String reason) async {
    if (_disposed) return;
    if (_mayLaunch) {
      _mayLaunch = false;
      _launching = true;
      state = const DaemonConnectionState(DaemonPhase.connecting);
      try {
        await ref.read(daemonLauncherProvider).launch();
        if (_disposed) return;
        _launchTimeout = Timer(launchWaitLimit, () {
          _launching = false;
          _launchError = 'デーモンを起動しましたが、接続できませんでした';
        });
      } catch (e) {
        if (_disposed) return;
        _launching = false;
        _launchError = '$e';
      }
    }
    if (_launching) {
      _schedule(launchRetryInterval);
      return;
    }
    final error = _launchError;
    state = DaemonConnectionState(DaemonPhase.unavailable, message: error == null ? reason : '$reason\n$error');
    _schedule();
  }

  void _endLaunch() {
    _launching = false;
    _launchTimeout?.cancel();
  }

  void _schedule([Duration delay = reconnectInterval]) {
    if (_disposed) return;
    _retry?.cancel();
    _retry = Timer(delay, _connect);
  }
}

final daemonConnectionProvider = NotifierProvider<DaemonConnectionNotifier, DaemonConnectionState>(
  DaemonConnectionNotifier.new,
);
