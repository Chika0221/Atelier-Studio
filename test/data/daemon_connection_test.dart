import 'dart:async';
import 'dart:io';

import 'package:atelier_studio/core/ipc/connection_file.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/data/daemon_launcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class _Api implements DaemonApi {
  final closed = Completer<void>();
  @override
  Future<void> get done => closed.future;
  @override
  Stream<IpcEvent> get events => const Stream.empty();
  @override
  String get daemonVersion => '0.1.0';
  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async => const <String, Object?>{};
  @override
  Future<void> close() async {
    if (!closed.isCompleted) closed.complete();
  }
}

class _Launcher implements DaemonLauncher {
  int count = 0;
  String? error;
  void Function()? onLaunch;

  @override
  Future<void> launch() async {
    count++;
    if (error != null) throw DaemonLaunchException(error!);
    onLaunch?.call();
  }
}

/// 接続先の状態を切り替えられる偽のデーモン。
class _Env {
  Object? failure = const ConnectionFileMissing('/tmp/x/daemon.json');
  _Api? api;
  int connects = 0;
  final launcher = _Launcher();

  late final container = ProviderContainer(
    overrides: [
      daemonConnectorProvider.overrideWithValue(() async {
        connects++;
        final f = failure;
        if (f != null) throw f;
        return api = _Api();
      }),
      daemonLauncherProvider.overrideWithValue(launcher),
    ],
  );

  DaemonConnectionState get state => container.read(daemonConnectionProvider);
  void retry() => container.read(daemonConnectionProvider.notifier).retry();

  Future<void> start(WidgetTester tester) async {
    addTearDown(container.dispose);
    container.listen(daemonConnectionProvider, (_, _) {});
    await tester.pump();
  }
}

/// [total] だけ、細かく時間を進める。
Future<void> _elapse(WidgetTester tester, Duration total) async {
  for (var t = Duration.zero; t < total; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('動いていなければ起動して接続する', (tester) async {
    final env = _Env();
    await env.start(tester);
    expect(env.launcher.count, 1);
    expect(env.state.phase, DaemonPhase.connecting);
    env.failure = null;
    await tester.pump(launchRetryInterval);
    expect(env.state.phase, DaemonPhase.connected);
  });

  testWidgets('起動しても繋がらなければ unavailable にして、起動は繰り返さない', (tester) async {
    final env = _Env()..failure = const SocketException('refused');
    await env.start(tester);
    await _elapse(tester, const Duration(seconds: 4));
    expect(env.state.phase, DaemonPhase.connecting);
    await _elapse(tester, const Duration(seconds: 3));
    expect(env.state.phase, DaemonPhase.unavailable);
    expect(env.state.message, contains('起動しましたが'));

    final before = env.connects;
    await _elapse(tester, const Duration(seconds: 9));
    expect(env.connects - before, 3);
    expect(env.launcher.count, 1);
  });

  testWidgets('起動できなければ理由を出し、以後は自動で起動しない', (tester) async {
    final env = _Env()..launcher.error = '実行ファイルがありません';
    await env.start(tester);
    expect(env.state.phase, DaemonPhase.unavailable);
    expect(env.state.message, contains('実行ファイルがありません'));
    await _elapse(tester, const Duration(seconds: 7));
    expect(env.state.message, contains('実行ファイルがありません'));
    expect(env.launcher.count, 1);
  });

  testWidgets('切断後は自動で起動しないが、retry では起動する', (tester) async {
    final env = _Env()..failure = null;
    await env.start(tester);
    expect(env.state.phase, DaemonPhase.connected);

    env.failure = const SocketException('refused');
    await env.api!.close();
    await _elapse(tester, const Duration(seconds: 7));
    expect(env.state.phase, DaemonPhase.unavailable);
    expect(env.launcher.count, 0);

    env.launcher.onLaunch = () => env.failure = null;
    env.retry();
    env.retry();
    env.retry();
    await tester.pump();
    env.retry();
    await tester.pump(launchRetryInterval);
    expect(env.launcher.count, 1);
    expect(env.state.phase, DaemonPhase.connected);
  });

  testWidgets('起動を待っている間の retry は二重に起動しない', (tester) async {
    final env = _Env();
    await env.start(tester);
    env.retry();
    await tester.pump(launchRetryInterval);
    env.retry();
    await _elapse(tester, const Duration(seconds: 9));
    expect(env.launcher.count, 1);
    env.retry();
    await tester.pump();
    expect(env.launcher.count, 2);
  });

  for (final code in [IpcError.versionMismatch, IpcError.unauthorized]) {
    testWidgets('$code では起動しない', (tester) async {
      final env = _Env()..failure = IpcError(code, 'ng');
      await env.start(tester);
      expect(env.state.phase, DaemonPhase.incompatible);
      env.retry();
      await _elapse(tester, const Duration(seconds: 4));
      expect(env.launcher.count, 0);
    });
  }

  testWidgets('dispose 後は試し直さない', (tester) async {
    final env = _Env();
    await env.start(tester);
    env.container.dispose();
    final before = env.connects;
    await _elapse(tester, const Duration(seconds: 7));
    expect(env.connects, before);
    expect(tester.takeException(), isNull);
  });
}
