import 'package:atelier_studio/app/app_icons.dart';
import 'package:atelier_studio/features/agent/widgets/agent_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pump(WidgetTester tester, {bool reduce = false}) => tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: const Center(child: AgentSpinner(size: 24, color: Color(0xFF000000))),
      ),
    ),
  );

  final rotation = find.descendant(of: find.byType(AgentSpinner), matching: find.byType(RotationTransition));
  double turns(WidgetTester tester) => tester.widget<RotationTransition>(rotation).turns.value;

  testWidgets('外側だけが回り、目は回らない', (tester) async {
    await pump(tester);
    final before = turns(tester);
    await tester.pump(const Duration(milliseconds: 700));
    expect(turns(tester), isNot(before));
    expect(find.descendant(of: rotation, matching: find.byIcon(AppIcons.agentRing)), findsOneWidget);
    expect(find.descendant(of: rotation, matching: find.byIcon(AppIcons.agentFace)), findsNothing);
    expect(find.byIcon(AppIcons.agentFace), findsOneWidget);
  });

  testWidgets('「動きを減らす」設定では止まる', (tester) async {
    await pump(tester, reduce: true);
    await tester.pump(const Duration(milliseconds: 700));
    expect(turns(tester), 0);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
