// 偽のデーモンで、音量画面の一覧・スライダー・ミュート・空と失敗の案内を確かめる。
import 'dart:async';

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

const _firefox = AudioApp(id: 'firefox', name: 'Firefox', volume: 80, muted: false, streams: 2);
const _spotify = AudioApp(id: 'spotify', name: 'Spotify', volume: 150, muted: true, streams: 1);

class _FakeDaemon implements DaemonApi {
  List<AudioApp> apps = [_firefox, _spotify];
  IpcError? listError;
  IpcError? writeError;

  /// 音量の書き込みを止めておく（送信中の状態を作る）。
  Completer<void>? gate;
  final calls = <(String, Map<String, Object?>)>[];
  final _events = StreamController<IpcEvent>.broadcast();

  List<int> get sentVolumes => [
    for (final (m, p) in calls)
      if (m == IpcMethods.audioSetVolume) p['volume'] as int,
  ];

  void emit(IpcEvent e) => _events.add(e);

  @override
  Stream<IpcEvent> get events => _events.stream;
  @override
  Future<void> get done => Completer<void>().future;
  @override
  String get daemonVersion => '0.1.0';
  @override
  Future<void> close() async {}

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    calls.add((method, params));
    switch (method) {
      case IpcMethods.keyboardGet:
        return const KeyboardStatus(state: KeyboardState.notFound, wireStatus: 'not_found').toJson();
      case IpcMethods.audioList:
        if (listError case final e?) throw e;
        return AudioState(apps: apps).toJson();
      case IpcMethods.audioSetVolume || IpcMethods.audioSetMute:
        await gate?.future;
        if (writeError case final e?) throw e;
        final app = apps
            .firstWhere((a) => a.id == params['id'])
            .copyWith(volume: params['volume'] as int?, muted: params['muted'] as bool?);
        apps = [for (final a in apps) a.id == app.id ? app : a];
        return app.toJson();
    }
    throw IpcError(IpcError.unknownMethod, method);
  }
}

Future<void> _settle(WidgetTester tester) async {
  // LoadingIndicator は回り続けるので pumpAndSettle は使わない
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _open(WidgetTester tester, _FakeDaemon fake) async {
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
  await tester.tap(find.text('音量'));
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

Slider _slider(WidgetTester tester, int index) => tester.widget<Slider>(find.byType(Slider).at(index));

void main() {
  testWidgets('一覧を出し、100% を超える値はそのまま表示して勝手に書かない', (tester) async {
    final fake = _FakeDaemon();
    await _open(tester, fake);
    expect(find.text('Firefox'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('150%'), findsOneWidget);
    expect(_slider(tester, 1).value, 100);
    expect(fake.sentVolumes, isEmpty);
    await _unmount(tester);
  });

  testWidgets('ドラッグ中は送信を間引き、最後の値は必ず送る。届いたイベントでつまみは飛ばない', (tester) async {
    final fake = _FakeDaemon()..gate = Completer<void>();
    await _open(tester, fake);
    final s = _slider(tester, 0);
    s.onChangeStart!(80);
    s.onChanged!(70);
    s.onChanged!(60);
    s.onChanged!(50);
    await tester.pump();
    expect(fake.sentVolumes, [70], reason: '応答を待つ間は送らない');

    // 操作中に、古い値のイベントが届く
    fake.emit(const AudioChangedEvent(AudioState(apps: [_firefox, _spotify])));
    await tester.pump();
    expect(_slider(tester, 0).value, 50);
    expect(find.text('50%'), findsOneWidget);

    s.onChangeEnd!(50);
    fake.gate!.complete();
    await _settle(tester);
    expect(fake.sentVolumes, [70, 50]);
    expect(_slider(tester, 0).value, 50);

    // 操作が終われば、外での変化に追従する
    fake.emit(AudioChangedEvent(AudioState(apps: [_firefox.copyWith(volume: 20), _spotify])));
    await _settle(tester);
    expect(_slider(tester, 0).value, 20);
    await _unmount(tester);
  });

  testWidgets('ミュートの切り替え', (tester) async {
    final fake = _FakeDaemon();
    await _open(tester, fake);
    await tester.tap(find.byTooltip('Firefox をミュート'));
    await _settle(tester);
    expect(fake.calls.last.$1, IpcMethods.audioSetMute);
    expect(fake.calls.last.$2, {'id': 'firefox', 'muted': true});
    expect(find.byTooltip('Firefox のミュートを解除'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('書き込みに失敗したら理由を出して、実際の値に戻す', (tester) async {
    final fake = _FakeDaemon()..writeError = const IpcError(IpcError.notFound, '再生中のアプリ firefox がありません');
    await _open(tester, fake);
    final s = _slider(tester, 0);
    s.onChangeStart!(80);
    s.onChanged!(10);
    s.onChangeEnd!(10);
    await _settle(tester);
    expect(find.text('変更できませんでした: 再生中のアプリ firefox がありません'), findsOneWidget);
    expect(_slider(tester, 0).value, 80);
    await _unmount(tester);
  });

  testWidgets('再生中のアプリが無いときと、読めないときの案内', (tester) async {
    final fake = _FakeDaemon()..listError = const IpcError(IpcError.unsupported, 'pactl が見つかりません');
    await _open(tester, fake);
    expect(find.text('音量を操作できません'), findsOneWidget);
    expect(find.text('pactl が見つかりません'), findsOneWidget);

    fake
      ..listError = null
      ..apps = [];
    await tester.tap(find.text('再試行'));
    await _settle(tester);
    expect(find.text('再生中のアプリはありません'), findsOneWidget);

    fake.emit(
      const AudioChangedEvent(AudioState(apps: [], error: IpcError(IpcError.executionFailed, '音声サーバーに繋がりません'))),
    );
    await _settle(tester);
    expect(find.text('音声サーバーに繋がりません'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });
}
