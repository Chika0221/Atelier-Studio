// Claude Code を起動する準備（実行ファイル・作業フォルダ・引数・環境変数）。
import 'dart:convert';
import 'dart:io';

import '../../../core/ipc/connection_file.dart';

/// 起動に必要なもの一式。
class ClaudeLaunch {
  const ClaudeLaunch({
    required this.executable,
    required this.arguments,
    required this.environment,
    required this.workingDirectory,
  });

  final String executable;
  final List<String> arguments;
  final Map<String, String> environment;
  final String workingDirectory;
}

/// パネルに出す、続けられない理由と次の手順。
class ChatProblem implements Exception {
  const ChatProblem({required this.title, required this.next, this.detail});
  final String title;
  final String next;
  final String? detail;

  @override
  String toString() => title;
}

/// AI 用フォルダの `CLAUDE.md`（無いときだけ作る）。
const agentClaudeMd = '''
# Atelier Studio の AI 用フォルダ

このフォルダは、Atelier Studio のキーボードを操作するための場所です。

- 最初に `atelier guide` を実行して読み、その内容に従ってください。
- キーマップとマクロの変更は `atelier` CLI で行います。変更は、アプリの承認ダイアログで人が承認してから書き込まれます。
- マクロの実行（`atelier macro test`）も、承認してから実行されます。
- キーボードの操作に関係のない作業はしないでください。
''';

/// AI 用フォルダの `.claude/settings.json`（無いときだけ作る）。
const agentSettingsJson = '''
{
  "permissions": {
    "allow": [
      "Bash(atelier:*)"
    ]
  }
}
''';

/// システムプロンプトに足す文。
const chatSystemPrompt =
    'あなたは Atelier Studio（キーボード設定アプリ）の中のチャットで、キーマップとマクロの変更を手伝います。'
    '使えるのは `atelier` コマンドだけで、ファイルを読み書きするツールはありません。'
    "YAML を渡すときは `atelier keymap diff /dev/stdin <<'EOF'` のようにヒアドキュメントを使ってください（マクロは `atelier macro diff`）。"
    '返事は短い日本語で。';

/// 確認なしで通ってしまう読み取り専用コマンド。`atelier` だけにするために断る。
const _deniedCommands = [
  'ls', 'cat', 'echo', 'printf', 'pwd', 'head', 'tail', 'grep', 'find', 'wc', //
  'which', 'diff', 'stat', 'du', 'cd', 'git', 'docker', 'file',
];

/// 親の Claude Code の中からアプリを起動したときに、子に引き継がない環境変数。
const _parentSessionVariables = [
  'CLAUDECODE',
  'CLAUDE_CODE_ENTRYPOINT',
  'CLAUDE_CODE_SESSION_ID',
  'CLAUDE_CODE_CHILD_SESSION',
  'CLAUDE_CODE_CHILD_NOTES_DIR',
  'CLAUDE_CODE_MESSAGING_SOCKET',
  'CLAUDE_CODE_MESSAGING_TOKEN',
  'CLAUDE_CODE_BRIDGE_SESSION_ID',
  'CLAUDE_CODE_SESSION_ATTENDED',
  'CLAUDE_CODE_EXECPATH',
  'CLAUDE_CODE_SSE_PORT',
  'CLAUDE_CODE_SIMPLE',
  'CLAUDE_EFFORT',
  'CLAUDE_PID',
];

String get _listSeparator => Platform.isWindows ? ';' : ':';

/// `PATH` から実行できるファイルを探す。
String? findOnPath(String name, String path) {
  for (final dir in path.split(_listSeparator)) {
    if (dir.isEmpty) continue;
    for (final candidate in Platform.isWindows ? ['$name.exe', '$name.cmd'] : [name]) {
      final file = File('$dir${Platform.pathSeparator}$candidate');
      final stat = file.statSync();
      if (stat.type != FileSystemEntityType.file) continue;
      if (!Platform.isWindows && stat.mode & 0x49 == 0) continue;
      return file.absolute.path;
    }
  }
  return null;
}

/// `PATH` に無いときの `atelier`。`ATELIER_CLI`、次にリポジトリの `daemon/target` の新しい方。
String? _findAtelierElsewhere(Map<String, String> env, List<String> searchRoots) {
  final name = Platform.isWindows ? 'atelier.exe' : 'atelier';
  final override = env['ATELIER_CLI'];
  if (override != null && override.isNotEmpty) {
    final file = File(override).absolute;
    // 許可の規則が `atelier` という名前を前提にするので、別名のファイルは使わない
    if (file.existsSync() && file.uri.pathSegments.last == name) return file.path;
  }
  for (final root in searchRoots) {
    var dir = Directory(root).absolute;
    while (true) {
      final found = [
        for (final profile in ['release', 'debug']) File('${dir.path}/daemon/target/$profile/$name'),
      ].where((f) => f.existsSync()).toList();
      if (found.isNotEmpty) {
        found.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
        return found.first.path;
      }
      if (dir.parent.path == dir.path) break;
      dir = dir.parent;
    }
  }
  return null;
}

/// AI 用フォルダより上にある指示ファイル（`~/CLAUDE.md` など）とユーザー全体の指示を読ませないための一覧。
List<String> claudeMdExcludes(String agentDir, String? home) {
  final excludes = <String>{};
  var dir = Directory(agentDir).parent;
  while (true) {
    final base = dir.path.endsWith('/') ? dir.path.substring(0, dir.path.length - 1) : dir.path;
    for (final name in const [
      'CLAUDE.md',
      'CLAUDE.local.md',
      'AGENTS.md',
      '.claude/CLAUDE.md',
      '.claude/AGENTS.md',
      '.claude/rules/**',
    ]) {
      excludes.add('$base/$name');
    }
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  if (home != null && home.isNotEmpty) excludes.add('$home/.claude/**');
  return excludes.toList();
}

/// `claude` の起動引数。[resume] があれば、その会話の続きから始める。
List<String> claudeArguments({required List<String> excludes, String? resume}) => [
  // 端末を使わず、1 つのプロセスに JSON で話しかける
  '-p',
  '--input-format', 'stream-json',
  '--output-format', 'stream-json',
  '--verbose',
  '--include-partial-messages',
  // ユーザー全体の設定（hooks・プラグイン・許可・スキル）を読まない。ログインはそのまま使える
  '--setting-sources', 'project,local',
  '--settings', jsonEncode({'claudeMdExcludes': excludes, 'autoMemoryEnabled': false}),
  '--strict-mcp-config',
  '--disable-slash-commands',
  // 道具は Bash だけ。`atelier` 以外は確認せずに断る
  '--tools', 'Bash',
  '--allowedTools', 'Bash(atelier:*)',
  '--disallowedTools', _deniedCommands.map((c) => 'Bash($c:*)').join(','),
  '--permission-mode', 'dontAsk',
  '--permission-prompts', 'none',
  '--append-system-prompt', chatSystemPrompt,
  if (resume != null) ...['--resume', resume],
];

/// AI 用フォルダを用意して、起動の一式を返す。足りないものがあれば [ChatProblem] を投げる。
Future<ClaudeLaunch> prepareClaudeLaunch({
  String? resume,
  Map<String, String>? environment,
  List<String>? searchRoots,
}) async {
  final env = Map<String, String>.of(environment ?? Platform.environment);
  final path = env['PATH'] ?? '';

  final claude = findOnPath('claude', path);
  if (claude == null) {
    throw const ChatProblem(title: '`claude` が見つかりません', next: 'Claude Code をインストールして PATH を通してから、再試行してください。');
  }

  var childPath = path;
  if (findOnPath('atelier', path) == null) {
    final atelier = _findAtelierElsewhere(
      env,
      searchRoots ?? [File(Platform.resolvedExecutable).parent.path, Directory.current.path],
    );
    if (atelier == null) {
      throw const ChatProblem(
        title: '`atelier` が見つかりません',
        next: 'daemon フォルダで `cargo build -p atelier-cli` を実行するか、環境変数 ATELIER_CLI に場所を指定してから、再試行してください。',
      );
    }
    childPath = '${File(atelier).parent.path}$_listSeparator$path';
  }

  final configDir = Directory(atelierConfigDir(env)).absolute.path;
  final agentDir = '$configDir/agent';
  try {
    await Directory('$agentDir/.claude').create(recursive: true);
    for (final (name, content) in const [('CLAUDE.md', agentClaudeMd), ('.claude/settings.json', agentSettingsJson)]) {
      final file = File('$agentDir/$name');
      if (!await file.exists()) await file.writeAsString(content);
    }
  } on FileSystemException catch (e) {
    throw ChatProblem(title: 'AI 用のフォルダを作れません', detail: '$e', next: '$agentDir の権限を確かめて、再試行してください。');
  }

  final excludes = {
    ...claudeMdExcludes(agentDir, env['HOME']),
    // 設定フォルダがシンボリックリンクのときは、実体の上の階層も外す
    ...claudeMdExcludes(await Directory(agentDir).resolveSymbolicLinks(), env['HOME']),
  }.toList();

  for (final name in _parentSessionVariables) {
    env.remove(name);
  }
  env['PATH'] = childPath;
  // AI の書き込みを必ず承認キューに入れる（atelier-cli の caller.rs）
  env['ATELIER_AGENT_SESSION'] = '1';
  if (env['ATELIER_CONFIG_DIR']?.isNotEmpty ?? false) env['ATELIER_CONFIG_DIR'] = configDir;
  env['CLAUDE_CODE_DISABLE_AUTO_MEMORY'] = '1';
  // 承認待ち（既定 120 秒）の途中でコマンドが打ち切られないようにする
  env['BASH_DEFAULT_TIMEOUT_MS'] = '180000';

  return ClaudeLaunch(
    executable: claude,
    arguments: claudeArguments(excludes: excludes, resume: resume),
    environment: env,
    workingDirectory: agentDir,
  );
}
