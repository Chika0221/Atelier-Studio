import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/agent/chat/chat_controller.dart';
import 'package:atelier_studio/features/agent/chat/chat_panel.dart';
import 'package:atelier_studio/features/agent/chat/claude_launch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../agent_test.dart' show FakeAgentDaemon;
import 'chat_panel_test.dart' show FakeClaude;

void main() {
  testWidgets('デスクトップの表示密度でも、入力欄の塗りと送信ボタンの上下が揃う', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          daemonConnectorProvider.overrideWithValue(() async => FakeAgentDaemon()),
          claudePrepareProvider.overrideWithValue(
            ({String? resume}) async =>
                const ClaudeLaunch(executable: 'claude', arguments: [], environment: {}, workingDirectory: '/tmp'),
          ),
          claudeLauncherProvider.overrideWithValue((_) async => FakeClaude()),
        ],
        child: MaterialApp(
          theme: ThemeData(visualDensity: VisualDensity.compact),
          home: const Center(child: SizedBox(width: 340, height: 500, child: ChatPanel())),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 枠の大きさではなく、実際に塗られる面を比べる
    void expectAligned({required bool sameTop}) {
      final fill = tester.getRect(
        find.descendant(of: find.byType(InputDecorator), matching: find.byType(CustomPaint)).first,
      );
      final button = tester.getRect(find.byTooltip('送信'));
      expect(fill.bottom, button.bottom);
      if (sameTop) expect(fill.top, button.top);
    }

    expectAligned(sameTop: true);
    // 複数行に伸びても下端は揃う
    await tester.enterText(find.byType(TextField), '1\n2\n3\n4');
    await tester.pump();
    expectAligned(sameTop: false);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
