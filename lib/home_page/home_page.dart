import 'package:atelier_studio/test_box.dart';
import 'package:atelier_studio/widgets/custom_titlebar.dart';
import 'package:detent_ui/detent_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class HomePage extends HookConsumerWidget {
  const HomePage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DetentAppShell(
      toolbar: CostomTitlebar(),
      body: TestBox(),
      statusBar: DetentStatusBar(children: [Text("aaa")]),
    );
  }
}
