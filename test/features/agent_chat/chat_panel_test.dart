// チャットパネル: 開閉と並び方、提案の承認（広げた面・たたんだカード）、送信、返事とコマンドの表示、
// 止める・新しい会話、起動できない・落ちたときの表示。claude は偽物。
import 'dart:async';
import 'dart:convert';

import 'package:atelier_studio/app/app_icons.dart';
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/agent/chat/chat_controller.dart';
import 'package:atelier_studio/features/agent/chat/chat_layout.dart';
import 'package:atelier_studio/features/agent/chat/chat_panel.dart';
import 'package:atelier_studio/features/agent/chat/claude_launch.dart';
import 'package:atelier_studio/features/agent/chat/claude_process.dart';
import 'package:atelier_studio/features/keymap/widgets/keyboard_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/menu.dart';

import '../agent_test.dart' show FakeAgentDaemon;

/// 承認した書き込みが、承認の番号つきで履歴に載るデーモン。
class _ApprovedHistoryDaemon extends FakeAgentDaemon {
  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    if (method == IpcMethods.historyList && calls.any((c) => c.$1 == IpcMethods.approvalApprove)) {
      calls.add((method, params));
      return const HistoryListResult(
        keyboardUid: _uid,
        cursor: 1,
        entries: [
          HistorySummary(
            id: 1,
            at: '2026-12-19T12:00:00+09:00',
            source: HistorySource.agent,
            target: 'keymap',
            summary: '1 キー',
            changedCount: 1,
            changes: [KeyDiff(layer: 0, row: 0, col: 0, before: 0x04, after: 0x07)],
            approval: 'ap-1',
          ),
        ],
      ).toJson();
    }
    if (method == IpcMethods.historyUndo) {
      calls.add((method, params));
      return const HistoryMoveResult(
        cursor: 0,
        keymap: KeymapState(
          layers: 1,
          rows: 1,
          cols: 3,
          keymap: [
            [
              [0x08, 0x05, 0x06],
            ],
          ],
        ),
      ).toJson();
    }
    return super.request(method, params);
  }
}

const _uid = '1122334455667788';

Pending _pending({
  String uid = _uid,
  List<Finding> findings = const [],
  List<KeyDiff> changes = const [KeyDiff(layer: 0, row: 0, col: 0, before: 0x04, after: 0x07)],
}) => Pending(
  id: 'ap-1',
  at: '2026-12-19T12:00:00Z',
  expiresAt: '2026-12-19T12:02:00Z',
  expiresInSecs: 120,
  source: HistorySource.agent,
  method: 'keymap.apply',
  command: 'atelier keymap apply /dev/stdin',
  summary: 'AI がキーマップを 1 キー変更しようとしています',
  keyboardUid: uid,
  changedCount: changes.length,
  changes: changes,
  findings: findings,
);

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

class _Harness {
  _Harness(this.tester, {FakeAgentDaemon? daemon}) : daemon = daemon ?? FakeAgentDaemon();
  final WidgetTester tester;
  final FakeAgentDaemon daemon;
  final processes = <FakeClaude>[];
  final resumes = <String?>[];
  ChatProblem? problem;

  FakeClaude get claude => processes.last;

  Future<void> pump({Size size = const Size(1120, 760), bool disableAnimations = false}) async {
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

  Future<void> propose([Pending? pending]) async {
    daemon.emit(ApprovalCreatedEvent(pending ?? _pending()));
    await settle(10);
  }

  bool called(String method) => daemon.calls.any((c) => c.$1 == method);

  Future<void> unmount() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }
}

final _input = find.descendant(of: find.byType(ChatPanel), matching: find.byType(TextField));

final _surface = find.byKey(const ValueKey('proposal-surface'));
final _keyboard = find.byType(KeyboardView);
final _changeRows = find.byWidgetPredicate(
  (w) => switch (w.key) {
    ValueKey<String>(:final value) => value.startsWith('change-'),
    _ => false,
  },
);

void main() {
  testWidgets('開くと右にパネルが並び、画面はその分だけ狭くなる。閉じると戻る', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    final before = tester.getRect(_keyboard);

    await h.open();
    final panel = tester.getRect(find.byType(ChatPanel));
    expect(panel.width, chatPanelWidth);
    expect(panel.right, 1100);
    expect(panel.bottom, 740);
    expect(tester.getRect(_keyboard).right, lessThan(panel.left));
    expect(tester.view.physicalSize, const Size(1120, 760), reason: 'ウィンドウは広げない');
    expect(Theme.of(tester.element(find.byType(ChatPanel))).brightness, Brightness.light, reason: '画面と同じテーマ');

    await h.close();
    expect(find.byType(ChatPanel), findsNothing);
    expect(tester.getRect(_keyboard), before);
    await h.unmount();
  });

  for (final size in const [Size(880, 640), Size(1120, 760)]) {
    testWidgets('${size.width.toInt()}x${size.height.toInt()} で長い返事と提案を出し、画面を移っても overflow しない', (tester) async {
      final h = _Harness(tester);
      await h.pump(size: size);
      await h.open();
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
      await h.propose(
        _pending(
          findings: const [Finding(guard: 'G3', code: 'x', message: 'Esc が無くなります', blocking: false)],
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('マクロ'));
      await h.settle();
      expect(tester.takeException(), isNull);
      await h.close();
      await h.unmount();
    });
  }

  testWidgets('提案が届くと配列図の下へ広がり、変わるキーが並ぶ。［適用する］で承認し、［元に戻す］は下書きにする', (tester) async {
    final h = _Harness(tester, daemon: _ApprovedHistoryDaemon());
    await h.pump(size: const Size(1440, 900));
    await h.open();
    expect(_surface, findsNothing);

    await h.propose();
    expect(_surface, findsOneWidget);
    expect(find.text('キーの変更'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('proposal-count'))).data, '1');
    expect(_changeRows, findsOneWidget);
    expect(find.text('KC_D'), findsOneWidget);
    expect(find.text('AI の提案・1 キー（まだ書き込んでいません）'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_A → KC_D（AI の提案）'), findsOneWidget);
    expect(find.text('承認待ち'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '適用する'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '取り消す'), findsOneWidget);
    expect(tester.getSize(find.widgetWithText(FilledButton, '適用する')).height, 56);
    expect(tester.getSize(find.widgetWithText(FilledButton, '取り消す')), const Size(104, 56));
    expect(find.text('左で確かめる'), findsNothing);
    expect(find.text('AI が操作中'), findsNothing, reason: '周回する枠は出さない');
    // 帯は入力欄のすぐ上、面は配列図の下
    expect(tester.getRect(find.text('適用する')).bottom, lessThan(tester.getRect(_input).top));
    expect(tester.getRect(find.text('キーの変更')).top, greaterThan(tester.getRect(_keyboard).bottom));

    await tester.tap(find.text('適用する'));
    await h.settle(8);
    expect(h.daemon.calls.any((c) => c.$1 == IpcMethods.approvalApprove && c.$2['id'] == 'ap-1'), isTrue);
    expect(_surface, findsNothing);
    expect(find.text('1 キーを書き込みました'), findsOneWidget);
    final toast = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
    expect(toast.right, lessThanOrEqualTo(tester.getRect(find.byType(ChatPanel)).left), reason: 'トーストは画面の側');

    await tester.tap(find.text('元に戻す'));
    await h.settle(8);
    expect(h.called(IpcMethods.historyUndo), isTrue);
    expect(h.called(IpcMethods.keymapApply), isFalse, reason: '下書きにするだけ');
    expect(find.byTooltip('(0, 0)  KC_E（未適用）'), findsOneWidget);
    await h.unmount();
  });

  testWidgets('変わるキーは 2 列のかたまりに並び、角は端だけ大きい', (tester) async {
    final h = _Harness(tester);
    await h.pump(size: const Size(1440, 900));
    await h.open();
    await h.propose(
      _pending(changes: [for (var i = 0; i < 3; i++) KeyDiff(layer: 0, row: 0, col: i, before: 0x04, after: 0x07)]),
    );
    expect(_changeRows, findsNWidgets(3));
    BorderRadius radius(int col) =>
        (tester
                        .widget<Container>(
                          find
                              .descendant(of: find.byKey(ValueKey('change-0-0-$col')), matching: find.byType(Container))
                              .first,
                        )
                        .decoration!
                    as BoxDecoration)
                .borderRadius!
            as BorderRadius;
    // 左の列は 0 と 2、右の列は 1
    expect(radius(0).topLeft.x, 20);
    expect(radius(0).bottomLeft.x, 6);
    expect(radius(2).topLeft.x, 6);
    expect(radius(2).bottomLeft.x, 20);
    expect(radius(1), BorderRadius.circular(20));
    expect(tester.takeException(), isNull);
    await h.unmount();
  });

  testWidgets('［取り消す］は approval.reject を呼び、キーを選んでいた状態に戻る', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await h.settle();
    expect(find.byType(SearchBar), findsOneWidget);

    await h.propose();
    expect(_surface, findsOneWidget);
    // 下のキーコードの一覧は面の下に隠れて押せない
    expect(find.byType(SearchBar).hitTestable(), findsNothing);

    await tester.tap(find.text('取り消す'));
    await h.settle();
    expect(h.called(IpcMethods.approvalReject), isTrue);
    expect(h.called(IpcMethods.approvalApprove), isFalse);
    expect(_surface, findsNothing);
    expect(find.byType(SearchBar).hitTestable(), findsOneWidget);
    await h.unmount();
  });

  testWidgets('止める検査に掛かる提案は［適用する］を押せない', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    await h.propose(
      _pending(
        findings: const [Finding(guard: 'G4', code: 'x', message: '禁止', blocking: true)],
      ),
    );
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '適用する')).onPressed, isNull);
    expect(find.text('ブロック [G4] 禁止'), findsOneWidget);
    await h.unmount();
  });

  testWidgets('別の画面ではたたんだカードを出し、［広げて確かめる］でキーマップ画面に移って広がる', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    await tester.tap(find.text('マクロ'));
    await h.settle();
    await h.propose();
    expect(_surface, findsNothing);
    expect(find.text('AI がキーマップを 1 キー変更しようとしています'), findsOneWidget);

    await tester.tap(find.text('広げて確かめる'));
    await h.settle(10);
    expect(_surface, findsOneWidget);
    expect(find.text('キーの変更'), findsOneWidget);
    await h.unmount();
  });

  testWidgets('別のキーボードの提案は重ねず、詳細のダイアログを開ける', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await h.open();
    await h.propose(_pending(uid: 'other'));
    expect(_surface, findsNothing);
    await tester.tap(find.text('詳細を見る'));
    await h.settle();
    expect(find.text('AI の変更を承認しますか？'), findsOneWidget);
    await h.unmount();
  });

  testWidgets('開いている間は右のタブを隠し、閉じると［キーの詳細］［履歴］が戻る', (tester) async {
    final h = _Harness(tester);
    await h.pump();
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await h.settle();
    expect(find.text('キーの詳細'), findsOneWidget);

    await h.open();
    expect(find.text('キーの詳細'), findsNothing);
    await openMenu(tester, 'menu-view');
    expect(menuEnabled(tester, 'menu-history'), isFalse);
    await closeMenu(tester, 'menu-view');
    expect(find.byType(SearchBar), findsOneWidget, reason: 'キーコードの一覧は使える');

    await h.close();
    expect(find.text('キーの詳細'), findsOneWidget);
    expect(find.text('履歴'), findsOneWidget);
    await h.unmount();
  });

  testWidgets('応答待ちは秒数を出し、考えている中身が届いたら開ける。動きを減らす設定では即時に開く', (tester) async {
    final h = _Harness(tester);
    await h.pump(disableAnimations: true);
    await tester.tap(find.byTooltip('AI チャットを開く'));
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(find.byType(ChatPanel)).right, 1100);

    await h.send('考えて');
    expect(find.textContaining('考えています…'), findsOneWidget);
    expect(find.text('思考を表示'), findsNothing);
    h.claude.emit({
      'type': 'stream_event',
      'event': {
        'type': 'content_block_delta',
        'delta': {'type': 'thinking_delta', 'thinking': '左下のキーを確かめる'},
      },
    });
    await h.settle(2);
    await tester.tap(find.text('思考を表示'));
    await h.settle(2);
    expect(find.text('左下のキーを確かめる'), findsOneWidget);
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
    expect(find.byTooltip('止める'), findsNothing);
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
    // 送信のボタンがそのまま［止める］になる
    expect(find.byTooltip('送信'), findsNothing);
    expect(find.byIcon(AppIcons.stop), findsOneWidget);
    first.emit({'type': 'system', 'subtype': 'init', 'session_id': 's-1'});
    await tester.tap(find.byTooltip('止める'));
    await h.settle(2);
    expect(first.written.last['type'], 'control_request');
    expect((first.written.last['request'] as Map)['subtype'], 'interrupt');
    first.emit({'type': 'result', 'is_error': true, 'terminal_reason': 'aborted_streaming'});
    await h.settle();
    expect(find.text('止めました'), findsOneWidget);
    expect(first.killed, isFalse);

    // 割り込みに返事が無ければプロセスを止め、次の送信は --resume
    await h.send('もう一度');
    await tester.tap(find.byTooltip('止める'));
    await h.settle(25);
    expect(first.killed, isTrue);
    await h.send('続き');
    expect(h.processes.length, 2);
    expect(h.resumes.last, 's-1');

    await tester.tap(find.byTooltip('新しい会話'));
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

  testWidgets('パネル単体でも、高さを決めた場所でレイアウトが壊れない', (tester) async {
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
          home: Center(child: SizedBox(width: 340, height: 500, child: ChatPanel())),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('新しい会話'), findsOneWidget);
    expect(find.byTooltip('チャットを閉じる'), findsOneWidget);
    expect(tester.getSize(find.byType(TextField)).height, greaterThanOrEqualTo(56));
    expect(tester.getSize(find.byTooltip('送信')), const Size(56, 56));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
