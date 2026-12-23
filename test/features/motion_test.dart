// M3E のモーション: 途中のフレームの値、途中で切り替えたときの引き継ぎ、消える側の動き、動きを減らす設定。
import 'dart:async';

import 'package:atelier_studio/app/motion.dart';
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/core/keyboard/keycodes.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/agent/widgets/agent_widgets.dart';
import 'package:atelier_studio/features/keymap/keymap_page.dart';
import 'package:atelier_studio/features/keymap/widgets/keyboard_view.dart';
import 'package:atelier_studio/features/macros/macros_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../support/menu.dart';
import 'agent_test.dart' show FakeAgentDaemon;
import 'app_test.dart' show FakeDaemon;

const _frame = Duration(milliseconds: 16);

const _kb = KeyboardInfo(
  name: 'Test Board',
  vendorId: 0xFEED,
  productId: 1,
  path: '/dev/hidraw7',
  viaProtocol: 9,
  vialProtocol: 6,
  keyboardUid: '1122334455667788',
);

/// 適用が終わらないデーモン（書き込み中の見た目を確かめる）。
class _SlowApplyDaemon extends FakeDaemon {
  _SlowApplyDaemon()
    : super(
        const KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kb),
        keymap: const KeymapData(
          layers: 2,
          rows: 1,
          cols: 2,
          keycodeVersion: 6,
          layout: KeyboardLayout(
            keys: [
              LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1),
              LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1),
            ],
            labels: [],
            choices: [],
          ),
          keymap: [
            [
              [0x04, 0x05],
            ],
            [
              [0x01, 0x01],
            ],
          ],
        ),
      );

  final apply = Completer<void>();

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    if (method == IpcMethods.keymapApply) await apply.future;
    return super.request(method, params);
  }
}

Future<void> _settle(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _pumpApp(WidgetTester tester, DaemonApi daemon, {bool disableAnimations = false}) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (disableAnimations) {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(() async => daemon)],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

double _opacity(WidgetTester tester, Finder page) =>
    tester.widget<FadeTransition>(find.ancestor(of: page, matching: find.byType(FadeTransition)).first).opacity.value;

double _scale(WidgetTester tester, Finder page) =>
    tester.widget<ScaleTransition>(find.ancestor(of: page, matching: find.byType(ScaleTransition)).first).scale.value;

final _keymapPage = find.byType(KeymapPage);
final _macrosPage = find.byType(MacrosPage);
final _macrosTab = find.descendant(of: find.byType(NavigationRail), matching: find.text('マクロ'));
final _keymapTab = find.descendant(of: find.byType(NavigationRail), matching: find.text('キーマップ'));

void _agentWrite(FakeAgentDaemon daemon, int count) => daemon.emit(
  HistoryChangedEvent(
    HistoryChanged(
      keyboardUid: _kb.keyboardUid,
      cursor: 1,
      source: HistorySource.agent,
      entryId: count,
      changedCount: count,
    ),
  ),
);

/// ばねのカーブを使う暗黙アニメーション。
Iterable<ImplicitlyAnimatedWidget> _springWidgets(WidgetTester tester) {
  final curves = {
    for (final m in [
      SpringMotion.fastSpatial,
      SpringMotion.defaultSpatial,
      SpringMotion.fastEffects,
      SpringMotion.defaultEffects,
    ])
      m.curve,
  };
  return tester.allWidgets.whereType<ImplicitlyAnimatedWidget>().where((w) => curves.contains(w.curve));
}

void main() {
  testWidgets('画面の切り替えは出る側と消える側の両方が動き、途中で戻ると今の値から続く', (tester) async {
    await _pumpApp(tester, FakeAgentDaemon());
    final keymap = tester.element(_keymapPage);
    await tester.tap(_macrosTab);
    await tester.pump();

    var out = 1.0, into = 0.0;
    final drops = <double>[];
    for (var i = 0; i < 4; i++) {
      await tester.pump(_frame);
      final o = _opacity(tester, _keymapPage), n = _opacity(tester, _macrosPage);
      expect(o, inInclusiveRange(0, out));
      expect(n, inInclusiveRange(into, 1));
      expect(_scale(tester, _macrosPage), greaterThan(0.98));
      expect(_scale(tester, _keymapPage), lessThan(1));
      drops.add(out - o);
      out = o;
      into = n;
    }
    expect(drops.toSet().length, greaterThan(1), reason: '一定速度ではない');

    await tester.tap(_keymapTab);
    await tester.pump();
    expect(_opacity(tester, _keymapPage), moreOrLessEquals(out, epsilon: 0.01), reason: '値は飛ばない');
    expect(_opacity(tester, _macrosPage), moreOrLessEquals(into, epsilon: 0.01));
    await _settle(tester);
    expect(_opacity(tester, _keymapPage), 1);
    expect(_scale(tester, _keymapPage), 1);
    expect(_macrosPage, findsNothing);
    expect(tester.element(_keymapPage), same(keymap), reason: '消える途中の画面に戻る');
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'keymap', reason: 'ショートカットがすぐ効く');
    await _unmount(tester);
  });

  testWidgets('バナーは高さと透明度を動かして出入りし、消える間は中身を保って押せない', (tester) async {
    final daemon = FakeAgentDaemon();
    await _pumpApp(tester, daemon);
    final slot = find.byType(AgentBannerSlot);
    final below = find.byType(NavigationRail);
    final top = tester.getTopLeft(below).dy;
    expect(tester.getSize(slot).height, 0);

    _agentWrite(daemon, 1);
    await tester.pump();
    await tester.pump(_frame);
    await tester.pump(_frame);
    final mid = tester.getSize(slot).height;
    expect(mid, greaterThan(0));
    await _settle(tester);
    final full = tester.getSize(slot).height;
    expect(mid, lessThan(full));
    expect(tester.getTopLeft(below).dy, top + full);

    await tester.tap(find.byTooltip('閉じる'));
    await tester.pump();
    var height = full, opacity = 1.0;
    for (var i = 0; i < 3; i++) {
      await tester.pump(_frame);
      final h = tester.getSize(slot).height;
      final o = tester.widget<Opacity>(find.descendant(of: slot, matching: find.byType(Opacity)).first).opacity;
      expect(h, allOf(greaterThan(0), lessThan(height)));
      expect(o, inInclusiveRange(0, opacity));
      expect(tester.getTopLeft(below).dy, top + h);
      height = h;
      opacity = o;
    }
    expect(find.text('AI が 1 件変更しました（エージェント）'), findsOneWidget);
    expect(find.text('元に戻す').hitTestable(), findsNothing);
    expect(find.byTooltip('閉じる').hitTestable(), findsNothing);
    for (var i = 0; i < 100; i++) {
      await tester.pump(_frame);
      expect(tester.getSize(slot).height, lessThanOrEqualTo(height), reason: '出直さない');
      height = tester.getSize(slot).height;
    }
    expect(find.byType(AgentBannerBar), findsNothing);
    await _unmount(tester);
  });

  testWidgets('SpringValue は途中で目標が変わっても速度を引き継ぐ', (tester) async {
    late double value;
    Widget app(double target) => MaterialApp(
      home: SpringValue(
        target: target,
        motion: SpringMotion.defaultSpatial,
        builder: (context, v) {
          value = v;
          return const SizedBox();
        },
      ),
    );
    await tester.pumpWidget(app(0));
    await tester.pumpWidget(app(1));
    for (var i = 0; i < 5; i++) {
      await tester.pump(_frame);
    }
    final mid = value;
    expect(mid, inExclusiveRange(0, 1));
    await tester.pumpWidget(app(0));
    expect(value, moreOrLessEquals(mid, epsilon: 0.001));
    await tester.pump(_frame);
    await tester.pump(_frame);
    expect(value, greaterThan(mid), reason: '上向きの速度が残っている');
    await tester.pumpAndSettle();
    expect(value, 0);
  });

  testWidgets('キーの選択は色が弾まず、角丸は spatial で少し行き過ぎる', (tester) async {
    Widget app(bool selected) => MaterialApp(
      home: Center(
        child: SizedBox.square(
          dimension: 64,
          child: KeyCap(label: KeycodeTable(6).describe(4), selected: selected, onTap: () {}, unit: 64),
        ),
      ),
    );
    BoxDecoration look() =>
        tester
                .widget<DecoratedBox>(find.descendant(of: find.byType(KeyCap), matching: find.byType(DecoratedBox)))
                .decoration
            as BoxDecoration;
    double radius() => (look().borderRadius! as BorderRadius).topLeft.x;

    await tester.pumpWidget(app(false));
    final from = look().color!;
    await tester.pumpWidget(app(true));
    final colors = <Color>[];
    var maxRadius = radius();
    for (var i = 0; i < 40; i++) {
      await tester.pump(_frame);
      colors.add(look().color!);
      if (radius() > maxRadius) maxRadius = radius();
    }
    await tester.pumpAndSettle();
    final to = look().color!;
    var r = from.r;
    for (final c in colors) {
      expect((c.r - r) * (to.r - from.r), greaterThanOrEqualTo(0), reason: '色は戻らない');
      r = c.r;
    }
    expect(maxRadius, greaterThan(radius()));
  });

  testWidgets('レイヤーのタブは色が弾まず、書き込み中は LoadingIndicator', (tester) async {
    final daemon = _SlowApplyDaemon();
    await _pumpApp(tester, daemon);
    final tab = find.byKey(const ValueKey('keymap-layer-1'));
    Color color() =>
        (tester.widget<DecoratedBox>(find.descendant(of: tab, matching: find.byType(DecoratedBox)).first).decoration
                as BoxDecoration)
            .color!;
    Color textColor() => tester.widget<Text>(find.descendant(of: tab, matching: find.byType(Text))).style!.color!;
    final from = color(), textFrom = textColor();
    await tester.tap(tab);
    await tester.pump();
    final colors = <Color>[], texts = <Color>[];
    for (var i = 0; i < 40; i++) {
      await tester.pump(_frame);
      colors.add(color());
      texts.add(textColor());
    }
    await _settle(tester);
    for (final (frames, start, end) in [(colors, from, color()), (texts, textFrom, textColor())]) {
      expect(frames.any((c) => c != start && c != end), isTrue, reason: '途中の値を通る');
      var g = start.g;
      for (final c in frames) {
        expect((c.g - g) * (end.g - start.g), greaterThanOrEqualTo(0), reason: '色は戻らない');
        g = c.g;
      }
    }

    await tester.tap(find.byTooltip('(0, 0)  KC_TRNS'));
    await _settle(tester);
    await tester.enterText(find.byType(SearchBar), 'KC_C');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('KC_C\n0x0006'));
    await _settle(tester);
    final bar = find.byKey(const ValueKey('keymap-apply-bar'));
    await tester.tap(find.descendant(of: bar, matching: find.text('適用')));
    await _settle(tester);
    final loading = find.descendant(of: bar, matching: find.byType(LoadingIndicator));
    expect(tester.getSize(loading), const Size.square(20));
    expect(find.descendant(of: bar, matching: find.byType(CircularProgressIndicator)), findsNothing);
    expect(tester.takeException(), isNull);
    daemon.apply.complete();
    await _settle(tester);
    expect(loading, findsNothing);
    await _unmount(tester);
  });

  for (final reduce in const [false, true]) {
    testWidgets('ばねの暗黙アニメーションは、動きを減らす設定では即時（$reduce）', (tester) async {
      final daemon = FakeAgentDaemon();
      await _pumpApp(tester, daemon, disableAnimations: reduce);
      await tester.tap(find.byTooltip('(0, 0)  KC_A'));
      await _settle(tester);
      await chooseMenu(tester, 'menu-view', 'menu-history');
      final widgets = _springWidgets(tester).toList();
      expect(widgets.whereType<AnimatedScale>(), isNotEmpty);
      expect(widgets.whereType<AnimatedOpacity>(), isNotEmpty, reason: 'キーコードの一覧');
      expect(widgets.whereType<AnimatedContainer>(), isNotEmpty);
      expect(widgets.whereType<TweenAnimationBuilder<double>>(), isNotEmpty);
      for (final w in widgets) {
        expect(w.duration == Duration.zero, reduce, reason: '${w.runtimeType}');
      }
      await _unmount(tester);
    });
  }

  testWidgets('動きを減らす設定では、画面の切り替えとバナーが即時', (tester) async {
    final daemon = FakeAgentDaemon();
    await _pumpApp(tester, daemon, disableAnimations: true);
    await tester.tap(_macrosTab);
    await tester.pump();
    expect(_keymapPage, findsNothing);
    expect(_opacity(tester, _macrosPage), 1);
    expect(_scale(tester, _macrosPage), 1);

    _agentWrite(daemon, 1);
    await tester.pump();
    await tester.pump();
    expect(tester.getSize(find.byType(AgentBannerSlot)).height, greaterThan(30));
    await tester.tap(find.byTooltip('閉じる'));
    await tester.pump();
    expect(find.byType(AgentBannerBar), findsNothing);
    await _unmount(tester);
  });
}
