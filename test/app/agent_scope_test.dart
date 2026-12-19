// AgentScope（StAgentScope 相当）: asAgent が 2 回かけても同じ、active を切り替えても子の State が残る、
// 動きを減らす設定では点線を止める、コントラスト比が基準を満たす。
import 'package:atelier_studio/app/agent_scope.dart';
import 'package:atelier_studio/app/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Counter extends StatefulWidget {
  const _Counter();
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int n = 0;
  @override
  Widget build(BuildContext context) => TextButton(onPressed: () => setState(() => n++), child: Text('n=$n'));
}

Widget _app(bool active, {bool disableAnimations = false, Widget? child}) => MaterialApp(
  theme: buildTheme(Brightness.light),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: AgentScope(active: active, child: child ?? const _Counter()),
  ),
);

void main() {
  test('asAgent はアクセントだけ差し替え、2 回かけても同じ', () {
    for (final b in Brightness.values) {
      final base = buildTheme(b);
      final once = asAgent(base);
      final twice = asAgent(once);
      final c = AgentColors.of(b);
      expect(once.colorScheme.primary, c.accent);
      expect(once.colorScheme.onPrimary, c.onAccent);
      expect(once.colorScheme.error, base.colorScheme.error, reason: 'エラーの色は変えない');
      expect(twice.colorScheme, once.colorScheme);
      expect(identical(twice, once), isTrue);
    }
  });

  test('agentAccent のコントラスト比は文字 4.5:1・UI 部品 3:1 以上（明暗）', () {
    for (final b in Brightness.values) {
      final scheme = buildTheme(b).colorScheme;
      final c = AgentColors.of(b);
      expect(contrastRatio(c.accent, c.onAccent), greaterThanOrEqualTo(4.5), reason: '$b 文字');
      for (final bg in [scheme.surface, scheme.surfaceContainer, scheme.surfaceContainerLowest]) {
        expect(contrastRatio(c.accent, bg), greaterThanOrEqualTo(4.5), reason: '$b 背景 $bg');
      }
    }
  });

  testWidgets('active を切り替えても子の State が残る', (tester) async {
    await tester.pumpWidget(_app(false));
    await tester.tap(find.byType(TextButton));
    await tester.pump();
    expect(find.text('n=1'), findsOneWidget);
    await tester.pumpWidget(_app(true));
    expect(find.text('n=1'), findsOneWidget);
    expect(find.text('AGENT'), findsOneWidget);
    await tester.pumpWidget(_app(false));
    expect(find.text('n=1'), findsOneWidget);
    expect(find.text('AGENT'), findsNothing);
  });

  testWidgets('active を切り替えても子の位置は変わらない（余白は常に取る）', (tester) async {
    await tester.pumpWidget(_app(false));
    final off = tester.getTopLeft(find.byType(_Counter));
    await tester.pumpWidget(_app(true));
    expect(tester.getTopLeft(find.byType(_Counter)), off);
  });

  testWidgets('active の間は点線が流れ、動きを減らす設定では止まるが表示は残る', (tester) async {
    await tester.pumpWidget(_app(true));
    await tester.pump(const Duration(milliseconds: 130));
    expect(tester.binding.hasScheduledFrame, isTrue, reason: '点線が動いている');
    expect(find.text('AGENT'), findsOneWidget);

    await tester.pumpWidget(_app(true, disableAnimations: true));
    await tester.pump(const Duration(milliseconds: 130));
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '動きを減らす設定では止める');
    expect(find.text('AGENT'), findsOneWidget, reason: '表示は残す');
  });

  testWidgets('active の間だけ子孫のアクセントが agentAccent になる', (tester) async {
    Color? seen;
    final probe = Builder(
      builder: (context) {
        seen = Theme.of(context).colorScheme.primary;
        return const SizedBox();
      },
    );
    await tester.pumpWidget(_app(false, child: probe));
    final normal = seen;
    await tester.pumpWidget(_app(true, child: probe));
    expect(seen, AgentColors.light.accent);
    expect(seen, isNot(normal));
    await tester.pumpWidget(_app(false, child: probe));
    expect(seen, normal);
  });
}
