// 起動した `claude` の子プロセス。テストでは偽物に差し替える。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'claude_launch.dart';

abstract interface class ClaudeProcess {
  /// 標準出力の行。プロセスが終わると閉じる。
  Stream<String> get lines;
  Future<int> get exitCode;

  /// 標準エラーの末尾（落ちた理由の表示に使う）。
  String get stderrTail;

  void writeLine(String line);
  void kill();
}

typedef ClaudeLauncher = Future<ClaudeProcess> Function(ClaudeLaunch launch);

class SystemClaudeProcess implements ClaudeProcess {
  SystemClaudeProcess._(this._process) {
    _process.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((chunk) {
      _stderr += chunk;
      if (_stderr.length > 2000) _stderr = _stderr.substring(_stderr.length - 2000);
    });
    // 終了したあとの書き込みのエラーは exitCode の側で扱う
    unawaited(_process.stdin.done.then<void>((_) {}, onError: (_) {}));
  }

  static Future<ClaudeProcess> start(ClaudeLaunch launch) async => SystemClaudeProcess._(
    await Process.start(
      launch.executable,
      launch.arguments,
      workingDirectory: launch.workingDirectory,
      environment: launch.environment,
      includeParentEnvironment: false,
    ),
  );

  final Process _process;
  String _stderr = '';

  @override
  late final Stream<String> lines = _process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  String get stderrTail => _stderr.trim();

  @override
  void writeLine(String line) => _process.stdin.writeln(line);

  @override
  void kill() => _process.kill();
}
