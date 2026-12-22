// open_url・media・call_macro・差し込み（paste_text の expand）の下書きの検査と、画面の追加・編集・保存。
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/macros/macro_draft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'macros_page_test.dart' show FakeMacroDaemon, Stored;

/// `macro.plan` の result に、呼び先と呼び元を足して返す偽デーモン。
class _Daemon extends FakeMacroDaemon {
  List<CalledMacro> called = const [];
  List<String> usedBy = const [];

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    final result = await super.request(method, params);
    if (method != IpcMethods.macroPlan) return result;
    return {
      ...result as Map<String, Object?>,
      if (called.isNotEmpty) 'macros': [for (final m in called) m.toJson()],
      if (usedBy.isNotEmpty) 'used_by': usedBy,
    };
  }

  /// 最後に `macro.plan` で送ったアクション列。
  List<Map<String, Object?>> get sentActions => [
    for (final a in MacroPlanParams.fromJson(calls.lastWhere((c) => c.$1 == IpcMethods.macroPlan).$2).macro!.actions)
      a.toJson(),
  ];
}

const _delay = MacroAction(MacroAction.delay, {'ms': 1});
const _target = MacroDef(id: 'polite', name: '敬語', actions: [_delay]);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _openMacro(WidgetTester tester, _Daemon fake, String name, {Size size = const Size(1400, 1000)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(() async => fake)],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
  await tester.tap(find.text('マクロ').first);
  await _settle(tester);
  await tester.tap(find.text(name).first);
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

Future<void> _addAction(WidgetTester tester, String type) async {
  await tester.tap(find.byTooltip('アクションを追加'));
  await _settle(tester);
  await tester.ensureVisible(find.text(type));
  await _settle(tester);
  await tester.tap(find.text(type));
  await _settle(tester);
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.text('保存'));
  await _settle(tester);
}

Finder _field(String label) => find.widgetWithText(TextField, label);

_Daemon _daemon(List<MacroAction> actions) => _Daemon()
  ..macros['work'] = Stored(MacroDef(id: 'work', name: '作業', actions: actions), 'rev-w')
  ..macros['polite'] = Stored(_target, 'rev-p');

void main() {
  test('下書きの検査: URL・差し込み・操作・呼び先', () {
    MacroAction url(String u) => MacroAction(MacroAction.openUrl, {'url': u});
    for (final ok in ['https://example.com/a?b=%20', 'HTTP://x', 'mailto:a@example.com']) {
      expect(actionProblem(url(ok)), isNull, reason: ok);
    }
    for (final ng in ['', 'file:///etc/passwd', 'javascript:alert(1)', 'example.com', 'https:x', 'https://a b']) {
      expect(actionProblem(url(ng)), isNotNull, reason: ng);
    }

    MacroAction paste(String t, {bool expand = true}) =>
        MacroAction(MacroAction.pasteText, {'text': t, if (expand) 'expand': true});
    expect(actionProblem(paste('{date} {time} {datetime} {clipboard} {{x}}')), isNull);
    expect(actionProblem(paste('{nope}')), contains('{nope}'));
    expect(actionProblem(paste('a {')), contains('対になっていない'));
    expect(actionProblem(paste('{nope}', expand: false)), isNull);

    for (final t in [MacroAction.media, MacroAction.openUrl, MacroAction.callMacro]) {
      expect(MacroAction.types, contains(t));
    }
    expect(actionProblem(defaultAction(MacroAction.media)), isNull);
    expect(actionProblem(const MacroAction(MacroAction.media, {'command': 'stop'})), isNotNull);
    expect(actionProblem(defaultAction(MacroAction.callMacro)), isNotNull);

    const self = MacroDraft(
      id: 'a',
      name: 'a',
      actions: [
        MacroAction(MacroAction.callMacro, {'macro': 'a'}),
      ],
    );
    expect(self.problems().single, contains('自分自身'));
  });

  testWidgets('URL を開く: 追加して入力し、保存する。使えないスキームは保存できない', (tester) async {
    final fake = _daemon([_delay]);
    await _openMacro(tester, fake, '作業');
    await _addAction(tester, MacroAction.openUrl);

    await tester.enterText(_field('URL'), 'file:///etc');
    await _settle(tester);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '保存')).onPressed, isNull);

    await tester.enterText(_field('URL'), 'https://example.com/');
    await _settle(tester);
    await _save(tester);
    expect(fake.sentActions.last, {'type': 'open_url', 'url': 'https://example.com/'});
    await _unmount(tester);
  });

  testWidgets('メディア・音量: 追加して操作を選び、保存する', (tester) async {
    final fake = _daemon([_delay]);
    await _openMacro(tester, fake, '作業');
    await _addAction(tester, MacroAction.media);
    await tester.tap(find.byType(DropdownMenu<String>));
    await _settle(tester);
    await tester.tap(find.text('音量を上げる').last);
    await _settle(tester);
    await _save(tester);
    expect(fake.sentActions.last, {'type': 'media', 'command': 'volume_up'});
    await _unmount(tester);
  });

  testWidgets('差し込み: 切り替えるとチップが出て、カーソル位置に入る。切ると expand を送らない', (tester) async {
    final fake = _daemon([
      const MacroAction(MacroAction.pasteText, {'text': '今日は。'}),
    ]);
    await _openMacro(tester, fake, '作業');
    expect(find.byType(ActionChip), findsNothing);
    await tester.tap(find.text('差し込みを使う'));
    await _settle(tester);
    expect(find.byType(ActionChip), findsNWidgets(4));

    final controller = tester
        .widget<EditableText>(find.byWidgetPredicate((w) => w is EditableText && w.controller.text == '今日は。'))
        .controller;
    controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.tap(find.widgetWithText(ActionChip, '{date}'));
    await _settle(tester);
    expect(controller.text, '今日は{date}。');
    expect(controller.selection.baseOffset, 9);
    await _save(tester);
    expect(fake.sentActions.single, {'type': 'paste_text', 'text': '今日は{date}。', 'expand': true});

    await tester.tap(find.text('差し込みを使う'));
    await _settle(tester);
    await _save(tester);
    expect(fake.sentActions.single, {'type': 'paste_text', 'text': '今日は{date}。'});
    await _unmount(tester);
  });

  testWidgets('マクロ呼び出し: 自分自身は選択肢に出ない。選んで保存する', (tester) async {
    final fake = _daemon([_delay]);
    await _openMacro(tester, fake, '作業');
    await _addAction(tester, MacroAction.callMacro);
    final menu = tester.widget<DropdownMenu<String>>(find.byType(DropdownMenu<String>));
    expect([for (final e in menu.dropdownMenuEntries) e.value], ['polite']);

    await tester.tap(find.byType(DropdownMenu<String>));
    await _settle(tester);
    await tester.tap(find.text('敬語（polite）').last);
    await _settle(tester);
    await _save(tester);
    expect(fake.sentActions.last, {'type': 'call_macro', 'macro': 'polite'});
    await _unmount(tester);
  });

  testWidgets('承認ダイアログ: 呼び出すマクロの名前と承認状態が、詳細を閉じていても見える', (tester) async {
    final fake = _daemon([
      const MacroAction(MacroAction.callMacro, {'macro': 'polite'}),
    ])..called = const [CalledMacro(id: 'polite', name: '敬語', status: ApprovalStatus.unapproved, content: '中身')];
    fake.macros['work']!.status = ApprovalStatus.unapproved;
    await _openMacro(tester, fake, '作業');
    await _save(tester);

    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text('呼び出すマクロ: 敬語（polite）')), findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('未承認')), findsOneWidget);
    expect(find.textContaining('呼び出すマクロは承認されません'), findsOneWidget);
    expect(find.text('中身'), findsNothing);
    await tester.tap(find.text('詳細を見る'));
    await _settle(tester);
    expect(find.text('中身'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    await _unmount(tester);
  });

  testWidgets('削除の確認: 呼んでいるマクロが出る', (tester) async {
    final fake = _daemon([_delay])..usedBy = ['work'];
    await _openMacro(tester, fake, '敬語');
    await tester.tap(find.text('削除'));
    await _settle(tester);
    expect(find.textContaining('このマクロを呼んでいるマクロ（削除すると失敗するようになります）: work'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    await _unmount(tester);
  });

  testWidgets('880x640: 4 つのフォームと承認ダイアログが溢れない', (tester) async {
    final fake = _daemon([
      const MacroAction(MacroAction.pasteText, {'text': '{datetime}', 'expand': true}),
      const MacroAction(MacroAction.openUrl, {'url': 'https://example.com/a/very/long/path?query=0123456789'}),
      const MacroAction(MacroAction.media, {'command': 'previous'}),
      const MacroAction(MacroAction.callMacro, {'macro': 'polite'}),
    ])..called = const [CalledMacro(id: 'polite', name: 'とても長い名前のマクロとても長い名前のマクロ', status: ApprovalStatus.modified)];
    fake.macros['polite']!.status = ApprovalStatus.unapproved;
    fake.macros['work']!.status = ApprovalStatus.unapproved;
    await _openMacro(tester, fake, '作業', size: const Size(880, 640));
    // 全部のカードを一度は組み立てる
    await tester.scrollUntilVisible(
      find.text('呼び出し先が承認されていないと、このマクロは実行されません'),
      100,
      scrollable: find.descendant(of: find.byType(ReorderableListView), matching: find.byType(Scrollable)).first,
    );
    await _settle(tester);
    await _save(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    // overflow はフレームワークが例外にする
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    await _unmount(tester);
  });
}
