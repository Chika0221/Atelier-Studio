import 'dart:io';

import 'package:atelier_studio/data/daemon_launcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late List<(String, List<String>)> started;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('atelier-launcher');
    started = [];
  });
  tearDown(() => dir.delete(recursive: true));

  String path(String name) => '${dir.path}${Platform.pathSeparator}$name';

  SystemDaemonLauncher launcher({Map<String, String> env = const {}, bool isWindows = false}) => SystemDaemonLauncher(
    start: (exe, args) async => started.add((exe, args)),
    environment: env,
    guiExecutable: path('atelier_studio'),
    isWindows: isWindows,
  );

  Matcher launchError(String text) =>
      throwsA(isA<DaemonLaunchException>().having((e) => e.message, 'message', contains(text)));

  test('GUI と同じフォルダのデーモンを起動する', () async {
    await File(path('atelier-daemon')).create();
    await launcher().launch();
    expect(started.single.$1, path('atelier-daemon'));
    expect(started.single.$2, isEmpty);
  });

  test('Windows では .exe を探す', () async {
    await File(path('atelier-daemon.exe')).create();
    await launcher(isWindows: true).launch();
    expect(started.single.$1, path('atelier-daemon.exe'));
  });

  test('ATELIER_DAEMON_PATH を優先する。空なら無視する', () async {
    await File(path('atelier-daemon')).create();
    await File(path('dev-daemon')).create();
    await launcher(env: {'ATELIER_DAEMON_PATH': path('dev-daemon')}).launch();
    await launcher(env: {'ATELIER_DAEMON_PATH': ''}).launch();
    expect(started.map((s) => s.$1), [path('dev-daemon'), path('atelier-daemon')]);
  });

  test('見つからなければ起動せず、理由を返す', () async {
    await expectLater(launcher().launch(), launchError(path('atelier-daemon')));
    await File(path('atelier-daemon')).create();
    await expectLater(
      launcher(env: {'ATELIER_DAEMON_PATH': path('nothing')}).launch(),
      launchError('ATELIER_DAEMON_PATH'),
    );
    expect(started, isEmpty);
  });

  test('起動に失敗したら理由を返す', () async {
    await File(path('atelier-daemon')).create();
    final failing = SystemDaemonLauncher(
      start: (exe, args) async => throw ProcessException(exe, args, 'Permission denied'),
      environment: const {},
      guiExecutable: path('atelier_studio'),
    );
    await expectLater(failing.launch(), launchError('Permission denied'));
  });
}
