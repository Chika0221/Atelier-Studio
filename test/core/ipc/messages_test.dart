// protocol/fixtures/*.jsonl の全行を「デコード → エンコード → 再デコード」して同じ値に戻るか（ipc.md §8）。
import 'dart:convert';
import 'dart:io';

import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:flutter_test/flutter_test.dart';

List<Map<String, Object?>> _lines(String name) =>
    File('protocol/fixtures/$name')
        .readAsLinesSync()
        .where((l) => l.trim().isNotEmpty)
        .map((l) => (jsonDecode(l) as Map).cast<String, Object?>())
        .toList();

/// JSON の値として同じか（0 と 0.0 は同じとみなす）。
bool _deepEq(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length && a.keys.every((k) => b.containsKey(k) && _deepEq(a[k], b[k]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEq(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

Object? _reencode(Map<String, Object?> json) => jsonDecode(jsonEncode(json));

void main() {
  final requests = _lines('requests.jsonl');
  final methodById = {for (final r in requests) r['id'] as int: r['method'] as String};

  test('requests.jsonl が往復で変わらない', () {
    for (final line in requests) {
      expect(classifyMessage(line), IpcMessageKind.request);
      final req = IpcRequest.fromJson(line);
      // params を型付きで読めるものは型を通す
      final params = switch (req.method) {
        IpcMethods.hello => HelloParams.fromJson(req.params).toJson(),
        IpcMethods.keymapSetKey => SetKeyParams.fromJson(req.params).toJson(),
        IpcMethods.keymapApply => ApplyParams.fromJson(req.params).toJson(),
        IpcMethods.macroPlan => MacroPlanParams.fromJson(req.params).toJson(),
        IpcMethods.actionPlan => ActionPlanParams.fromJson(req.params).toJson(),
        IpcMethods.bundleExport => BundleExportParams.fromJson(req.params).toJson(),
        IpcMethods.bundleInspect => BundleInspectParams.fromJson(req.params).toJson(),
        IpcMethods.bundleImport => BundleImportParams.fromJson(req.params).toJson(),
        IpcMethods.actionCreate => ActionCreateParams.fromJson(req.params).toJson(),
        _ => req.params,
      };
      final out = IpcRequest(id: req.id, method: req.method, params: params).toJson();
      expect(_deepEq(_reencode(out), line), isTrue, reason: '$line');
    }
  });

  test('responses.jsonl が往復で変わらず、result が要求の型で読める', () {
    for (final line in _lines('responses.jsonl')) {
      expect(classifyMessage(line), IpcMessageKind.response);
      final resp = IpcResponse.fromJson(line);
      expect(_deepEq(_reencode(resp.toJson()), line), isTrue, reason: '$line');
      final error = resp.error;
      if (error != null) {
        // data があるものは決めた型で読める（ipc.md §4.7）
        final data = error.data;
        if (data != null) {
          final typed = switch (error.code) {
            IpcError.conflict => ApplyConflictData.fromJson(data).toJson(),
            IpcError.verifyFailed || IpcError.deviceError => ApplyPartialData.fromJson(data).toJson(),
            IpcError.guardrailBlocked => GuardrailData.fromJson(data).toJson(),
            final c => fail('data の型が決まっていないコード: $c'),
          };
          expect(_deepEq(_reencode(typed), data), isTrue, reason: '$line');
        }
        continue;
      }

      final result = (resp.result as Map).cast<String, Object?>();
      // `no_wait` で承認待ちに入った応答は、要求の method に関係なく同じ形（§4.41）
      if (result.containsKey('queued')) {
        expect(_deepEq(_reencode(QueuedResult.fromJson(result).toJson()), result), isTrue, reason: '$line');
        continue;
      }
      final typed = switch (methodById[resp.id]) {
        IpcMethods.hello => HelloResult.fromJson(result).toJson(),
        IpcMethods.diagnosticsGet => Diagnostics.fromJson(result).toJson(),
        IpcMethods.vialModeGet || IpcMethods.vialModeSet => VialMode.fromJson(result).toJson(),
        IpcMethods.keyboardGet => KeyboardStatus.fromJson(result).toJson(),
        IpcMethods.keymapGet => KeymapData.fromJson(result).toJson(),
        IpcMethods.keymapSetKey => SetKeyResult.fromJson(result).toJson(),
        IpcMethods.keymapApply => ApplyResult.fromJson(result).toJson(),
        IpcMethods.macroList => MacroListResult.fromJson(result).toJson(),
        IpcMethods.macroGet => MacroGetResult.fromJson(result).toJson(),
        IpcMethods.macroPlan => MacroPlanResult.fromJson(result).toJson(),
        IpcMethods.macroApply => MacroApplyResult.fromJson(result).toJson(),
        IpcMethods.macroTest => MacroTestResult.fromJson(result).toJson(),
        IpcMethods.actionList => ActionListResult.fromJson(result).toJson(),
        IpcMethods.actionGet => ActionGetResult.fromJson(result).toJson(),
        IpcMethods.actionPlan => ActionPlanResult.fromJson(result).toJson(),
        IpcMethods.actionApply => ActionApplyResult.fromJson(result).toJson(),
        IpcMethods.historyList => HistoryListResult.fromJson(result).toJson(),
        IpcMethods.historyGet => HistoryGetResult.fromJson(result).toJson(),
        IpcMethods.historyUndo ||
        IpcMethods.historyRedo ||
        IpcMethods.historyGoto => HistoryMoveResult.fromJson(result).toJson(),
        IpcMethods.historyUndoNow || IpcMethods.historyRedoNow => HistoryWriteResult.fromJson(result).toJson(),
        IpcMethods.approvalList => ApprovalListResult.fromJson(result).toJson(),
        IpcMethods.approvalApprove || IpcMethods.approvalReject => ApprovalResolved.fromJson(result).toJson(),
        IpcMethods.approvalStatus => ApprovalStatusResult.fromJson(result).toJson(),
        IpcMethods.auditList => AuditListResult.fromJson(result).toJson(),
        IpcMethods.bundleExport => BundleExportResult.fromJson(result).toJson(),
        IpcMethods.bundleInspect => BundleInspectResult.fromJson(result).toJson(),
        IpcMethods.bundleImport => BundleImportResult.fromJson(result).toJson(),
        IpcMethods.actionCreate => ActionCreateResult.fromJson(result).toJson(),
        IpcMethods.audioList => AudioState.fromJson(result).toJson(),
        IpcMethods.audioSetVolume || IpcMethods.audioSetMute => AudioApp.fromJson(result).toJson(),
        IpcMethods.macroRequestApply => MacroApplyResult.fromJson(result).toJson(),
        IpcMethods.macroRequestTest => MacroTestResult.fromJson(result).toJson(),
        IpcMethods.approvalApproveMacro => ApprovalResolved.fromJson(result).toJson(),
        IpcMethods.trialGet => TrialGetResult.fromJson(result).toJson(),
        IpcMethods.trialKeep || IpcMethods.trialRevert => TrialEnded.fromJson(result).toJson(),
        final m => fail('id ${resp.id} の要求（$m）が requests.jsonl にありません'),
      };
      expect(_deepEq(_reencode(typed), result), isTrue, reason: '$line');
    }
  });

  test('events.jsonl が往復で変わらず、既知のイベントとして読める', () {
    for (final line in _lines('events.jsonl')) {
      expect(classifyMessage(line), IpcMessageKind.event);
      final ev = IpcEvent.fromJson(line);
      expect(ev, isNot(isA<UnknownEvent>()), reason: '$line');
      expect(_deepEq(_reencode(ev.toJson()), line), isTrue, reason: '$line');
    }
  });

  test('未知のキー・未知のイベント・未知の状態は無視して読める', () {
    final ev = IpcEvent.fromJson({
      'event': 'vial_mode.changed',
      'data': {'active': true, 'future': 1},
    });
    expect((ev as VialModeChanged).mode.active, isTrue);
    expect(IpcEvent.fromJson({'event': 'something.new', 'data': {}}), isA<UnknownEvent>());
    final st = KeyboardStatus.fromJson({'status': 'brand_new_state'});
    expect(st.state, KeyboardState.unknown);
    expect(st.toJson()['status'], 'brand_new_state');
  });

  test('error の data は任意で、無ければ書かない', () {
    final plain = IpcError.fromJson({'code': 'conflict', 'message': 'x'});
    expect(plain.data, isNull);
    expect(plain.toJson().containsKey('data'), isFalse);
    final withData = IpcError.fromJson({
      'code': 'conflict',
      'message': 'x',
      'data': {
        'conflicts': [
          {'layer': 0, 'row': 1, 'col': 2, 'expected': 4, 'actual': 5},
        ],
      },
    });
    final c = ApplyConflictData.fromJson(withData.data!).conflicts.single;
    expect((c.layer, c.row, c.col, c.expected, c.actual), (0, 1, 2, 4, 5));
  });

  test('マクロの Action は知らない type・フィールドも壊さずに往復する', () {
    final a = MacroAction.fromJson({'type': 'future_action', 'x': 1, 'y': 'z'});
    expect(a.type, 'future_action');
    expect(a.toJson(), {'type': 'future_action', 'x': 1, 'y': 'z'});
    final b = const MacroAction(MacroAction.runCommand).withField('command', 'ls').withField('timeout_ms', 5000);
    expect(b.toJson(), {'type': 'run_command', 'command': 'ls', 'timeout_ms': 5000});
    expect(b.withField('timeout_ms', null).toJson(), {'type': 'run_command', 'command': 'ls'});
  });

  test('診断の uinput は任意（古いデーモンは送らない）', () {
    final d = Diagnostics.fromJson({
      'hid': {'status': 'ok'},
      'audio': {'status': 'ok'},
      'udev': {'status': 'ok'},
    });
    expect(d.uinput, isNull);
    expect(d.toJson().containsKey('uinput'), isFalse);
  });

  test('履歴の項目は target が keymap なら状態を読め、apply の history_goto は任意', () {
    final e = HistoryEntry.fromJson({
      'id': 1,
      'at': '2026-12-19T00:00:00Z',
      'source': 'gui',
      'target': 'keymap',
      'summary': 'x',
      'before': {
        'layers': 1,
        'rows': 1,
        'cols': 1,
        'keymap': [
          [
            [4],
          ],
        ],
      },
      'after': {
        'layers': 1,
        'rows': 1,
        'cols': 1,
        'keymap': [
          [
            [5],
          ],
        ],
      },
    });
    expect(e.keymapBefore!.keycodeAt(0, 0, 0), 4);
    expect(e.keymapAfter!.keycodeAt(0, 0, 0), 5);
    expect(e.toJson().containsKey('approval'), isFalse);
    expect(const ApplyParams(changes: []).toJson().containsKey('history_goto'), isFalse);
    expect(ApplyParams.fromJson({'changes': [], 'history_goto': 3}).historyGoto, 3);
  });
}
