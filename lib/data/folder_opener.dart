import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';

/// フォルダを開けなかった（画面に出す文を持つ）。
class FolderOpenException implements Exception {
  const FolderOpenException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 外部コマンドを起動して終了コードを返す。[arguments] はシェルを通さず、配列のまま渡す。
/// テストでは偽物に差し替えて、実行ファイル名と引数を確かめる。
typedef ProcessRunner = Future<int> Function(String executable, List<String> arguments);

/// OS のファイルマネージャーでフォルダを開く口。テストでは偽物に差し替える。
abstract interface class FolderOpener {
  /// [dir]（絶対パス）を開く。開けなければ [FolderOpenException]。
  Future<void> open(String dir);
}

/// 本物のコマンドを起動する [ProcessRunner]。ファイルマネージャーが居座るときのために、
/// しばらく待って終わらなければ成功とみなす（コマンド自体は動かしたまま）。
Future<int> runProcess(String executable, List<String> arguments) async {
  final p = await Process.start(executable, arguments);
  unawaited(p.stdout.drain<void>());
  unawaited(p.stderr.drain<void>());
  return p.exitCode.timeout(const Duration(seconds: 3), onTimeout: () => 0);
}

/// OS ごとのコマンドでフォルダを開く本物。Linux は `xdg-open`、Windows はエクスプローラー。
class SystemFolderOpener implements FolderOpener {
  const SystemFolderOpener({this.run = runProcess, this.isLinux, this.isWindows});

  final ProcessRunner run;

  /// テスト用の上書き。`null` なら実行中の OS で決める。
  final bool? isLinux;
  final bool? isWindows;

  @override
  Future<void> open(String dir) async {
    if (isWindows ?? Platform.isWindows) return _openWithExplorer(dir);
    if (!(isLinux ?? Platform.isLinux)) {
      throw const FolderOpenException('この OS ではフォルダを開く機能はまだ未対応です');
    }
    final int code;
    try {
      // 引数は配列で渡す（シェルを通さないので、パスの空白や記号がコマンドとして解釈されない）
      code = await run('xdg-open', [dir]);
    } on ProcessException {
      throw const FolderOpenException('xdg-open が見つかりません。xdg-utils を入れてください');
    }
    if (code != 0) {
      throw FolderOpenException('フォルダを開けませんでした（xdg-open が終了コード $code で終了）');
    }
  }

  Future<void> _openWithExplorer(String dir) async {
    try {
      // explorer.exe は開けても終了コード 1 を返すので、終了コードは見ない。
      // `/` 区切りのパスは開けないので `\` にそろえる
      await run('explorer.exe', [dir.replaceAll('/', r'\')]);
    } on ProcessException {
      throw const FolderOpenException('エクスプローラーを起動できません');
    }
  }
}

final folderOpenerProvider = Provider<FolderOpener>((ref) => const SystemFolderOpener());
