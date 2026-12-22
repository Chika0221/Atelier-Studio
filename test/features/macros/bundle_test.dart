// 偽のデーモンとファイル選択で、マクロ画面のインポート・エクスポート（.atpack。ipc.md §4.28〜§4.30）を確かめる。
// 検証・書き込みの本体はデーモン（Rust）のテストで確かめている。ここは GUI の流れ: メニュー → ファイル → 確認画面 → 結果のトースト。
import 'dart:convert';

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/bundle_files.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'macros_page_test.dart' show FakeMacroDaemon, Stored;

/// ファイル選択ダイアログの代わり。選ぶファイルと、保存された内容を持つ。
class FakeBundleFiles implements BundleFiles {
  PickedPack? next;
  BundleFileException? pickError;
  bool cancelSave = false;
  int picks = 0;
  final saved = <(String, String)>[];

  @override
  Future<PickedPack?> pickPack() async {
    picks++;
    if (pickError != null) throw pickError!;
    return next;
  }

  @override
  Future<String?> savePack({required String suggestedName, required String text}) async {
    if (cancelSave) return null;
    saved.add((suggestedName, text));
    return suggestedName;
  }
}

/// マクロ・アクションの偽デーモンに、`bundle.*` を足したもの。
class FakeBundleDaemon extends FakeMacroDaemon {
  /// `bundle.inspect` を失敗させる。
  IpcError? inspectError;

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    switch (method) {
      case IpcMethods.bundleExport:
        calls.add((method, params));
        final p = BundleExportParams.fromJson(params);
        if (p.kind == BundleKind.macro) {
          final m = macros[p.id];
          if (m == null) throw const IpcError(IpcError.notFound, 'not found');
          return BundleExportResult(
            pack: {
              'format': 1,
              'macros': [m.def.toJson()],
              'actions': <Object?>[],
            },
          ).toJson();
        }
        final a = actions[p.id];
        if (a == null) throw const IpcError(IpcError.notFound, 'not found');
        return BundleExportResult(
          pack: {
            'format': 1,
            'macros': <Object?>[],
            'actions': [
              {
                'id': a.id,
                'files': [
                  for (final f in a.files)
                    {'path': f.path, 'content_base64': base64Encode(utf8.encode(f.content ?? ''))},
                ],
              },
            ],
          },
        ).toJson();
      case IpcMethods.bundleInspect:
        calls.add((method, params));
        if (inspectError != null) throw inspectError!;
        final pack = BundleInspectParams.fromJson(params).pack;
        return BundleInspectResult(
          macros: [
            for (final m in (pack['macros'] as List).cast<Map<String, Object?>>())
              PackMacroInfo(
                id: m['id'] as String,
                name: m['name'] as String,
                actionCount: (m['actions'] as List).length,
                uses: [
                  for (final a in (m['actions'] as List).cast<Map<String, Object?>>())
                    if (a['type'] == 'custom') a['action'] as String,
                ],
                exists: macros.containsKey(m['id']),
              ),
          ],
          actions: [
            for (final a in (pack['actions'] as List).cast<Map<String, Object?>>())
              PackActionInfo(
                id: a['id'] as String,
                name: 'アクション ${a['id']}',
                files: [
                  for (final f in (a['files'] as List).cast<Map<String, Object?>>())
                    PackFileInfo(path: f['path'] as String, size: 12),
                ],
                exists: actions.containsKey(a['id']),
              ),
          ],
        ).toJson();
      case IpcMethods.bundleImport:
        calls.add((method, params));
        final p = BundleImportParams.fromJson(params);
        ImportedItem item(String kind, String id, bool exists) {
          final res = p.resolutions.where((r) => r.kind == kind && r.id == id).firstOrNull?.resolution;
          if (!exists) return ImportedItem(id: id, outcome: ImportOutcome.added);
          return switch (res) {
            ConflictResolution.rename => ImportedItem(id: id, outcome: ImportOutcome.renamed, newId: '$id-2'),
            ConflictResolution.overwrite => ImportedItem(id: id, outcome: ImportOutcome.overwritten),
            _ => ImportedItem(id: id, outcome: ImportOutcome.skipped),
          };
        }

        final ms = <ImportedItem>[], as_ = <ImportedItem>[];
        for (final m in (p.pack['macros'] as List).cast<Map<String, Object?>>()) {
          final it = item(BundleKind.macro, m['id'] as String, macros.containsKey(m['id']));
          ms.add(it);
          if (it.outcome != ImportOutcome.skipped) {
            final id = it.newId ?? it.id;
            macros[id] = Stored(MacroDef.fromJson({...m, 'id': id}), 'rev-$id')..status = ApprovalStatus.unapproved;
          }
        }
        for (final a in (p.pack['actions'] as List).cast<Map<String, Object?>>()) {
          as_.add(item(BundleKind.action, a['id'] as String, actions.containsKey(a['id'])));
        }
        return BundleImportResult(macros: ms, actions: as_).toJson();
    }
    return super.request(method, params);
  }
}

Future<void> _settle(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _open(WidgetTester tester, FakeBundleDaemon fake, FakeBundleFiles files, {Size? size}) async {
  tester.view.physicalSize = size ?? const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        daemonConnectorProvider.overrideWithValue(() async => fake),
        bundleFilesProvider.overrideWithValue(files),
      ],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
  await tester.tap(find.text('マクロ').first);
  await _settle(tester);
}

Future<void> _menu(WidgetTester tester, String itemKey) async {
  await tester.tap(find.byKey(const ValueKey('bundle-menu')));
  await _settle(tester);
  await tester.tap(find.byKey(ValueKey(itemKey)));
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 4));
}

List<String> _methods(FakeMacroDaemon f) => [for (final c in f.calls) c.$1];

const _copy = MacroDef(
  id: 'copy',
  name: 'コピー',
  actions: [
    MacroAction(MacroAction.sendKeys, {
      'keys': ['LCTL', 'C'],
    }),
  ],
);

const _obs = ActionDetail(
  id: 'obs-scene',
  name: 'OBS のシーン切替',
  status: ApprovalStatus.approved,
  hash: '0123456789abcdef0123',
  params: [],
  runLinux: 'run.sh',
  files: [
    FileEntry(path: 'action.atact', size: 10, content: '{"format":1}'),
    FileEntry(path: 'run.sh', size: 20, content: 'true'),
  ],
  changedFiles: [],
);

PickedPack _packFile({bool conflicts = false}) => PickedPack(
  name: 'share.atpack',
  text: jsonEncode({
    'format': 1,
    'macros': [
      {
        'id': conflicts ? 'copy' : 'live',
        'name': conflicts ? 'コピー（共有版）' : '配信を始める',
        'actions': [
          {'type': 'custom', 'action': 'obs-scene', 'params': {}},
        ],
      },
    ],
    'actions': [
      {
        'id': 'obs-scene',
        'files': [
          {'path': 'action.atact', 'content_base64': 'e30='},
          {'path': 'run.sh', 'content_base64': 'dHJ1ZQ=='},
        ],
      },
    ],
  }),
);

void main() {
  testWidgets('保存済みのマクロを書き出す: 1 つだけ・<id>.atpack・注意書き入りのトースト', (tester) async {
    final fake = FakeBundleDaemon()..macros['copy'] = Stored(_copy, 'rev-a');
    final files = FakeBundleFiles();
    await _open(tester, fake, files);
    await tester.tap(find.text('コピー'));
    await _settle(tester);

    await _menu(tester, 'bundle-export-macro');
    expect(fake.calls.where((c) => c.$1 == IpcMethods.bundleExport).single.$2, {'kind': 'macro', 'id': 'copy'});
    expect(files.saved.single.$1, 'copy.atpack');
    final pack = jsonDecode(files.saved.single.$2) as Map;
    expect(pack['format'], 1);
    expect((pack['macros'] as List).single['id'], 'copy');
    expect(find.textContaining('copy.atpack に書き出しました'), findsOneWidget);
    expect(find.textContaining('そのまま入ります'), findsOneWidget);
    expect(find.textContaining('編集中の変更は含まれません'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('編集中（未保存）のマクロを書き出すと、保存済みの内容であることを伝える。保存先を選ばなければ何も出ない', (tester) async {
    final fake = FakeBundleDaemon()..macros['copy'] = Stored(_copy, 'rev-a');
    final files = FakeBundleFiles();
    await _open(tester, fake, files);
    await tester.tap(find.text('コピー'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'コピー'), '変えた名前');
    await _settle(tester);

    await _menu(tester, 'bundle-export-macro');
    expect(find.textContaining('編集中の変更は含まれません'), findsOneWidget);

    files.saved.clear();
    files.cancelSave = true;
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
    await _menu(tester, 'bundle-export-macro');
    expect(files.saved, isEmpty);
    expect(find.textContaining('書き出しました'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('マクロを開いていない・新規のときは、マクロの書き出しは選べない', (tester) async {
    final fake = FakeBundleDaemon()..macros['copy'] = Stored(_copy, 'rev-a');
    final files = FakeBundleFiles();
    await _open(tester, fake, files);
    await tester.tap(find.byKey(const ValueKey('bundle-menu')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('bundle-export-macro')));
    await _settle(tester);
    expect(_methods(fake), isNot(contains(IpcMethods.bundleExport)));
    expect(files.saved, isEmpty);
    await _unmount(tester);
  });

  testWidgets('アクションを書き出す: 選んでいるアクションだけ', (tester) async {
    final fake = FakeBundleDaemon()..actions['obs-scene'] = _obs;
    final files = FakeBundleFiles();
    await _open(tester, fake, files);
    await tester.tap(find.text('アクション'));
    await _settle(tester);
    await tester.tap(find.text('OBS のシーン切替'));
    await _settle(tester);

    await _menu(tester, 'bundle-export-action');
    expect(fake.calls.where((c) => c.$1 == IpcMethods.bundleExport).single.$2, {'kind': 'action', 'id': 'obs-scene'});
    expect(files.saved.single.$1, 'obs-scene.atpack');
    expect(find.textContaining('アクション obs-scene を obs-scene.atpack に書き出しました'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('取り込み: 確認画面に名前・ID・ファイル一覧が出て、重ならなければそのまま追加。すべて未承認と伝える', (tester) async {
    final fake = FakeBundleDaemon();
    final files = FakeBundleFiles()..next = _packFile();
    await _open(tester, fake, files);

    await _menu(tester, 'bundle-import');
    expect(find.text('インポートの確認'), findsOneWidget);
    expect(find.text('share.atpack'), findsOneWidget);
    expect(find.text('配信を始める'), findsOneWidget);
    expect(find.textContaining('live・1 個のアクション・呼び出すアクション: obs-scene'), findsOneWidget);
    expect(find.text('アクション obs-scene'), findsOneWidget);
    expect(find.textContaining('run.sh（12 バイト）'), findsOneWidget);
    expect(find.textContaining('すべて未承認です'), findsOneWidget);
    expect(find.byType(SegmentedButton<String>), findsNothing, reason: '重ならないので選択肢は出ない');
    // 確認前はまだ書かない
    expect(_methods(fake), contains(IpcMethods.bundleInspect));
    expect(_methods(fake), isNot(contains(IpcMethods.bundleImport)));

    await tester.tap(find.text('インポート'));
    await _settle(tester);
    final call = fake.calls.where((c) => c.$1 == IpcMethods.bundleImport).single.$2;
    expect(call['resolutions'], isEmpty);
    expect((call['pack'] as Map)['format'], 1);
    expect(find.textContaining('マクロ 1 件・アクション 1 件を取り込みました'), findsOneWidget);
    expect(find.textContaining('すべて未承認です。承認するまで実行されません'), findsOneWidget);
    // 一覧に未承認で出る
    expect(find.text('配信を始める'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('ID が重なる項目: 既定はスキップ。項目ごとに別の ID・上書きを選べて、その選択が送られる', (tester) async {
    final fake = FakeBundleDaemon()
      ..macros['copy'] = Stored(_copy, 'rev-a')
      ..actions['obs-scene'] = _obs;
    final files = FakeBundleFiles()..next = _packFile(conflicts: true);
    await _open(tester, fake, files);

    await _menu(tester, 'bundle-import');
    expect(find.textContaining('同じ ID のマクロがあります'), findsOneWidget);
    expect(find.textContaining('同じ ID のアクションがあります'), findsOneWidget);
    // 全部スキップのままでは取り込めない
    expect(find.textContaining('取り込むものがありません'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'インポート')).onPressed, isNull);

    // マクロは別の ID で追加、アクションは上書き
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('resolution-macro-copy')), matching: find.text('別の ID で追加')),
    );
    await _settle(tester);
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('resolution-action-obs-scene')), matching: find.text('上書き')),
    );
    await _settle(tester);
    expect(find.textContaining('新しい ID は自動で付けます'), findsOneWidget);
    expect(find.textContaining('承認も取り消されます'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'インポート'));
    await _settle(tester);
    final call = fake.calls.where((c) => c.$1 == IpcMethods.bundleImport).single.$2;
    expect(call['resolutions'], [
      {'kind': 'macro', 'id': 'copy', 'resolution': 'rename'},
      {'kind': 'action', 'id': 'obs-scene', 'resolution': 'overwrite'},
    ]);
    expect(find.textContaining('別の ID で追加: copy → copy-2'), findsOneWidget);
    expect(fake.macros.keys, containsAll(['copy', 'copy-2']));
    await _unmount(tester);
  });

  testWidgets('取り込みをキャンセルしたら何も書かない。ファイルを選ばなかったときも何も起きない', (tester) async {
    final fake = FakeBundleDaemon();
    final files = FakeBundleFiles()..next = _packFile();
    await _open(tester, fake, files);

    await _menu(tester, 'bundle-import');
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    expect(_methods(fake), isNot(contains(IpcMethods.bundleImport)));

    files.next = null;
    fake.calls.clear();
    await _menu(tester, 'bundle-import');
    expect(files.picks, 2);
    expect(find.text('インポートの確認'), findsNothing);
    expect(fake.calls.where((c) => c.$1.startsWith('bundle.')), isEmpty);
    await _unmount(tester);
  });

  testWidgets('取り込めないファイル: デーモンの検証エラーと、JSON でないファイルは理由をトーストに出して確認画面を出さない', (tester) async {
    final fake = FakeBundleDaemon()
      ..inspectError = const IpcError(IpcError.invalidParams, 'actions[0].files[1].path: ディレクトリ内の相対パスにしてください: ../x');
    final files = FakeBundleFiles()..next = _packFile();
    await _open(tester, fake, files);

    await _menu(tester, 'bundle-import');
    expect(find.textContaining('このファイルは取り込めません: actions[0].files[1].path'), findsOneWidget);
    expect(find.text('インポートの確認'), findsNothing);
    expect(_methods(fake), isNot(contains(IpcMethods.bundleImport)));

    await tester.pump(const Duration(seconds: 6));
    await _settle(tester);
    files.next = const PickedPack(name: 'x.atpack', text: 'これは JSON ではない');
    await _menu(tester, 'bundle-import');
    expect(find.textContaining('JSON として読めません'), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    await _settle(tester);
    files.pickError = const BundleFileException('ファイルが大きすぎます（40 MiB まで）');
    await _menu(tester, 'bundle-import');
    expect(find.textContaining('ファイルが大きすぎます'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('最小ウィンドウ（880x640）でもヘッダーのメニューは溢れず、確認画面も収まる', (tester) async {
    final fake = FakeBundleDaemon()
      ..macros['copy'] = Stored(_copy, 'rev-a')
      ..actions['obs-scene'] = _obs;
    final files = FakeBundleFiles()..next = _packFile(conflicts: true);
    await _open(tester, fake, files, size: const Size(880, 640));
    await tester.tap(find.text('コピー'));
    await _settle(tester);

    await tester.tap(find.byKey(const ValueKey('bundle-menu')));
    await _settle(tester);
    expect(find.text('インポート…'), findsOneWidget);
    expect(find.text('開いているマクロを書き出す…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bundle-import')));
    await _settle(tester);
    expect(find.text('インポートの確認'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });
}
