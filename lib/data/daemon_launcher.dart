import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';

/// デーモンを起動できなかった（画面に出す文を持つ）。
class DaemonLaunchException implements Exception {
  const DaemonLaunchException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 外部プログラムを GUI から切り離して起動する。[arguments] はシェルを通さず、配列のまま渡す。
/// テストでは偽物に差し替えて、実行ファイル名と引数を確かめる。
typedef DetachedStarter = Future<void> Function(String executable, List<String> arguments);

/// 常駐デーモンを起動する口。テストでは偽物に差し替える。
abstract interface class DaemonLauncher {
  /// 起動する（接続できるようになるまでは待たない）。起動できなければ [DaemonLaunchException]。
  Future<void> launch();
}

/// 本物のプロセスを起動する [DetachedStarter]。`detached` なので、GUI を閉じても動き続ける。
Future<void> startDetached(String executable, List<String> arguments) async {
  await Process.start(executable, arguments, mode: ProcessStartMode.detached);
}

/// デーモンの実行ファイルを探して起動する本物。
///
/// 環境変数 `ATELIER_DAEMON_PATH`（空でなければ）→ GUI の実行ファイルと同じフォルダの順に探す。
/// すでに動いているデーモンがあれば、起動した方はすぐに終わる（二重起動はデーモン側で防ぐ）。
class SystemDaemonLauncher implements DaemonLauncher {
  const SystemDaemonLauncher({this.start = startDetached, this.environment, this.guiExecutable, this.isWindows});

  final DetachedStarter start;

  /// テスト用の上書き。`null` なら実行中の環境を使う。
  final Map<String, String>? environment;
  final String? guiExecutable;
  final bool? isWindows;

  @override
  Future<void> launch() async {
    final path = await _find();
    try {
      await start(path, const []);
    } on ProcessException catch (e) {
      throw DaemonLaunchException('デーモンを起動できません（$path: ${e.message}）');
    }
  }

  Future<String> _find() async {
    final override = (environment ?? Platform.environment)['ATELIER_DAEMON_PATH'];
    if (override != null && override.isNotEmpty) {
      // 指定があるときは、無くても同じフォルダのものに切り替えない（指定の間違いに気づけるように）
      final file = File(override).absolute;
      if (await file.exists()) return file.path;
      throw DaemonLaunchException('ATELIER_DAEMON_PATH のファイルがありません（$override）');
    }
    final name = (isWindows ?? Platform.isWindows) ? 'atelier-daemon.exe' : 'atelier-daemon';
    final dir = File(guiExecutable ?? Platform.resolvedExecutable).parent.path;
    final file = File('$dir${Platform.pathSeparator}$name');
    if (await file.exists()) return file.path;
    throw DaemonLaunchException('デーモンの実行ファイルがありません（${file.path}）');
  }
}

final daemonLauncherProvider = Provider<DaemonLauncher>((ref) => const SystemDaemonLauncher());
