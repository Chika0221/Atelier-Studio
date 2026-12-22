// チャットパネル: 開閉とウィンドウの 2 通りの扱い、送信、返事とコマンドの表示、承認待ち、止める・新しい会話、
// 起動できない・落ちたときの表示。claude とウィンドウは偽物。
import 'dart:async';
import 'dart:convert';

import 'package:atelier_studio/app/agent_scope.dart';
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/agent/chat/chat_controller.dart';
import 'package:atelier_studio/features/agent/chat/chat_frame.dart';
import 'package:atelier_studio/features/agent/chat/chat_panel.dart';
import 'package:atelier_studio/features/agent/chat/chat_window.dart';
import 'package:atelier_studio/features/agent/chat/claude_launch.dart';
import 'package:atelier_studio/features/agent/chat/claude_process.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../agent_test.dart' show FakeAgentDaemon;

class FakeClaude implements ClaudeProcess {
  final _lines = StreamController<String>();
  final _exit = Completer<int>();
  final written = <Map<String, Object?>>[];
  bool killed = false;

  @override
  String stderrTail = '';

  @override
  Stream<String> get lines => _lines.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  void writeLine(String line) => written.add(jsonDecode(line) as Map<String, Object?>);
  @override
  void kill() {
    killed = true;
    exit(143);
  }

  void emit(Map<String, Object?> json) => _lines.add(jsonEncode(json));

  void exit(int code) {
    if (_exit.isCompleted) return;
    _exit.complete(code);
    _lines.close();
  }

  List<String> get sent => [
    for (final m in written)
      if (m['type'] == 'user') (((m['message'] as Map)['content'] as List).single as Map)['text'] as String,
  ];

  void delta(String text) => emit({
    'type': 'stream_event',
    'event': {
      'type': 'content_block_delta',
      'delta': {'type': 'text_delta', 'text': text},
    },
  });

  void result({bool isError = false}) => emit({'type': 'result', 'subtype': 'success', 'is_error': isError});
}

class FakeWindow implements ChatWindow {
  FakeWindow(this.tester, {this.maximized = false, this.ignores = false, this.screen});
  final WidgetTester tester;
  final bool maximized;

  /// 大きさの変更を聞き入れない（タイル配置）。
  final bool ignores;
  final Size? screen;
  final requests = <Size>[];

  @override
  bool get isMaximized => maximized;
  @override
  Size? screenSize(BuildContext context) => screen ?? const Size(2560, 1440);
  @override
  void resize(Size size) {
    requests.add(size);
    if (!ignores) tester.view.physicalSize = size;
  }
}

class _Harness {
  _Harness(this.tester);
  final WidgetTester tester;
  final daemon = FakeAgentDaemon();
  final processes = <FakeClaude>[];
  final resumes = <String?>[];
  late FakeWindow window;
  ChatProblem? problem;

  FakeClaude get claude => processes.last;

  Future<void> pump({
    Size size = const Size(1120, 760),
    bool maximized = false,
    bool ignores = false,
    Size? screen,
    bool disableAnimations = false,
  }) async {
    window = FakeWindow(tester, maximized: maximized, ignores: ignores, screen: screen);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (disableAnimations) {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          daemonConnectorProvider.overrideWithValue(() async => daemon),
          chatWindowProvider.overrideWithValue(window),
          claudePrepareProvider.overrideWithValue(({String? resume}) async {
            resumes.add(resume);
            if (problem case final p?) throw p;
            return const ClaudeLaunch(executable: 'claude', arguments: [], environment: {}, workingDirectory: '/tmp');
          }),
          claudeLauncherProvider.overrideWithValue((_) async {
            final p = FakeClaude();
            processes.add(p);
            return p;
          }),
        ],
        child: const StudioApp(showTitleBar: false),
      ),
    );
    await settle();
  }

  Future<void> settle([int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<void> open() async {
    await tester.tap(find.byTooltip('AI チャットを開く'));
    await settle(10);
  }

  Future<void> close() async {
    await tester.tap(find.byTooltip('チャットを閉じる'));
    await settle();
  }

  Future<void> send(String text) async {
    await tester.enterText(_input, text);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(2);
  }

  Future<void> unmount() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }
}

final _input = find.descendant(of: find.byType(ChatPanel), matching: find.byType(TextField));

/// アプリ画面（Scaffold）の大きさ。縮小していれば見た目の大きさ。
Rect _appRect(WidgetTester tester) => tester.getRect(find.byType(Scaffold));

void main() {
  testWidgets('フローティングならウィンドウを広げて、アプリ画面の大きさを保つ。閉じたら戻す', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    final before = _appRect(tester).size;

    await h.open();
    expect(h.window.requests, [Size(1120 + chatWindowGrowth.width, 760 + chatWindowGrowth.height)]);
    expect(_appRect(tester).size, before);
    expect(_appRect(tester).topLeft, const Offset(chatFrameWidth, chatFrameWidth));
    expect(tester.getRect(find.byType(ChatPanel)).width, chatPanelWidth);

    await h.close();
    expect(h.window.requests.last, const Size(1120, 760));
    expect(find.byType(ChatPanel), findsNothing);
    expect(_appRect(tester).size, before);
    expect(tester.takeException(), isNull);
    await h.unmount();
  });

  for (final (name, maximized, ignores, screen, requests) in [
    ('最大化している', true, false, null, 0),
    ('画面に収まらない', false, false, const Size(1280, 800), 0),
    ('大きさの変更が聞き入れられない', false, true, null, 2),
  ]) {
    for (final size in const [Size(880, 640), Size(1120, 760)]) {
      testWidgets('$name（${size.width.toInt()}x${size.height.toInt()}）は、アプリ画面を縮めて右に出す', (tester) async {
        final h = _Harness(tester);
        await h.pump(size: size, maximized: maximized, ignores: ignores, screen: screen);
        await h.open();
        expect(h.window.requests.length, requests);
        final app = _appRect(tester);
        final panel = tester.getRect(find.byType(ChatPanel));
        expect(app.right, lessThanOrEqualTo(panel.left + 0.01));
        expect(panel.right, size.width);
        expect(panel.width, inInclusiveRange(chatPanelMinWidth, chatPanelWidth));
        expect(app.bottom, lessThanOrEqualTo(size.height));

        // ページを移り、コマンドと長い返事を出しても崩れない
        await h.send('質問');
        h.claude.emit({
          'type': 'assistant',
          'message': {
            'id': 'm1',
            'content': [
              {
                'type': 'tool_use',
                'id': 't1',
                'name': 'Bash',
                'input': {'command': 'atelier keymap export -o ${'very-long-name' * 8}.yaml'},
              },
            ],
          },
        });
        h.claude.delta('# 見出し\n- ${'長い項目' * 30}\n```\n${'code ' * 30}\n');
        await h.settle();
        await tester.tap(find.text('マクロ'));
        await h.settle();
        expect(tester.takeException(), isNull);

        await h.close();
        expect(_appRect(tester).width, size.width - 8);
        await h.unmount();
      });
    }
  }

  testWidgets('880x640 と 1120x760 で広げて開いても overflow しない', (tester) async {
    for (final size in const [Size(880, 640), Size(1120, 760)]) {
      final h = _Harness(tester);
      await h.pump(size: size);
      await h.open();
      expect(tester.takeException(), isNull);
      await h.unmount();
    }
  });

  testWidgets('パネルのテーマは逆で、AI 操作中の枠はフレームの上を回る。動きを減らす設定では即時に開く', (tester) async {
    final h = _Harness(tester);
    await h.pump(maximized: true, disableAnimations: true);
    await tester.tap(find.byTooltip('AI チャットを開く'));
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(find.byType(ChatPanel)).right, 1120);
    expect(Theme.of(tester.element(find.byType(ChatPanel))).brightness, Brightness.dark);

    h.daemon.emit(
      ApprovalCreatedEvent(
        const Pending(
          id: 'ap-1',
          at: '2026-12-19T12:00:00Z',
          expiresAt: '2026-12-19T12:02:00Z',
          expiresInSecs: 120,
          source: HistorySource.agent,
          method: 'keymap.apply',
          command: 'atelier keymap apply /dev/stdin',
          summary: '1 キー（L0）',
          keyboardUid: '1122334455667788',
          changedCount: 1,
          changes: [KeyDiff(layer: 0, row: 0, col: 0, before: 0x04, after: 0x07)],
          findings: [],
        ),
      ),
    );
    await h.settle();
    final scope = tester.widget<AgentScope>(find.byType(AgentScope).first);
    expect(scope.active, isTrue);
    expect(scope.frameBrightness, Brightness.dark);
    // 枠はウィンドウ全体（パネルを含むフレーム）を囲む
    expect(tester.getSize(find.byType(AgentScope).first), const Size(1120, 760), reason: '枠の外側に余白を作らない');

    // 承認待ちの表示と、ダイアログを開く（アプリ側のテーマ）
    expect(find.text('承認待ちがあります'), findsOneWidget);
    await tester.tap(find.text('承認ダイアログを開く'));
    await h.settle();
    expect(find.text('AI の変更を承認しますか？'), findsOneWidget);
    expect(Theme.of(tester.element(find.text('AI の変更を承認しますか？'))).brightness, Brightness.light);
    await tester.tap(find.text('却下'));
    await h.settle();
    expect(find.text('承認待ちがあります'), findsNothing);
    await h.unmount();
  });

  testWidgets('Enter で送信し、Shift+Enter と変換中の Enter では送らない', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();

    await tester.enterText(_input, 'かな');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await h.settle(2);
    expect(h.processes, isEmpty);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'かな',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await h.settle(2);
    expect(h.processes, isEmpty);

    await h.send('状態を教えて');
    expect(h.claude.sent, ['状態を教えて']);
    expect(tester.widget<TextField>(_input).controller!.text, isEmpty);
    await h.unmount();
  });

  testWidgets('返事は少しずつ出て、コマンドはカードになる。閉じて開いても会話は残る', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    await h.send('状態');
    final c = h.claude;
    c.emit({'type': 'system', 'subtype': 'init', 'session_id': 's-1'});
    c.emit({
      'type': 'assistant',
      'message': {
        'id': 'm1',
        'content': [
          {
            'type': 'tool_use',
            'id': 't1',
            'name': 'Bash',
            'input': {'command': 'atelier status'},
          },
        ],
      },
    });
    await h.settle(2);
    expect(find.text('`atelier status` を実行'), findsOneWidget);
    expect(find.text('実行中'), findsOneWidget);
    c.emit({
      'type': 'user',
      'message': {
        'content': [
          {'type': 'tool_result', 'tool_use_id': 't1', 'content': 'キーボード: connected', 'is_error': false},
        ],
      },
    });
    c.emit({
      'type': 'stream_event',
      'event': {
        'type': 'message_start',
        'message': {'id': 'm2'},
      },
    });
    c.delta('接続');
    await h.settle(2);
    expect(find.text('接続', findRichText: true), findsOneWidget);
    c.delta('されています');
    // まとまった返事は二重に出さない
    c.emit({
      'type': 'assistant',
      'message': {
        'id': 'm2',
        'content': [
          {'type': 'text', 'text': '接続されています'},
        ],
      },
    });
    c.result();
    await h.settle();
    expect(find.text('接続されています', findRichText: true), findsOneWidget);
    expect(find.text('成功'), findsOneWidget);
    expect(find.text('止める'), findsNothing);
    await tester.tap(find.text('`atelier status` を実行'));
    await h.settle();
    expect(find.text('キーボード: connected'), findsOneWidget);

    await h.close();
    await h.open();
    expect(find.text('接続されています', findRichText: true), findsOneWidget);
    expect(h.processes.length, 1);
    await h.unmount();
    expect(c.killed, isTrue, reason: '終了時に子プロセスを止める');
  });

  testWidgets('［止める］は割り込みを送り、［新しい会話］はプロセスを作り直す', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    await h.send('長い話');
    final first = h.claude;
    first.emit({'type': 'system', 'subtype': 'init', 'session_id': 's-1'});
    await tester.tap(find.text('止める'));
    await h.settle(2);
    expect(first.written.last['type'], 'control_request');
    expect((first.written.last['request'] as Map)['subtype'], 'interrupt');
    first.emit({'type': 'result', 'is_error': true, 'terminal_reason': 'aborted_streaming'});
    await h.settle();
    expect(find.text('止めました'), findsOneWidget);
    expect(first.killed, isFalse);

    // 割り込みに返事が無ければプロセスを止め、次の送信は --resume
    await h.send('もう一度');
    await tester.tap(find.text('止める'));
    await h.settle(25);
    expect(first.killed, isTrue);
    await h.send('続き');
    expect(h.processes.length, 2);
    expect(h.resumes.last, 's-1');

    await tester.tap(find.text('新しい会話'));
    await h.settle();
    expect(h.claude.killed, isTrue);
    expect(find.text('続き'), findsNothing);
    await h.send('はじめから');
    expect(h.processes.length, 3);
    expect(h.resumes.last, isNull);
    await h.unmount();
  });

  testWidgets('起動できないときは理由と再試行を出し、直ったら送り直す', (tester) async {
    final h = _Harness(tester)..problem = const ChatProblem(title: '`claude` が見つかりません', next: 'インストールしてください。');
    await h.pump();
    await h.open();
    expect(find.text('`claude` が見つかりません'), findsOneWidget);
    await h.send('こんにちは');
    expect(find.text('インストールしてください。'), findsOneWidget);
    h.problem = const ChatProblem(title: '`atelier` が見つかりません', next: 'ビルドしてください。');
    await tester.tap(find.text('再試行'));
    await h.settle();
    expect(find.text('`atelier` が見つかりません'), findsOneWidget);
    h.problem = null;
    await tester.tap(find.text('再試行'));
    await h.settle();
    expect(h.claude.sent, ['こんにちは']);
    expect(find.text('こんにちは'), findsOneWidget, reason: '発言は重ねない');
    await h.unmount();
  });

  testWidgets('プロセスが落ちたら理由を出し、ログインしていなければ手順を出す', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    await h.send('a');
    h.claude
      ..stderrTail = 'boom'
      ..exit(2);
    await h.settle();
    expect(find.text('`claude` が終了しました（終了コード 2）'), findsOneWidget);
    expect(find.text('boom'), findsOneWidget);

    await tester.tap(find.text('再試行'));
    await h.settle();
    final second = h.claude;
    expect(second.sent, ['a']);
    second.emit({
      'type': 'assistant',
      'error': 'authentication_failed',
      'message': {
        'id': 'm',
        'content': [
          {'type': 'text', 'text': 'Not logged in · Please run /login'},
        ],
      },
    });
    second.result(isError: true);
    await h.settle();
    expect(find.text('Claude Code にログインしていません'), findsOneWidget);
    expect(second.killed, isTrue);
    await tester.tap(find.text('再試行'));
    await h.settle();
    expect(h.claude.sent, ['a']);
    await h.unmount();
  });

  testWidgets('アプリ画面を押すと、キー入力がアプリに戻る', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'chat-input');
    await tester.tapAt(const Offset(400, 300));
    await h.settle(2);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'keymap');
    await h.unmount();
  });

  testWidgets('トーストはアプリ画面の側に出る', (tester) async {
    final h = _Harness(tester);
    await h.pump(maximized: true);
    await h.open();
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold))).showSnackBar(const SnackBar(content: Text('知らせ')));
    await h.settle();
    final toast = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
    expect(toast.right, lessThanOrEqualTo(tester.getRect(find.byType(ChatPanel)).left));
    expect(toast.width, greaterThan(200));
    await h.unmount();
  });

  testWidgets('ウィンドウを動かせる見出し（実アプリと同じ draggable）でもレイアウトが壊れない', (tester) async {
    final daemon = FakeAgentDaemon();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          daemonConnectorProvider.overrideWithValue(() async => daemon),
          claudePrepareProvider.overrideWithValue(
            ({String? resume}) async =>
                const ClaudeLaunch(executable: 'claude', arguments: [], environment: {}, workingDirectory: '/tmp'),
          ),
          claudeLauncherProvider.overrideWithValue((_) async => FakeClaude()),
        ],
        child: const MaterialApp(
          home: Center(
            child: SizedBox(width: 420, height: 700, child: Material(child: ChatPanel(draggable: true))),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('Claude Code'), findsOneWidget);
    expect(tester.getSize(find.byType(TextField)).height, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
