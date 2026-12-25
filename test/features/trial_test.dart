// 試し打ちの帯: 残り秒数・［維持］・［今すぐ戻す］、後から接続したときの取得、試し打ち中の［適用］の文。
import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/features/keymap/keymap_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app_test.dart' show FakeDaemon;

const _connected = KeyboardStatus(
  state: KeyboardState.connected,
  wireStatus: 'connected',
  keyboard: KeyboardInfo(
    name: 'Test Board',
    vendorId: 0xFEED,
    productId: 1,
    path: '/dev/hidraw7',
    viaProtocol: 9,
    vialProtocol: 6,
    keyboardUid: '1122334455667788',
  ),
);

const _keymap = KeymapData(
  layers: 1,
  rows: 1,
  cols: 1,
  keycodeVersion: 6,
  layout: KeyboardLayout(keys: [LayoutKey(row: 0, col: 0, x: 0, y: 0, w: 1, h: 1)], labels: [], choices: []),
  keymap: [
    [
      [0x04],
    ],
  ],
);

TrialStatus _status(int remaining) =>
    TrialStatus(keyboardUid: '1122334455667788', seconds: 60, remainingSecs: remaining, changedCount: 2);

const _ended = TrialEnded(keyboardUid: '1122334455667788', changedCount: 2);

/// 試し打ちの要求に答える偽デーモン。
class _TrialDaemon extends FakeDaemon {
  _TrialDaemon() : super(_connected, keymap: _keymap);

  TrialStatus? trial;

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    switch (method) {
      case IpcMethods.trialGet:
        calls.add((method, params));
        return TrialGetResult(trial).toJson();
      case IpcMethods.trialKeep:
        calls.add((method, params));
        emit(const TrialKeptEvent(_ended));
        return _ended.toJson();
      case IpcMethods.trialRevert:
        calls.add((method, params));
        emit(const TrialRevertedEvent(_ended));
        return _ended.toJson();
      case IpcMethods.keymapApply when trial != null:
        calls.add((method, params));
        throw const IpcError(IpcError.conflict, '試し打ち中です（残り 9 秒）。維持するか戻してから、もう一度実行してください', {
          'trial_active': true,
          'remaining_secs': 9,
        });
    }
    return super.request(method, params);
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(WidgetTester tester, FakeDaemon fake) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [daemonConnectorProvider.overrideWithValue(() async => fake)],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

final _keep = find.byKey(const ValueKey('trial-keep'));
final _revert = find.byKey(const ValueKey('trial-revert'));

void main() {
  testWidgets('始まると帯に残り秒数が出て減り、［維持］で消える', (tester) async {
    final fake = _TrialDaemon();
    await _pump(tester, fake);
    expect(_keep, findsNothing);

    fake.emit(TrialStartedEvent(_status(60)));
    await _settle(tester);
    expect(find.textContaining('残り 59 秒'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.textContaining('残り 54 秒'), findsOneWidget);

    await tester.tap(_keep);
    await _settle(tester);
    expect(fake.calls.any((c) => c.$1 == IpcMethods.trialKeep), isTrue);
    expect(_keep, findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('後から繋いでも今の状態が出て、［今すぐ戻す］で消える', (tester) async {
    final fake = _TrialDaemon()..trial = _status(30);
    await _pump(tester, fake);
    expect(find.textContaining('試し打ち中'), findsOneWidget);

    await tester.tap(_revert);
    await _settle(tester);
    expect(fake.calls.any((c) => c.$1 == IpcMethods.trialRevert), isTrue);
    expect(_revert, findsNothing);
    await _unmount(tester);
  });

  testWidgets('期限が切れて戻せていない間は［維持］を出さない', (tester) async {
    final fake = _TrialDaemon()..trial = _status(2);
    await _pump(tester, fake);
    await tester.pump(const Duration(seconds: 3));
    expect(find.textContaining('キーボードを繋ぐと元に戻します'), findsOneWidget);
    expect(_keep, findsNothing);
    expect(_revert, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('試し打ち中の［適用］はデーモンの文を出し、下書きを残す', (tester) async {
    final fake = _TrialDaemon()..trial = _status(30);
    await _pump(tester, fake);
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    final ctrl = container.read(keymapControllerProvider.notifier);
    ctrl
      ..select(const (row: 0, col: 0))
      ..edit(0x05);
    final outcome = await ctrl.apply();
    expect(outcome.ok, isFalse);
    expect(outcome.message, contains('維持するか戻してから'));
    expect(container.read(keymapControllerProvider).draft!.count, 1);
    await _unmount(tester);
  });
}
