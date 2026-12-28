// AI（CLI・エージェント）連携の GUI: 承認待ち件数 → 承認ダイアログ → 承認 / 却下、「AI が n 件変更」バナーと［元に戻す］、
// AI が先に変えたキーの競合、監査ログ画面。偽のデーモン（DaemonApi）で確かめる。
import 'dart:async';
import 'dart:convert';

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

const _kb = KeyboardInfo(
  name: 'Test Board',
  vendorId: 0xFEED,
  productId: 1,
  path: '/dev/hidraw7',
  viaProtocol: 9,
  vialProtocol: 6,
  keyboardUid: '1122334455667788',
);

const _layout = KeyboardLayout(
  keys: [
    LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1),
    LayoutKey(row: 0, col: 1, x: 1, y: 0, w: 1, h: 1),
    LayoutKey(row: 0, col: 2, x: 2, y: 0, w: 1.5, h: 1),
  ],
  labels: [],
  choices: [],
);

KeymapData _data(List<int> row) => KeymapData(
  layers: 1,
  rows: 1,
  cols: 3,
  keycodeVersion: 6,
  layout: _layout,
  keymap: [
    [row],
  ],
);

KeymapState _state(List<int> row) => KeymapState(
  layers: 1,
  rows: 1,
  cols: 3,
  keymap: [
    [row],
  ],
);

class FakeAgentDaemon implements DaemonApi {
  FakeAgentDaemon() {
    keymap = _data([0x04, 0x05, 0x06]);
  }

  late KeymapData keymap;
  final calls = <(String, Map<String, Object?>)>[];
  final _events = StreamController<IpcEvent>.broadcast();
  final _done = Completer<void>();
  final pending = <Pending>[];
  List<AuditEntry> audit = [];

  /// AI が書いた履歴の項目（id 1: 0x04 → 0x07 を (0,0) に）。null なら履歴は空。
  ({KeymapState before, KeymapState after})? entry;
  int cursor = 0;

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

  HistorySummary _summary() {
    final e = entry!;
    final diff = [
      for (var c = 0; c < 3; c++)
        if (e.before.keycodeAt(0, 0, c) != e.after.keycodeAt(0, 0, c))
          KeyDiff(layer: 0, row: 0, col: c, before: e.before.keycodeAt(0, 0, c), after: e.after.keycodeAt(0, 0, c)),
    ];
    return HistorySummary(
      id: 1,
      at: '2026-12-19T12:00:00+09:00',
      source: HistorySource.agent,
      target: 'keymap',
      summary: '${diff.length} キー',
      changedCount: diff.length,
      changes: diff,
    );
  }

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    calls.add((method, params));
    switch (method) {
      case IpcMethods.keyboardGet:
        return const KeyboardStatus(state: KeyboardState.connected, wireStatus: 'connected', keyboard: _kb).toJson();
      case IpcMethods.diagnosticsGet:
        return const Diagnostics(
          hid: Check(status: 'ok'),
          audio: Check(status: 'ok'),
          udev: Check(status: 'ok'),
        ).toJson();
      case IpcMethods.keymapGet:
        return keymap.toJson();
      case IpcMethods.approvalList:
        return ApprovalListResult(List.of(pending)).toJson();
      case IpcMethods.approvalApprove:
        pending.removeWhere((p) => p.id == params['id']);
        return ApprovalResolved(id: params['id'] as String, outcome: ApprovalOutcome.approved).toJson();
      case IpcMethods.approvalApproveMacro:
        pending.removeWhere((p) => p.id == params['id']);
        return ApprovalResolved(id: params['id'] as String, outcome: ApprovalOutcome.approved).toJson();
      case IpcMethods.approvalReject:
        pending.removeWhere((p) => p.id == params['id']);
        return ApprovalResolved(id: params['id'] as String, outcome: ApprovalOutcome.rejected).toJson();
      case IpcMethods.auditList:
        return AuditListResult(audit).toJson();
      case IpcMethods.historyList:
        return HistoryListResult(
          keyboardUid: _kb.keyboardUid,
          cursor: cursor,
          entries: entry == null ? [] : [_summary()],
        ).toJson();
      case IpcMethods.historyGet:
        final e = entry!;
        return HistoryGetResult(
          HistoryEntry(
            id: 1,
            at: '2026-12-19T12:00:00+09:00',
            source: HistorySource.agent,
            target: 'keymap',
            summary: _summary().summary,
            before: e.before.toJson(),
            after: e.after.toJson(),
          ),
        ).toJson();
      case IpcMethods.historyUndo:
        cursor = 0;
        return HistoryMoveResult(cursor: 0, keymap: entry!.before, entry: _summary()).toJson();
    }
    throw IpcError(IpcError.unknownMethod, method);
  }
}

Pending _pending({String id = 'ap-1', List<Finding> findings = const []}) => Pending(
  id: id,
  at: '2026-12-19T12:00:00Z',
  expiresAt: '2026-12-19T12:02:00Z',
  expiresInSecs: 120,
  source: HistorySource.agent,
  method: 'keymap.apply',
  command: 'atelier keymap apply km.yaml',
  summary: '1 キー（L0）',
  keyboardUid: _kb.keyboardUid,
  changedCount: 1,
  changes: const [KeyDiff(layer: 0, row: 0, col: 0, before: 0x04, after: 0x07)],
  findings: findings,
);

/// マクロの承認待ち。`command` には、書字方向を切り替える文字と改行を混ぜる。
Pending _macroPending(String kind) {
  String file(String command) => const JsonEncoder.withIndent('  ').convert({
    'format': 1,
    'id': 'hello',
    'name': 'あいさつ',
    'actions': [
      {'type': 'run_command', 'command': command},
    ],
  });
  return Pending(
    id: 'ap-m',
    at: '2026-12-24T12:00:00Z',
    expiresAt: '2026-12-24T12:02:00Z',
    expiresInSecs: 120,
    source: HistorySource.agent,
    method: 'macro.request_apply',
    command: 'macro apply hello',
    summary: 'AI がマクロ「あいさつ」（hello）を保存しようとしています',
    keyboardUid: '',
    changedCount: 0,
    changes: const [],
    findings: const [],
    macro: MacroReview(
      kind: kind,
      id: 'hello',
      name: 'あいさつ',
      before: kind == MacroReviewKind.save ? file('echo old') : file('echo one\necho \u202Etwo'),
      after: kind == MacroReviewKind.save ? file('echo one\necho \u202Etwo') : null,
      digest: 'digest-1',
    ),
  );
}

Future<void> _pumpApp(WidgetTester tester, DaemonApi api) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(() async => api)],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester, 10);
}

Future<void> _settle(WidgetTester tester, [int n = 5]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

void main() {
  for (final (kind, title, button) in [
    (MacroReviewKind.save, 'AI のマクロの保存を承認しますか？', '承認して保存'),
    (MacroReviewKind.delete, 'AI のマクロの削除を承認しますか？', '承認して削除'),
    (MacroReviewKind.test, 'AI のマクロの実行を承認しますか？', '承認して実行'),
  ]) {
    testWidgets('マクロの承認（$kind）はコマンド全文を出し、表示した内容の digest で承認する', (tester) async {
      final fake = FakeAgentDaemon();
      await _pumpApp(tester, fake);
      fake.pending.add(_macroPending(kind));
      fake.emit(ApprovalCreatedEvent(fake.pending.first));
      await _settle(tester);
      await tester.tap(find.text('承認待ち 1'));
      await _settle(tester);

      expect(find.text(title), findsOneWidget);
      expect(find.textContaining('マクロ: あいさつ（ID: hello）'), findsOneWidget);
      // 改行はそのまま、見えない文字は見える形にする
      expect(find.text('echo one\necho ⟨U+202E⟩two'), findsOneWidget);
      expect(find.text('差分'), kind == MacroReviewKind.save ? findsOneWidget : findsNothing);
      expect(find.text('ファイルの全文'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, button));
      await _settle(tester);
      final (method, params) = fake.calls.lastWhere((c) => c.$1.startsWith('approval.approve'));
      expect(method, IpcMethods.approvalApproveMacro);
      expect(params, {'id': 'ap-m', 'digest': 'digest-1'});
      await _unmount(tester);
    });
  }

  testWidgets('承認待ちの件数がタイトル行に出て、押すと承認ダイアログ（差分・警告・期限）が開き、承認で approval.approve', (tester) async {
    final fake = FakeAgentDaemon();
    await _pumpApp(tester, fake);
    expect(find.textContaining('承認待ち'), findsNothing);

    fake.pending.add(
      _pending(
        findings: const [Finding(guard: 'G3', code: 'x', message: 'Esc が無くなります', blocking: false)],
      ),
    );
    fake.emit(ApprovalCreatedEvent(fake.pending.first));
    await _settle(tester);
    expect(find.text('承認待ち 1'), findsOneWidget);

    await tester.tap(find.text('承認待ち 1'));
    await _settle(tester);
    expect(find.text('AI の変更を承認しますか？'), findsOneWidget);
    expect(find.text('呼び出し元: エージェント'), findsOneWidget);
    expect(find.text(r'$ atelier keymap apply km.yaml'), findsOneWidget);
    expect(find.textContaining('警告 [G3] Esc が無くなります'), findsOneWidget);
    expect(find.text('L0 R0C0 KC_A → KC_D'), findsOneWidget);
    expect(find.textContaining('期限まで'), findsOneWidget);
    expect(find.text('AI が操作中'), findsWidgets); // ウィンドウ全体とダイアログ

    await tester.tap(find.text('承認して書き込む'));
    await _settle(tester);
    expect(fake.calls.any((c) => c.$1 == IpcMethods.approvalApprove && c.$2['id'] == 'ap-1'), isTrue);
    expect(find.text('AI の変更を承認しますか？'), findsNothing, reason: '片付いたら閉じる');
    expect(find.textContaining('承認待ち'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('却下すると approval.reject を呼び、件数が 0 に戻る', (tester) async {
    final fake = FakeAgentDaemon()..pending.add(_pending());
    await _pumpApp(tester, fake); // 起動時の approval.list で拾う
    expect(find.text('承認待ち 1'), findsOneWidget);
    await tester.tap(find.text('承認待ち 1'));
    await _settle(tester);
    await tester.tap(find.text('却下'));
    await _settle(tester);
    expect(fake.calls.any((c) => c.$1 == IpcMethods.approvalReject), isTrue);
    expect(find.textContaining('承認待ち'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('approval.resolved（期限切れなど）が届いたら件数から外れる', (tester) async {
    final fake = FakeAgentDaemon()..pending.add(_pending());
    await _pumpApp(tester, fake);
    expect(find.text('承認待ち 1'), findsOneWidget);
    fake.emit(const ApprovalResolvedEvent(ApprovalResolved(id: 'ap-1', outcome: ApprovalOutcome.expired)));
    await _settle(tester);
    expect(find.textContaining('承認待ち'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('AI が書いたら「AI が n 件変更」バナー。［元に戻す］は履歴を下書きとして開くだけで書き込まない', (tester) async {
    final fake = FakeAgentDaemon()
      ..keymap = _data([0x07, 0x05, 0x06])
      ..entry = (before: _state([0x04, 0x05, 0x06]), after: _state([0x07, 0x05, 0x06]))
      ..cursor = 1;
    await _pumpApp(tester, fake);
    expect(find.textContaining('AI が'), findsNothing);

    fake.emit(
      HistoryChangedEvent(
        HistoryChanged(
          keyboardUid: _kb.keyboardUid,
          cursor: 1,
          source: HistorySource.agent,
          entryId: 1,
          changedCount: 1,
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('AI が 1 件変更しました（エージェント）'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_D（AI が変更）'), findsOneWidget, reason: 'AI が触ったキーに印');
    expect(find.text('AI が操作中'), findsWidgets);

    await tester.tap(find.text('元に戻す'));
    await _settle(tester, 8);
    expect(fake.calls.any((c) => c.$1 == IpcMethods.historyUndo), isTrue);
    expect(fake.calls.any((c) => c.$1 == IpcMethods.keymapApply), isFalse, reason: '承認前に書き込まない');
    expect(find.textContaining('AI が 1 件変更しました'), findsNothing, reason: 'バナーは閉じる');
    expect(find.textContaining('履歴の時点'), findsOneWidget);
    expect(find.byTooltip('(0, 0)  KC_A（未適用）'), findsOneWidget, reason: '1つ前の状態が下書きに入る');
    await _unmount(tester);
  });

  testWidgets('下書きしたキーを AI が先に変えたら「AI が先に変更しました」と聞く', (tester) async {
    final fake = FakeAgentDaemon();
    await _pumpApp(tester, fake);
    // (0,1) を下書きする
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await _settle(tester, 4);
    await tester.enterText(find.byType(SearchBar), 'KC_C');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('KC_C\n0x0006'));
    await _settle(tester, 4);

    // AI が同じキーを書いた（keymap.changed が先、history.changed が後）
    fake.keymap = _data([0x04, 0x09, 0x06]);
    fake.emit(const KeymapChangedEvent(KeyChanged(layer: 0, row: 0, col: 1, keycode: 0x09)));
    await tester.pump(const Duration(milliseconds: 50));
    fake.emit(
      HistoryChangedEvent(
        HistoryChanged(
          keyboardUid: _kb.keyboardUid,
          cursor: 1,
          source: HistorySource.agent,
          entryId: 1,
          changedCount: 1,
        ),
      ),
    );
    await _settle(tester, 6);
    expect(find.text('AI が先に変更しました'), findsOneWidget);
    expect(find.text('AI の変更を残す'), findsOneWidget);
    expect(find.text('下書きを残す'), findsOneWidget);
    await tester.tap(find.text('下書きを残す'));
    await _settle(tester);
    await _unmount(tester);
  });

  testWidgets('人間の CLI 書き込みは AI 扱いにならず、控えめな通知と元に戻すだけ出る', (tester) async {
    final fake = FakeAgentDaemon()
      ..keymap = _data([0x07, 0x05, 0x06])
      ..entry = (before: _state([0x04, 0x05, 0x06]), after: _state([0x07, 0x05, 0x06]))
      ..cursor = 1;
    await _pumpApp(tester, fake);
    fake.emit(
      HistoryChangedEvent(
        HistoryChanged(keyboardUid: _kb.keyboardUid, cursor: 1, source: HistorySource.cli, entryId: 1, changedCount: 2),
      ),
    );
    await _settle(tester, 6);
    expect(find.text('CLI で 2 件変更しました'), findsOneWidget);
    expect(find.text('元に戻す'), findsOneWidget);
    expect(find.textContaining('AI が'), findsNothing, reason: 'AI のバナー・ラベルは出ない');
    await tester.tap(find.text('元に戻す'));
    await _settle(tester, 8);
    expect(fake.calls.any((c) => c.$1 == IpcMethods.historyUndo), isTrue);
    await _unmount(tester);
  });

  testWidgets('CLI の書き込みの通知は、続けて来たら新しいものに替わり、放っておけば消える', (tester) async {
    final fake = FakeAgentDaemon()..cursor = 1;
    await _pumpApp(tester, fake);
    for (final count in [2, 3]) {
      fake.emit(
        HistoryChangedEvent(
          HistoryChanged(
            keyboardUid: _kb.keyboardUid,
            cursor: count,
            source: HistorySource.cli,
            entryId: count,
            changedCount: count,
          ),
        ),
      );
      await _settle(tester, 8);
    }
    expect(find.text('CLI で 2 件変更しました'), findsNothing);
    expect(find.text('CLI で 3 件変更しました'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester, 8);
    expect(find.textContaining('CLI で'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('下書きしたキーを CLI が先に変えたら「CLI で先に変更されました」と聞く', (tester) async {
    final fake = FakeAgentDaemon();
    await _pumpApp(tester, fake);
    await tester.tap(find.byTooltip('(0, 1)  KC_B'));
    await _settle(tester, 4);
    await tester.enterText(find.byType(SearchBar), 'KC_C');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('KC_C\n0x0006'));
    await _settle(tester, 4);
    fake.keymap = _data([0x04, 0x09, 0x06]);
    fake.emit(const KeymapChangedEvent(KeyChanged(layer: 0, row: 0, col: 1, keycode: 0x09)));
    await tester.pump(const Duration(milliseconds: 50));
    fake.emit(
      HistoryChangedEvent(
        HistoryChanged(keyboardUid: _kb.keyboardUid, cursor: 1, source: HistorySource.cli, entryId: 1, changedCount: 1),
      ),
    );
    await _settle(tester, 6);
    expect(find.text('CLI で先に変更されました'), findsOneWidget);
    expect(find.text('CLI の変更を残す'), findsOneWidget);
    await tester.tap(find.text('下書きを残す'));
    await _settle(tester);
    await _unmount(tester);
  });

  testWidgets('設定に監査ログの画面があり、呼び出し元・結果・承認・差分の要約が並ぶ', (tester) async {
    final fake = FakeAgentDaemon()
      ..audit = [
        const AuditEntry(
          at: '2026-12-19T03:00:00Z',
          caller: 'gui',
          command: 'keymap.apply',
          summary: '1 キー（L0）',
          result: AuditResult.ok,
          approval: 'not_required',
          changedCount: 1,
          changes: [KeyDiff(layer: 0, row: 1, col: 0, before: 0xE0, after: 0x2C)],
        ),
        const AuditEntry(
          at: '2026-12-19T04:00:00Z',
          caller: 'agent',
          command: 'atelier keymap apply km.yaml',
          summary: '25 キー',
          result: AuditResult.blocked,
          approval: 'not_required',
          errorCode: 'guardrail_blocked',
          changedCount: 0,
          changes: [],
        ),
      ];
    await _pumpApp(tester, fake);
    await tester.tap(find.text('監査ログ'));
    await _settle(tester, 6);
    expect(find.text('AI の操作の監査ログ'), findsOneWidget);
    expect(find.text('atelier keymap apply km.yaml'), findsOneWidget);
    expect(find.textContaining('エージェント・ブロック・承認不要'), findsOneWidget);
    expect(find.text('エラー: guardrail_blocked'), findsOneWidget);
    expect(find.textContaining('GUI・成功・承認不要'), findsOneWidget);
    expect(find.text('1 キー: L0 R1C0 KC_LCTRL → KC_SPACE'), findsOneWidget);
    // 新しい順（ブロックが先）
    expect(
      tester.getTopLeft(find.text('atelier keymap apply km.yaml')).dy,
      lessThan(tester.getTopLeft(find.text('keymap.apply')).dy),
    );
    await _unmount(tester);
  });
}
