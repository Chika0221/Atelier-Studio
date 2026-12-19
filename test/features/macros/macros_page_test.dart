// 偽のデーモンで、マクロ画面の「一覧 → 編集 → ［保存］→ 承認ダイアログ（全文）→ apply」と［テスト実行］を確かめる。
import 'dart:async';
import 'dart:convert';

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class _Stored {
  _Stored(this.def, this.revision);
  MacroDef def;
  String revision;
  String status = ApprovalStatus.approved;
}

/// マクロ・アクションだけを持つ偽デーモン（キーボードは未接続）。
class FakeMacroDaemon implements DaemonApi {
  final calls = <(String, Map<String, Object?>)>[];
  final macros = <String, _Stored>{};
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
        macros[id] = _Stored(p.macro!, rev);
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

  testWidgets('一覧から開き、名前を変えて［保存］→ 承認ダイアログに全文 → 承認で apply', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = _Stored(copy, 'rev-a');
    await _openMacrosPage(tester, fake);

    expect(find.text('コピー'), findsOneWidget);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    expect(find.byWidgetPredicate((w) => w is EditableText && w.controller.text == 'LCTL + C'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '名前'), 'コピーする');
    await _settle(tester, 2);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);

    expect(find.text('マクロの変更を承認しますか？'), findsOneWidget);
    expect(find.textContaining('"name": "コピーする"'), findsWidgets);
    expect(find.text('変更点'), findsOneWidget);
    // まだ書いていない
    expect(_methods(fake), isNot(contains(IpcMethods.macroApply)));

    await tester.tap(find.text('承認して保存'));
    await _settle(tester);
    expect(_methods(fake), contains(IpcMethods.macroApply));
    expect(fake.macros['copy']!.def.name, 'コピーする');
    expect(find.textContaining('保存しました'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('承認ダイアログでキャンセルすると何も書かない', (tester) async {
    final fake = FakeMacroDaemon();
    await _openMacrosPage(tester, fake);

    await tester.tap(find.widgetWithText(FilledButton, '追加'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _settle(tester);
    expect(find.text('新しいマクロを承認しますか？'), findsOneWidget);
    expect(find.textContaining('"id": "macro"'), findsWidgets);
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    expect(_methods(fake), contains(IpcMethods.macroPlan));
    expect(_methods(fake), isNot(contains(IpcMethods.macroApply)));
    expect(fake.macros, isEmpty);
    await _unmount(tester);
  });

  testWidgets('［テスト実行］の結果はスナックバーに1回だけ出る', (tester) async {
    final fake = FakeMacroDaemon()..macros['copy'] = _Stored(copy, 'rev-a');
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
    final fake = FakeMacroDaemon()..macros['copy'] = _Stored(copy, 'rev-a');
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
