// チャットパネルを閉じる・開き直すときの動き。
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/agent/chat/approval_views.dart';
import 'package:atelier_studio/features/agent/chat/chat_controller.dart';
import 'package:atelier_studio/features/agent/chat/chat_layout.dart';
import 'package:atelier_studio/features/agent/chat/chat_panel.dart';
import 'package:atelier_studio/features/agent/chat/claude_launch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../agent_test.dart' show FakeAgentDaemon;
import 'chat_panel_test.dart' show FakeClaude;

const _frame = Duration(milliseconds: 16);
const _size = Size(1440, 900);

final _panel = find.byType(ChatPanel);
final _page = find.byKey(const ValueKey('page'));
final _surface = find.byKey(const ValueKey('proposal-surface'));

const _proposal = Pending(
  id: 'ap-1',
  at: '2026-12-19T12:00:00Z',
  expiresAt: '2026-12-19T12:02:00Z',
  expiresInSecs: 120,
  source: HistorySource.agent,
  method: 'keymap.apply',
  command: 'atelier keymap apply /dev/stdin',
  summary: 'AI がキーマップを 1 キー変更しようとしています',
  keyboardUid: '1122334455667788',
  changedCount: 1,
  changes: [KeyDiff(layer: 0, row: 0, col: 0, before: 0x04, after: 0x07)],
  findings: [],
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

void _toggle(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ChatLayout))).read(chatPanelOpenProvider.notifier).toggle();

/// アプリを出してパネルを開き切る。
Future<FakeAgentDaemon> _pumpOpen(WidgetTester tester, {bool disableAnimations = false}) async {
  tester.view.physicalSize = _size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (disableAnimations) {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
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
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
  _toggle(tester);
  await _settle(tester);
  return daemon;
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  testWidgets('閉じるとパネルは右へ滑って消え、画面の幅は滑らかに戻る', (tester) async {
    await _pumpOpen(tester);
    final area = tester.getRect(find.byType(ChatLayout));
    final open = tester.getRect(_panel);
    final narrow = tester.getRect(_page).width;
    expect(narrow, area.width - chatPanelWidth - chatPanelGap);

    _toggle(tester);
    await tester.pump();
    final lefts = <double>[], widths = <double>[];
    for (var i = 0; i < 5; i++) {
      await tester.pump(_frame);
      lefts.add(tester.getRect(_panel).left);
      widths.add(tester.getRect(_page).width);
    }
    var left = open.left, width = narrow;
    for (var i = 0; i < lefts.length; i++) {
      expect(lefts[i], greaterThan(left));
      expect(widths[i], allOf(greaterThan(width), lessThan(area.width)));
      left = lefts[i];
      width = widths[i];
    }

    // 閉じ終わりに出直さない
    var gone = false;
    for (var i = 0; i < 100; i++) {
      await tester.pump(_frame);
      expect(tester.getRect(_page).width, lessThanOrEqualTo(area.width));
      if (_panel.evaluate().isEmpty) gone = true;
      expect(_panel.evaluate().isEmpty, gone);
    }
    expect(gone, isTrue);
    expect(tester.getRect(_page).width, area.width);
    await _unmount(tester);
  });

  testWidgets('閉じる途中で開き直すと、今の位置と速度から戻る', (tester) async {
    await _pumpOpen(tester);
    final open = tester.getRect(_panel);
    final state = tester.state(_panel);

    _toggle(tester);
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(_frame);
    }
    final mid = tester.getRect(_panel).left;
    _toggle(tester);
    await tester.pump();
    expect(tester.getRect(_panel).left, moreOrLessEquals(mid, epsilon: 0.5));
    await tester.pump(_frame);
    expect(tester.getRect(_panel).left, greaterThan(mid), reason: '右向きの速度が残っている');
    await _settle(tester);
    expect(tester.getRect(_panel).left, moreOrLessEquals(open.left, epsilon: 0.01));
    expect(tester.state(_panel), same(state), reason: 'パネルは作り直さない');
    await _unmount(tester);
  });

  testWidgets('閉じる途中のパネルは押せず、フォーカスは画面に戻る', (tester) async {
    await _pumpOpen(tester);
    final close = find.byTooltip('チャットを閉じる');
    expect(close.hitTestable(), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'chat-input');

    await tester.tap(close);
    await tester.pump();
    await tester.pump(_frame);
    expect(_panel, findsOneWidget);
    expect(close.hitTestable(), findsNothing);
    expect(find.byType(TextField).hitTestable(), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'keymap');
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'keymap');
    await _unmount(tester);
  });

  testWidgets('提案を広げたまま閉じると、面は引っ込みながら一緒に消える。途中で提案が無くなってもよい', (tester) async {
    final daemon = await _pumpOpen(tester);
    daemon.emit(const ApprovalCreatedEvent(_proposal));
    await _settle(tester);
    expect(_surface, findsOneWidget);
    final title = tester.getSize(find.text('キーの変更'));
    final row = tester.getSize(find.byKey(const ValueKey('change-0-0-0')));

    _toggle(tester);
    await tester.pump();
    await tester.pump(_frame);
    expect(_surface, findsOneWidget);
    expect(find.text('適用する'), findsOneWidget);
    expect(find.text('適用する').hitTestable(), findsNothing);
    expect(tester.getSize(find.text('キーの変更')), title);
    expect(tester.getSize(find.byKey(const ValueKey('change-0-0-0'))), row, reason: '中身は組み変えない');

    daemon.emit(const ApprovalResolvedEvent(ApprovalResolved(id: 'ap-1', outcome: ApprovalOutcome.expired)));
    await tester.pump();
    await tester.pump(_frame);
    expect(tester.takeException(), isNull);
    expect(_surface, findsOneWidget);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(_panel, findsNothing);
    expect(_surface, findsNothing);
    await _unmount(tester);
  });

  ApprovalResolvedEvent expired() =>
      const ApprovalResolvedEvent(ApprovalResolved(id: 'ap-1', outcome: ApprovalOutcome.expired));

  /// 面が左へ伸びている度合い。塗りを持つ部品から読む。
  double spread(WidgetTester tester) =>
      (tester.widget<CustomPaint>(find.descendant(of: _surface, matching: find.byType(CustomPaint))).painter!
              as ProposalSurfacePainter)
          .progress
          .value;

  testWidgets('開いたまま提案が片付くと、面は帯へ引っ込む。その間は中身を保ち、押せない', (tester) async {
    final daemon = await _pumpOpen(tester);
    daemon.emit(const ApprovalCreatedEvent(_proposal));
    await _settle(tester);

    daemon.emit(expired());
    // 通知が届いて組み直し、その次のフレームからばねが動く
    for (var i = 0; i < 3; i++) {
      await tester.pump(_frame);
    }
    var last = spread(tester);
    expect(last, lessThan(1));
    for (var i = 0; i < 6; i++) {
      await tester.pump(_frame);
      expect(spread(tester), inExclusiveRange(0, last));
      last = spread(tester);
      expect(find.text('適用する'), findsOneWidget);
      expect(find.text('適用する').hitTestable(), findsNothing);
      for (final text in ['適用する', if (spread(tester) > 0.7) 'キーの変更']) {
        final excluded = tester.widgetList<ExcludeSemantics>(
          find.ancestor(of: find.text(text), matching: find.byType(ExcludeSemantics)),
        );
        expect(excluded.any((w) => w.excluding), isTrue, reason: '$text は読み上げない');
      }
    }
    for (var i = 0; i < 100; i++) {
      await tester.pump(_frame);
      if (_surface.evaluate().isNotEmpty) {
        expect(spread(tester), lessThanOrEqualTo(last));
        last = spread(tester);
      }
    }
    expect(_surface, findsNothing);
    expect(find.text('適用する'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('引っ込む途中で次の提案が来たら、今の位置と速度から広げ直す', (tester) async {
    final daemon = await _pumpOpen(tester);
    daemon.emit(const ApprovalCreatedEvent(_proposal));
    await _settle(tester);
    daemon.emit(expired());
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(_frame);
    }
    final mid = spread(tester);
    daemon.emit(ApprovalCreatedEvent(Pending.fromJson({..._proposal.toJson(), 'id': 'ap-2'})));
    await tester.pump();
    expect(spread(tester), moreOrLessEquals(mid, epsilon: 0.05), reason: '0 に戻らない');
    await _settle(tester);
    expect(spread(tester), moreOrLessEquals(1, epsilon: 0.001));
    expect(find.text('適用する').hitTestable(), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('動きを減らす設定では、片付いた面は即時に消える', (tester) async {
    final daemon = await _pumpOpen(tester, disableAnimations: true);
    daemon.emit(const ApprovalCreatedEvent(_proposal));
    await _settle(tester);
    daemon.emit(expired());
    await tester.pump();
    await tester.pump();
    expect(_surface, findsNothing);
    expect(find.text('適用する'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('送信と停止のアイコンは、大きさが負にならずに入れ替わる', (tester) async {
    await _pumpOpen(tester);
    await tester.enterText(find.byType(TextField), '質問');
    await tester.pump();
    await tester.tap(find.byTooltip('送信'));
    await tester.pump();
    final scales = find.descendant(of: find.byTooltip('止める'), matching: find.byType(ScaleTransition));
    var max = 0.0;
    for (var i = 0; i < 40; i++) {
      await tester.pump(_frame);
      for (final t in tester.widgetList<ScaleTransition>(scales)) {
        expect(t.scale.value, greaterThanOrEqualTo(0));
        if (t.scale.value > max) max = t.scale.value;
      }
    }
    expect(max, greaterThan(1), reason: 'spatial のばねは少し行き過ぎる');
    await _unmount(tester);
  });

  testWidgets('動きを減らす設定では即時に閉じる', (tester) async {
    await _pumpOpen(tester, disableAnimations: true);
    _toggle(tester);
    await tester.pump();
    expect(_panel, findsNothing);
    expect(tester.getRect(_page).width, tester.getRect(find.byType(ChatLayout)).width);
    await _unmount(tester);
  });
}
