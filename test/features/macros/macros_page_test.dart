// 偽のデーモンで、マクロ画面の「一覧 → 編集 → ［保存］→ （承認済みでなければ）承認ダイアログ → apply」と［テスト実行］を確かめる。
import 'dart:async';
import 'dart:convert';

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/macros/macros_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// マクロの保存済みの状態（他のテストからも使う）。
class Stored {
  Stored(this.def, this.revision);
  MacroDef def;
  String revision;
  String status = ApprovalStatus.approved;
}

/// マクロ・アクションだけを持つ偽デーモン（キーボードは未接続）。
class FakeMacroDaemon implements DaemonApi {
  final calls = <(String, Map<String, Object?>)>[];
  final macros = <String, Stored>{};
  final actions = <String, ActionDetail>{};
  final _plans = <String, Map<String, Object?>>{};
  var _seq = 0;
  final _events = StreamController<IpcEvent>.broadcast();
  final _done = Completer<void>();

  void emit(IpcEvent e) => _events.add(e);

  @override
  Stream<IpcEvent> get events => _events.stream;
  @override
  Future<void> get done => _done.future;
  @override
  String get daemonVersion => '0.1.0';
  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  static String render(MacroDef d) => '${const JsonEncoder.withIndent('  ').convert({'format': 1, ...d.toJson()})}\n';

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    calls.add((method, params));
    switch (method) {
      case IpcMethods.keyboardGet:
        return const KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found').toJson();
      case IpcMethods.macroList:
        return MacroListResult([
          for (final m in macros.values)
            MacroSummary(
              id: m.def.id,
              name: m.def.name,
              revision: m.revision,
              status: m.status,
              actionCount: m.def.actions.length,
            ),
        ]).toJson();
      case IpcMethods.macroGet:
        final m = macros[params['id']];
        if (m == null) throw const IpcError(IpcError.notFound, 'not found');
        return MacroGetResult(macro: m.def, revision: m.revision, status: m.status).toJson();
      case IpcMethods.macroPlan:
        final p = MacroPlanParams.fromJson(params);
        final id = p.macro?.id ?? p.id!;
        final cur = macros[id];
        if (p.op != MacroOp.create && cur?.revision != p.baseRevision) {
          throw const IpcError(IpcError.conflict, '他で変更されています');
        }
        final planId = 'plan${_seq++}';
        _plans[planId] = params;
        return MacroPlanResult(
          planId: planId,
          op: p.op,
          id: id,
          baseRevision: p.baseRevision,
          expiresInMs: 600000,
          before: cur == null ? null : render(cur.def),
          after: p.macro == null ? null : render(p.macro!),
          actions: const [],
        ).toJson();
      case IpcMethods.macroApply:
        final raw = _plans.remove(params['plan_id']);
        if (raw == null) throw const IpcError(IpcError.planExpired, 'expired');
        final p = MacroPlanParams.fromJson(raw);
        final id = p.macro?.id ?? p.id!;
        if (p.op == MacroOp.delete) {
          macros.remove(id);
          emit(MacroChangedEvent(MacroChanged(id: id, change: 'deleted')));
          return MacroApplyResult(op: p.op, id: id).toJson();
        }
        final rev = 'rev${_seq++}';
        macros[id] = Stored(p.macro!, rev);
        emit(
          MacroChangedEvent(
            MacroChanged(id: id, change: p.op == MacroOp.create ? 'created' : 'updated', revision: rev),
          ),
        );
        return MacroApplyResult(op: p.op, id: id, revision: rev).toJson();
      case IpcMethods.macroTest:
        final id = params['id'] as String;
        emit(MacroExecutedEvent(MacroExecuted(id: id, ok: true)));
        return MacroTestResult(id: id, durationMs: 12).toJson();
      case IpcMethods.actionList:
        return ActionListResult([
          for (final a in actions.values)
            ActionSummary(id: a.id, name: a.name, status: a.status, hash: a.hash, description: a.description),
        ]).toJson();
      case IpcMethods.actionGet:
        final a = actions[params['id']];
        if (a == null) throw const IpcError(IpcError.notFound, 'not found');
        return ActionGetResult(a).toJson();
      case IpcMethods.actionPlan:
        final p = ActionPlanParams.fromJson(params);
        final a = actions[p.id]!;
        final planId = 'aplan${_seq++}';
        _plans[planId] = params;
        return ActionPlanResult(
          planId: planId,
          op: p.op,
          id: p.id,
          hash: a.hash!,
          expiresInMs: 600000,
          action: a,
          usedBy: const [],
        ).toJson();
      case IpcMethods.actionApply:
        final raw = _plans.remove(params['plan_id']);
        if (raw == null) throw const IpcError(IpcError.planExpired, 'expired');
        final p = ActionPlanParams.fromJson(raw);
        final a = actions[p.id]!;
        actions[p.id] = ActionDetail(
          id: a.id,
          name: a.name,
          status: ApprovalStatus.approved,
          hash: a.hash,
          params: a.params,
          runLinux: a.runLinux,
          files: a.files,
          changedFiles: const [],
        );
        emit(ActionChangedEvent(ActionChanged(id: a.id, status: ApprovalStatus.approved)));
        return ActionApplyResult(op: p.op, id: p.id, status: ApprovalStatus.approved).toJson();
    }
    throw IpcError(IpcError.unknownMethod, method);
  }
}

Future<void> _settle(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _openMacrosPage(WidgetTester tester, FakeMacroDaemon fake) async {
  tester.view.physicalSize = const Size(1400, 1000);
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
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

List<String> _methods(FakeMacroDaemon fake) => [for (final c in fake.calls) c.$1];

void main() {
  const copy = MacroDef(
    id: 'copy',
    name: 'コピー',
    actions: [
      MacroAction(MacroAction.sendKeys, {
        'keys': ['LCTL', 'C'],
      }),
    ],
  );

  int count(FakeMacroDaemon f, String m) => f.calls.where((c) => c.$1 == m).length;

  testWidgets('承認済みのマクロを編集して［保存］: ダイアログなしで plan → apply が各1回、トーストは「保存しました」', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = Stored(copy, 'rev-a');
    await _openMacrosPage(tester, fake);

    await tester.tap(find.text('コピー'));
    await _settle(tester);
    expect(find.byWidgetPredicate((w) => w is EditableText && w.controller.text == 'LCTL + C'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);

    expect(find.text('詳細を見る'), findsNothing);
    expect(count(fake, IpcMethods.macroPlan), 1);
    expect(count(fake, IpcMethods.macroApply), 1);
    expect(fake.macros['copy']!.def.name, 'コピーする');
    expect(find.text('マクロ copy を保存しました'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('新規マクロの［保存］: ダイアログなしで plan → apply が各1回', (tester) async {
    final fake = FakeMacroDaemon();
    await _openMacrosPage(tester, fake);

    await tester.tap(find.widgetWithText(FilledButton, '追加'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);

    expect(find.text('詳細を見る'), findsNothing);
    expect(count(fake, IpcMethods.macroPlan), 1);
    expect(count(fake, IpcMethods.macroApply), 1);
    expect(fake.macros, hasLength(1));
    await _unmount(tester);
  });

  for (final status in [ApprovalStatus.unapproved, ApprovalStatus.modified]) {
    testWidgets('$status のマクロの［保存］: 承認ダイアログが出て、詳細を開閉でき、キャンセルで apply されない', (tester) async {
      final fake = FakeMacroDaemon()..macros['copy'] = (Stored(copy, 'rev-a')..status = status);
      await _openMacrosPage(tester, fake);
      await tester.tap(find.text('コピー'));
      await _settle(tester);

      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await _settle(tester);
      expect(find.text('承認されていない内容を承認して保存しますか？'), findsOneWidget);
      expect(find.textContaining('"name": "コピー"'), findsNothing);
      await tester.tap(find.text('詳細を見る'));
      await _settle(tester);
      expect(find.textContaining('"name": "コピー"'), findsWidgets);
      await tester.tap(find.text('詳細を隠す'));
      await _settle(tester);
      expect(find.textContaining('"name": "コピー"'), findsNothing);

      await tester.tap(find.text('キャンセル'));
      await _settle(tester);
      expect(count(fake, IpcMethods.macroPlan), 1);
      expect(count(fake, IpcMethods.macroApply), 0);

      // 承認すると apply される（キャンセル後に busy が残らず、もう一度押せる）
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await _settle(tester);
      await tester.tap(find.text('承認して保存'));
      await _settle(tester);
      expect(count(fake, IpcMethods.macroApply), 1);
      expect(fake.macros['copy']!.def.name, 'コピー');
      expect(find.text('マクロ copy を保存しました'), findsOneWidget);
      await _unmount(tester);
    });
  }

  testWidgets('承認済みのマクロの複製の保存はダイアログなし、未承認のマクロの複製の保存はダイアログあり', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['raw'] = (Stored(MacroDef(id: 'raw', name: '下書き元', actions: copy.actions), 'rev-b')..status = ApprovalStatus.unapproved);
    await _openMacrosPage(tester, fake);

    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '複製'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);
    expect(find.text('詳細を見る'), findsNothing);
    expect(fake.macros.keys, contains('copy-copy'));
    expect(count(fake, IpcMethods.macroApply), 1);

    await tester.tap(find.text('下書き元'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '複製'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);
    expect(find.text('このマクロを承認して保存しますか？'), findsOneWidget);
    expect(find.text('詳細を見る'), findsOneWidget);
    expect(count(fake, IpcMethods.macroApply), 1);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);

    // 下書きを開き直す・新規にすると印は消える
    // 編集中（未承認マクロの複製）から別のマクロを開く。確認ダイアログは出ない
    await tester.tap(find.text('コピー').first);
    await _settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '追加'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);
    expect(find.text('詳細を見る'), findsNothing);
    expect(count(fake, IpcMethods.macroApply), 2);
    await _unmount(tester);
  });

  Finder undoAction() => find.descendant(of: find.byType(SnackBar), matching: find.text('元に戻す'));
  Finder nameField(String v) => find.byWidgetPredicate((w) => w is EditableText && w.controller.text == v);

  testWidgets('編集中に別のマクロを開くと確認なしで移り、トーストの［元に戻す］で直前の編集に戻せる', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['other'] = Stored(MacroDef(id: 'other', name: '別', actions: copy.actions), 'rev-b');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);

    await tester.tap(find.text('別'));
    await _settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('「コピーする」の未保存の変更を破棄して別のマクロを開きました'), findsOneWidget);
    expect(nameField('別'), findsOneWidget);

    await tester.tap(undoAction());
    await _settle(tester);
    expect(nameField('コピーする'), findsOneWidget);
    expect(find.text('元に戻す'), findsWidgets);

    // 復元した編集は、元の baseRevision のまま保存できる
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);
    expect(fake.macros['copy']!.def.name, 'コピーする');
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('編集中に［追加］しても確認なしで進み、［元に戻す］で戻せる', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = Stored(copy, 'rev-a');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);

    await tester.tap(find.widgetWithText(FilledButton, '追加'));
    await _settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(nameField('新しいマクロ'), findsOneWidget);
    expect(find.textContaining('新しいマクロを作りました'), findsOneWidget);

    await tester.tap(undoAction());
    await _settle(tester);
    expect(nameField('コピーする'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('触っていない新規から別のマクロを開いても、戻すためのトーストは出ない', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = Stored(copy, 'rev-a');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.widgetWithText(FilledButton, '追加'));
    await _settle(tester);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    expect(find.byType(SnackBar), findsNothing);
    expect(nameField('コピー'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('編集中に［複製］しても確認なしで進み、未承認マクロの複製の保存は［元に戻す］のあとも承認ダイアログを通る', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['raw'] = (Stored(MacroDef(id: 'raw', name: '下書き元', actions: copy.actions), 'rev-b')..status = ApprovalStatus.unapproved);
    await _openMacrosPage(tester, fake);

    // 未承認マクロの複製（fromUnapproved）を編集中にする
    await tester.tap(find.text('下書き元'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '複製'));
    await _settle(tester);
    expect(nameField('下書き元 のコピー'), findsOneWidget);

    // 承認済みの「コピー」を開いて、複製もする。どちらも確認なし
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(nameField('コピー'), findsOneWidget);

    await tester.tap(undoAction());
    await _settle(tester);
    expect(nameField('下書き元 のコピー'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);
    expect(find.text('このマクロを承認して保存しますか？'), findsOneWidget);
    expect(count(fake, IpcMethods.macroApply), 0);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    await _unmount(tester);
  });

  testWidgets('未承認マクロを編集中に別のマクロを開いて［元に戻す］すると、承認ダイアログの要否（originalStatus）も戻る', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['raw'] = (Stored(MacroDef(id: 'raw', name: '下書き元', actions: copy.actions), 'rev-b')..status = ApprovalStatus.modified);
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('下書き元'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), '直した');
    await _settle(tester, 2);

    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.tap(undoAction());
    await _settle(tester);
    expect(nameField('直した'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);
    expect(find.text('承認されていない内容を承認して保存しますか？'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    await _unmount(tester);
  });

  testWidgets('別のマクロを開けなかったら、編集を失わず破棄のトーストも出さない', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['other'] = Stored(MacroDef(id: 'other', name: '別', actions: copy.actions), 'rev-b');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);

    fake.macros.remove('other'); // 一覧にはまだ出ている
    await tester.tap(find.text('別'));
    await _settle(tester);
    expect(find.textContaining('破棄して'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(nameField('コピーする'), findsOneWidget);
    expect(find.textContaining('not found'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('置き換えたあとに手で編集していたら、［元に戻す］でその変更を黙って捨てない', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['other'] = Stored(MacroDef(id: 'other', name: '別', actions: copy.actions), 'rev-b');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);
    await tester.tap(find.text('別'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), '別を直した');
    await _settle(tester, 2);

    await tester.tap(undoAction());
    await _settle(tester);
    expect(find.textContaining('元に戻しませんでした'), findsOneWidget);
    expect(nameField('別を直した'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('保存中（busy）は［元に戻す］で復元しない', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['other'] = Stored(MacroDef(id: 'other', name: '別', actions: copy.actions), 'rev-b');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);
    await tester.tap(find.text('別'));
    await _settle(tester);

    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    container.read(macrosControllerProvider.notifier).setBusy(true);
    await tester.pump();
    await tester.tap(undoAction());
    await _settle(tester);
    expect(find.textContaining('保存中のため'), findsOneWidget);
    expect(nameField('別'), findsOneWidget);
    container.read(macrosControllerProvider.notifier).setBusy(false);
    await _unmount(tester);
  });

  testWidgets('他の画面へ移ったあとに［元に戻す］を押しても例外にならない', (tester) async {
    final fake = FakeMacroDaemon()
      ..macros['copy'] = Stored(copy, 'rev-a')
      ..macros['other'] = Stored(MacroDef(id: 'other', name: '別', actions: copy.actions), 'rev-b');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);
    await tester.tap(find.text('別'));
    await _settle(tester);

    await tester.tap(find.text('診断'));
    await _settle(tester, 8);
    await tester.tap(undoAction());
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('削除は短い確認ダイアログが出て、キャンセルで削除されない', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = Stored(copy, 'rev-a');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);

    await tester.tap(find.widgetWithText(TextButton, '削除'));
    await _settle(tester);
    expect(find.text('マクロを削除しますか？'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    expect(fake.macros, contains('copy'));
    expect(count(fake, IpcMethods.macroApply), 0);

    await tester.tap(find.widgetWithText(TextButton, '削除'));
    await _settle(tester);
    await tester.tap(find.text('承認して削除'));
    await _settle(tester);
    expect(fake.macros, isEmpty);
    await _unmount(tester);
  });

  testWidgets('［テスト実行］の結果はスナックバーに1回だけ出る', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = Stored(copy, 'rev-a');
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('コピー'));
    await _settle(tester);

    await tester.tap(find.widgetWithText(OutlinedButton, 'テスト実行'));
    await _settle(tester);
    expect(_methods(fake), contains(IpcMethods.macroTest));
    expect(find.textContaining('マクロ copy を実行しました'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('画面の外で実行されたマクロの結果（macro.executed）も知らせる', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = Stored(copy, 'rev-a');
    await _openMacrosPage(tester, fake);
    fake.emit(const MacroExecutedEvent(MacroExecuted(id: 'copy', ok: false, errorCode: 'timeout', message: 'タイムアウト')));
    await _settle(tester);
    expect(find.textContaining('マクロ copy が失敗しました: タイムアウト'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('変更されたユーザー定義アクションは全ファイルを見せてから再承認する', (tester) async {
    final fake = FakeMacroDaemon()
      ..actions['hello'] = const ActionDetail(
        id: 'hello',
        name: 'あいさつ',
        status: ApprovalStatus.modified,
        hash: '0123456789abcdef0123',
        params: [ParamDef(name: 'who', type: ParamType.string, required: true)],
        runLinux: 'run.sh',
        files: [
          FileEntry(path: 'action.atact', size: 10, content: '{"format":1}'),
          FileEntry(path: 'run.sh', size: 20, content: r'echo "hi $ATELIER_ARG_WHO"'),
        ],
        changedFiles: [FileChange(path: 'run.sh', change: 'modified')],
      );
    await _openMacrosPage(tester, fake);
    await tester.tap(find.text('アクション'));
    await _settle(tester);
    expect(find.text('承認後に変更'), findsOneWidget);
    await tester.tap(find.text('あいさつ'));
    await _settle(tester);

    await tester.tap(find.widgetWithText(FilledButton, '再承認'));
    await _settle(tester);
    expect(find.text('ユーザー定義アクションを承認しますか？'), findsOneWidget);
    expect(find.text('echo "hi \$ATELIER_ARG_WHO"'), findsWidgets);
    expect(find.text('変更: run.sh'), findsOneWidget);
    await tester.tap(find.text('承認する'));
    await _settle(tester);
    expect(fake.actions['hello']!.status, ApprovalStatus.approved);
    expect(find.textContaining('アクション hello を承認しました'), findsOneWidget);
    await _unmount(tester);
  });
}
