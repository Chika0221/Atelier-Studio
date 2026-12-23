// 提案の一覧の行を押すと、そのレイヤーに移って対象のキーを塗る。見るだけで、下書き・選択・承認には触れない。
import 'package:atelier_studio/app/agent_scope.dart';
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/agent/chat/chat_panel.dart';
import 'package:atelier_studio/features/keymap/keymap_controller.dart';
import 'package:atelier_studio/features/keymap/widgets/keyboard_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../agent_test.dart' show FakeAgentDaemon;

const _pending = Pending(
  id: 'ap-1',
  at: '2026-12-19T12:00:00Z',
  expiresAt: '2026-12-19T12:02:00Z',
  expiresInSecs: 120,
  source: HistorySource.agent,
  method: 'keymap.apply',
  command: 'atelier keymap apply /dev/stdin',
  summary: '3 キー',
  keyboardUid: '1122334455667788',
  changedCount: 3,
  changes: [
    KeyDiff(layer: 0, row: 0, col: 0, before: 0x04, after: 0x07),
    KeyDiff(layer: 1, row: 0, col: 0, before: 0x04, after: 0x08),
    KeyDiff(layer: 1, row: 0, col: 1, before: 0x05, after: 0x09),
  ],
  findings: [],
);

/// レイヤーが 2 つあるキーボード。
FakeAgentDaemon _daemon() => FakeAgentDaemon()
  ..keymap = const KeymapData(
    layers: 2,
    rows: 1,
    cols: 3,
    keycodeVersion: 6,
    layout: KeyboardLayout(
      keys: [
        LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1),
        LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1),
        LayoutKey(row: 0, col: 2, x: 2, y: 0, w: 1, h: 1),
      ],
      labels: [],
      choices: [],
    ),
    keymap: [
      [
        [0x04, 0x05, 0x06],
      ],
      [
        [0x04, 0x05, 0x06],
      ],
    ],
  );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<FakeAgentDaemon> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final daemon = _daemon();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(() async => daemon)],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
  await tester.tap(find.byTooltip('AI チャットを開く'));
  await _settle(tester);
  daemon.emit(const ApprovalCreatedEvent(_pending));
  await _settle(tester);
  return daemon;
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

Finder _row(int layer, int col) => find.byKey(ValueKey('change-$layer-0-$col'));

Future<void> _tapRow(WidgetTester tester, int layer, int col) async {
  await tester.tap(_row(layer, col));
  await _settle(tester);
}

KeymapViewState _state(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(KeyboardView))).read(keymapControllerProvider);

/// 塗られているキーの位置（列）。塗りは実際の面の色も確かめる。
List<int> _filled(WidgetTester tester) {
  final accent = AgentColors.of(Brightness.light).accent;
  final caps = find.byType(KeyCap);
  return [
    for (var i = 0; i < caps.evaluate().length; i++)
      if (tester
          .widgetList<DecoratedBox>(find.descendant(of: caps.at(i), matching: find.byType(DecoratedBox)))
          .any((b) => b.decoration is BoxDecoration && (b.decoration as BoxDecoration).color == accent))
        i,
  ];
}

bool _marked(WidgetTester tester, int layer, int col) =>
    tester.getSemantics(_row(layer, col)).flagsCollection.isSelected.toBoolOrNull() ?? false;

void main() {
  testWidgets('行を押すとそのレイヤーに移り、対象だけを塗る。別の行を押すと移り変わる', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    expect(_state(tester).layer, 0);
    expect(_filled(tester), isEmpty);
    final size = tester.getSize(_row(1, 1));

    await _tapRow(tester, 1, 1);
    expect(_state(tester).layer, 1);
    expect(_filled(tester), [1]);
    expect(_marked(tester, 1, 1), isTrue);
    expect(_marked(tester, 1, 0), isFalse);
    expect(tester.getSize(_row(1, 1)), size);
    final cap = find.byType(KeyCap).at(1);
    final style = tester.widget<AnimatedDefaultTextStyle>(
      find.descendant(of: cap, matching: find.byType(AnimatedDefaultTextStyle)).last,
    );
    expect(style.style.color, AgentColors.of(Brightness.light).onAccent);

    await _tapRow(tester, 0, 0);
    expect(_state(tester).layer, 0);
    expect(_filled(tester), [0]);
    expect(_marked(tester, 1, 1), isFalse);
    expect(_marked(tester, 0, 0), isTrue);
    semantics.dispose();
    await _unmount(tester);
  });

  testWidgets('キーを選んでいても移り、選択・下書き・承認は変わらない', (tester) async {
    final daemon = await _pump(tester);
    ProviderScope.containerOf(tester.element(find.byType(KeyboardView)))
        .read(keymapControllerProvider.notifier)
        .select((row: 0, col: 2));
    await _settle(tester);
    final before = _state(tester);

    await _tapRow(tester, 1, 0);
    final after = _state(tester);
    expect(after.layer, 1);
    expect(after.selected, before.selected);
    expect(after.draft, same(before.draft));
    expect(after.history, same(before.history));
    expect(
      daemon.calls.map((c) => c.$1),
      isNot(anyOf(contains(IpcMethods.approvalApprove), contains(IpcMethods.approvalReject))),
    );
    await _unmount(tester);
  });

  testWidgets('タブで別のレイヤーに移ると、同じ位置のキーは塗らない', (tester) async {
    await _pump(tester);
    await _tapRow(tester, 1, 0);
    expect(_filled(tester), [0]);
    // レイヤー 0 の (0, 0) にも提案があるが、見ている変更ではない
    ProviderScope.containerOf(tester.element(find.byType(KeyboardView)))
        .read(keymapControllerProvider.notifier)
        .selectLayer(0);
    await _settle(tester);
    expect(_filled(tester), isEmpty);
    await _unmount(tester);
  });

  testWidgets('提案が片付くと消え、同じ番号の提案が届き直しても光らない', (tester) async {
    final daemon = await _pump(tester);
    await _tapRow(tester, 1, 1);
    await tester.tap(find.text('取り消す'));
    await _settle(tester);
    expect(_filled(tester), isEmpty);
    daemon.emit(const ApprovalCreatedEvent(_pending));
    await _settle(tester);
    expect(_filled(tester), isEmpty);
    await _unmount(tester);
  });

  testWidgets('チャットを閉じると消える', (tester) async {
    await _pump(tester);
    await _tapRow(tester, 1, 1);
    await tester.tap(find.byTooltip('チャットを閉じる'));
    await _settle(tester);
    expect(_filled(tester), isEmpty);
    await tester.tap(find.byTooltip('AI チャットを開く'));
    await _settle(tester);
    expect(_filled(tester), isEmpty);
    await _unmount(tester);
  });

  testWidgets('行を押してもフォーカスは移らない（チャットの入力欄にも画面にも残る）', (tester) async {
    await _pump(tester);
    final input = find.descendant(of: find.byType(ChatPanel), matching: find.byType(TextField));
    await tester.tap(input);
    await _settle(tester);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'chat-input');
    await _tapRow(tester, 1, 0);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'chat-input');

    await tester.tap(find.byType(KeyboardView), warnIfMissed: false);
    await _settle(tester);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'keymap');
    await _tapRow(tester, 0, 0);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'keymap');
    await _unmount(tester);
  });

  testWidgets('入力欄から Shift+Tab で行に移り、Enter と Space で押せる', (tester) async {
    await _pump(tester);
    bool focused(int layer, int col) {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) return false;
      var found = false;
      context.visitAncestorElements((e) {
        found = e.widget.key == ValueKey('change-$layer-0-$col');
        return !found;
      });
      return found;
    }

    // 画面の中の Tab は画面の範囲を巡るので、入力欄から戻る向きにたどる
    Future<void> tabTo(int layer, int col) async {
      for (var i = 0; i < 80 && !focused(layer, col); i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
      }
      expect(focused(layer, col), isTrue);
    }

    await tabTo(1, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(_state(tester).layer, 1);
    expect(_filled(tester), [1]);

    await tabTo(0, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await _settle(tester);
    expect(_state(tester).layer, 0);
    expect(_filled(tester), [0]);
    await _unmount(tester);
  });
}
