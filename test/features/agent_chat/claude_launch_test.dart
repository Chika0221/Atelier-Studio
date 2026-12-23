// 起動の準備: 引数・環境変数・作業フォルダ（既存のファイルを上書きしない）・見つからないときの理由。
import 'dart:convert';
import 'dart:io';

import 'package:atelier_studio/features/agent/chat/claude_launch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('atelier_chat'));
  tearDown(() => root.deleteSync(recursive: true));

  File executable(String path) {
    final f = File('${root.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    Process.runSync('chmod', ['+x', f.path]);
    return f;
  }

  Map<String, String> env(List<String> path, [Map<String, String> more = const {}]) => {
    'HOME': '${root.path}/home',
    'PATH': [for (final p in path) '${root.path}/$p'].join(':'),
    'CLAUDECODE': '1',
    'ANTHROPIC_BASE_URL': 'https://example.invalid',
    ...more,
  };

  test('引数・環境変数・作業フォルダ', () async {
    final claude = executable('bin/claude');
    executable('bin/atelier');
    final launch = await prepareClaudeLaunch(environment: env(['bin']), searchRoots: const []);

    expect(launch.executable, claude.path);
    final agent = '${root.path}/home/.config/atelier/agent';
    expect(launch.workingDirectory, agent);
    expect(File('$agent/CLAUDE.md').readAsStringSync(), agentClaudeMd);
    expect(File('$agent/.claude/settings.json').readAsStringSync(), agentSettingsJson);

    final args = launch.arguments;
    String after(String flag) => args[args.indexOf(flag) + 1];
    expect(args, containsAll(['-p', '--verbose', '--include-partial-messages', '--strict-mcp-config']));
    expect(after('--input-format'), 'stream-json');
    expect(after('--output-format'), 'stream-json');
    expect(after('--setting-sources'), 'project,local');
    expect(after('--tools'), 'Bash');
    expect(after('--allowedTools'), 'Bash(atelier:*)');
    expect(after('--disallowedTools'), contains('Bash(cat:*)'));
    expect(after('--permission-mode'), 'dontAsk');
    expect(after('--permission-prompts'), 'none');
    expect(args.join(' '), isNot(contains('bypass')));
    expect(args.join(' '), isNot(contains('dangerously')));
    expect(args, isNot(contains('--resume')));
    final settings = jsonDecode(after('--settings')) as Map<String, Object?>;
    expect(
      settings['claudeMdExcludes'],
      containsAll(['${root.path}/home/CLAUDE.md', '${root.path}/home/.claude/**', '${root.path}/home/AGENTS.md']),
    );
    expect(settings['claudeMdExcludes'], isNot(contains('$agent/CLAUDE.md')));
    expect(settings['autoMemoryEnabled'], false);

    expect(launch.environment['ATELIER_AGENT_SESSION'], '1');
    expect(launch.environment['ANTHROPIC_BASE_URL'], 'https://example.invalid');
    expect(launch.environment.containsKey('CLAUDECODE'), isFalse);
    expect(launch.environment.containsKey('ATELIER_CONFIG_DIR'), isFalse);
    expect(launch.environment['PATH'], '${root.path}/bin');
  });

  test('既存のファイルは上書きしない。ATELIER_CONFIG_DIR は絶対パスで引き継ぎ、会話は --resume で続ける', () async {
    executable('bin/claude');
    executable('bin/atelier');
    final config = '${root.path}/config';
    File('$config/agent/CLAUDE.md')
      ..createSync(recursive: true)
      ..writeAsStringSync('手で書いた指示');
    final launch = await prepareClaudeLaunch(
      resume: 's-9',
      environment: env(['bin'], {'ATELIER_CONFIG_DIR': config}),
      searchRoots: const [],
    );
    expect(File('$config/agent/CLAUDE.md').readAsStringSync(), '手で書いた指示');
    expect(launch.environment['ATELIER_CONFIG_DIR'], config);
    expect(launch.arguments.sublist(launch.arguments.length - 2), ['--resume', 's-9']);
  });

  test('atelier が PATH に無ければ、ATELIER_CLI、次にリポジトリの新しい方を PATH の先頭に足す', () async {
    executable('bin/claude');
    final release = executable('repo/daemon/target/release/atelier');
    final debug = executable('repo/daemon/target/debug/atelier');
    release.setLastModifiedSync(DateTime(2026, 1, 1));
    debug.setLastModifiedSync(DateTime(2026, 2, 1));
    final roots = ['${root.path}/repo/build/bundle'];

    var launch = await prepareClaudeLaunch(environment: env(['bin']), searchRoots: roots);
    expect(launch.environment['PATH'], '${debug.parent.path}:${root.path}/bin');

    final other = executable('other/atelier');
    launch = await prepareClaudeLaunch(environment: env(['bin'], {'ATELIER_CLI': other.path}), searchRoots: roots);
    expect(launch.environment['PATH'], '${other.parent.path}:${root.path}/bin');
  });

  test('claude・atelier が無いときは理由と次の手順', () async {
    ChatProblem? problem;
    try {
      await prepareClaudeLaunch(environment: env(['bin']), searchRoots: const []);
    } on ChatProblem catch (p) {
      problem = p;
    }
    expect(problem?.title, contains('claude'));

    executable('bin/claude');
    await expectLater(
      prepareClaudeLaunch(environment: env(['bin']), searchRoots: const []),
      throwsA(isA<ChatProblem>().having((p) => p.title, 'title', contains('atelier'))),
    );
  });
}
