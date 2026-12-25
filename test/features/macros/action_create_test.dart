// 偽のデーモンとプロセス起動の差し替えで、ユーザー定義アクションのひな形づくり（ipc.md §4.31）と
// ［フォルダを開く］を確かめる。ファイルを書く本体はデーモン（Rust）のテストで確かめている。
// ここは GUI の流れ: ［新規］→ ダイアログ → 作成 → 選択状態とトースト、ID の重複、フォルダを開く引数。
import 'dart:io' show ProcessException;

import 'package:atelier_studio/app/studio_app.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/data/daemon_connection.dart';
import 'package:atelier_studio/data/folder_opener.dart';
import 'package:atelier_studio/features/macros/action_create_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'macros_page_test.dart' show FakeMacroDaemon;

const _configDir = '/home/u/.config/atelier';

/// `action.create` を足した偽デーモン。デーモンと同じく、ID が既にあれば conflict・作ったものは未承認。
class FakeCreateDaemon extends FakeMacroDaemon {
  IpcError? createError;

  @override
  Future<Object> request(String method, [Map<String, Object?> params = const {}]) async {
    if (method == IpcMethods.actionCreate) {
      calls.add((method, params));
      if (createError != null) throw createError!;
      final p = ActionCreateParams.fromJson(params);
      if (actions.containsKey(p.id)) throw const IpcError(IpcError.conflict, 'アクションは既にあります。何も書いていません');
      final dir = '$_configDir/actions/${p.id}';
      actions[p.id] = ActionDetail(
        id: p.id,
        name: p.name,
        description: p.description,
        status: ApprovalStatus.unapproved,
        hash: 'abcdef0123456789',
        params: const [],
        runLinux: 'run.sh',
        files: const [FileEntry(path: 'run.sh', size: 10, content: '#!/bin/sh')],
        changedFiles: const [],
        dir: dir,
      );
      emit(ActionChangedEvent(ActionChanged(id: p.id, status: ApprovalStatus.unapproved)));
      return ActionCreateResult(id: p.id, status: ApprovalStatus.unapproved, dir: dir).toJson();
    }
    return super.request(method, params);
  }
}

/// 起動したコマンドを記録する偽の [ProcessRunner]。
class RunnerLog {
  final runs = <(String, List<String>)>[];
  int exitCode = 0;
  Object? throwError;

  Future<int> call(String exe, List<String> args) async {
    runs.add((exe, args));
    if (throwError != null) throw throwError!;
    return exitCode;
  }
}

ActionDetail _existing({String id = 'obs-scene', String? dir}) => ActionDetail(
  id: id,
  name: 'OBS のシーン切替',
  status: ApprovalStatus.approved,
  hash: '0123456789abcdef0123',
  params: const [],
  runLinux: 'run.sh',
  files: const [FileEntry(path: 'run.sh', size: 10, content: 'true')],
  changedFiles: const [],
  dir: dir ?? '$_configDir/actions/$id',
);

Future<void> _settle(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _open(
  WidgetTester tester,
  FakeCreateDaemon fake,
  RunnerLog runner, {
  Size? size,
  bool linux = true,
  bool windows = false,
}) async {
  tester.view.physicalSize = size ?? const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        daemonConnectorProvider.overrideWithValue(() async => fake),
        folderOpenerProvider.overrideWithValue(
          SystemFolderOpener(run: runner.call, isLinux: linux, isWindows: windows),
        ),
      ],
      child: const StudioApp(showTitleBar: false),
    ),
  );
  await _settle(tester);
  await tester.tap(find.text('マクロ').first);
  await _settle(tester);
  await tester.tap(find.text('アクション'));
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 6));
}

Finder get _nameField => find.byKey(const ValueKey('new-action-name'));
Finder get _idField => find.byKey(const ValueKey('new-action-id'));
Finder get _createButton => find.byKey(const ValueKey('new-action-create'));

void main() {
  test('名前から ID の候補を作る', () {
    expect(suggestActionId('Hello World'), 'hello-world');
    expect(suggestActionId('  OBS: scene_switch!! '), 'obs-scene_switch');
    expect(suggestActionId('あいさつ'), '');
    expect(suggestActionId('あいさつ hello'), 'hello');
    expect(suggestActionId('-_-x'), 'x');
    expect(suggestActionId('a' * 80).length, 64);
    for (final n in ['Hello World', 'x y z', '0 start']) {
      expect(actionIdPattern.hasMatch(suggestActionId(n)), isTrue, reason: n);
    }
  });

  testWidgets('［新規］→ 名前・ID・説明 → 作成: action.create を送り、そのアクションを選んで、編集と承認を促すトーストを出す', (tester) async {
    final fake = FakeCreateDaemon();
    final runner = RunnerLog();
    await _open(tester, fake, runner);
    expect(find.text('ユーザー定義アクションはありません'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('action-new')));
    await _settle(tester);
    expect(find.text('アクションを新規作成'), findsOneWidget);
    expect(tester.widget<FilledButton>(_createButton).onPressed, isNull, reason: '名前も ID も空の間は作れない');

    await tester.enterText(_nameField, 'Hello World');
    await _settle(tester);
    expect(tester.widget<TextField>(_idField).controller!.text, 'hello-world', reason: '名前から ID の候補が入る');
    await tester.enterText(find.byKey(const ValueKey('new-action-description')), '  通知を出す  ');
    await _settle(tester);
    // ID を自分で直したら、名前を変えても上書きされない
    await tester.enterText(_idField, 'hello');
    await tester.enterText(_nameField, 'Hello World 2');
    await _settle(tester);
    expect(tester.widget<TextField>(_idField).controller!.text, 'hello');

    await tester.tap(_createButton);
    await _settle(tester);

    expect(fake.calls.where((c) => c.$1 == IpcMethods.actionCreate).single.$2, {
      'id': 'hello',
      'name': 'Hello World 2',
      'description': '通知を出す',
    });
    // 作ったアクションが選ばれ、右に詳細（未承認）が出る
    expect(find.text('アクションを新規作成'), findsNothing);
    expect(find.text('未承認'), findsWidgets);
    expect(find.text('Hello World 2'), findsWidgets);
    expect(find.byKey(const ValueKey('action-open-folder')), findsOneWidget);
    // 編集と承認を促すトースト（［フォルダを開く］付き）
    expect(find.textContaining('フォルダを開いて編集し、承認してください'), findsOneWidget);
    expect(runner.runs, isEmpty, reason: '作っただけではフォルダを開かない');

    await tester.tap(find.widgetWithText(SnackBarAction, 'フォルダを開く'));
    await _settle(tester);
    expect(runner.runs, hasLength(1));
    expect(runner.runs.single.$1, 'xdg-open');
    expect(runner.runs.single.$2, ['$_configDir/actions/hello']);
    await _unmount(tester);
  });

  testWidgets('既存の ID と重なると作れず、理由が出る。別の ID にすれば作れる', (tester) async {
    final fake = FakeCreateDaemon()..actions['obs-scene'] = _existing();
    await _open(tester, fake, RunnerLog());

    await tester.tap(find.byKey(const ValueKey('action-new')));
    await _settle(tester);
    await tester.enterText(_nameField, 'x');
    await tester.enterText(_idField, 'obs-scene');
    await _settle(tester);
    expect(find.textContaining('この ID のアクションは既にあります'), findsOneWidget);
    expect(tester.widget<FilledButton>(_createButton).onPressed, isNull);

    await tester.enterText(_idField, 'Bad ID');
    await _settle(tester);
    expect(find.textContaining('英小文字・数字・_・- だけで'), findsOneWidget);
    expect(tester.widget<FilledButton>(_createButton).onPressed, isNull);

    await tester.enterText(_idField, 'obs-scene-2');
    await _settle(tester);
    expect(find.textContaining('既にあります'), findsNothing);
    expect(tester.widget<FilledButton>(_createButton).onPressed, isNotNull);

    // キャンセルでは何も送らない
    await tester.tap(find.text('キャンセル'));
    await _settle(tester);
    expect(fake.calls.where((c) => c.$1 == IpcMethods.actionCreate), isEmpty);
    await _unmount(tester);
  });

  testWidgets('デーモンが conflict（外で先に作られた）を返したら、理由をトーストに出して選択は変えない', (tester) async {
    final fake = FakeCreateDaemon()..createError = const IpcError(IpcError.conflict, 'アクション race は既にあります');
    await _open(tester, fake, RunnerLog());
    await tester.tap(find.byKey(const ValueKey('action-new')));
    await _settle(tester);
    await tester.enterText(_nameField, 'race');
    await _settle(tester);
    await tester.tap(_createButton);
    await _settle(tester);
    expect(find.textContaining('作成できません: アクション race は既にあります'), findsOneWidget);
    expect(find.byKey(const ValueKey('action-open-folder')), findsNothing);
    await _unmount(tester);
  });

  testWidgets('詳細の［フォルダを開く］: xdg-open にデーモンが返したパスを配列の引数で渡す（空白があってもシェルを通さない）', (tester) async {
    final fake = FakeCreateDaemon()..actions['obs-scene'] = _existing(dir: '$_configDir dir/actions/obs scene; rm -rf');
    final runner = RunnerLog();
    await _open(tester, fake, runner);
    await tester.tap(find.text('OBS のシーン切替'));
    await _settle(tester);

    await tester.tap(find.byKey(const ValueKey('action-open-folder')));
    await _settle(tester);
    expect(runner.runs, hasLength(1));
    expect(runner.runs.single.$1, 'xdg-open');
    expect(runner.runs.single.$2, ['$_configDir dir/actions/obs scene; rm -rf']);
    expect(find.textContaining('フォルダを開けませんでした'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('フォルダを開けないとき: xdg-open が無い・失敗・未対応の OS は、理由をトーストに出す', (tester) async {
    final fake = FakeCreateDaemon()..actions['obs-scene'] = _existing();
    final runner = RunnerLog()..throwError = const ProcessException('xdg-open', ['x'], 'not found', 2);
    await _open(tester, fake, runner);
    await tester.tap(find.text('OBS のシーン切替'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('action-open-folder')));
    await _settle(tester);
    expect(find.textContaining('xdg-open が見つかりません'), findsOneWidget);

    runner
      ..throwError = null
      ..exitCode = 3;
    await tester.pump(const Duration(seconds: 6));
    await tester.tap(find.byKey(const ValueKey('action-open-folder')));
    await _settle(tester);
    expect(find.textContaining('終了コード 3'), findsOneWidget);
    await _unmount(tester);

    final other = RunnerLog();
    await _open(tester, FakeCreateDaemon()..actions['obs-scene'] = _existing(), other, linux: false);
    await tester.tap(find.text('OBS のシーン切替'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('action-open-folder')));
    await _settle(tester);
    expect(find.textContaining('未対応'), findsOneWidget);
    expect(other.runs, isEmpty);
    await _unmount(tester);
  });

  testWidgets('Windows の［フォルダを開く］: explorer.exe に `\\` 区切りのパスを渡し、終了コード 1 でもエラーにしない', (tester) async {
    final fake = FakeCreateDaemon()..actions['obs-scene'] = _existing();
    final runner = RunnerLog()..exitCode = 1;
    await _open(tester, fake, runner, linux: false, windows: true);
    await tester.tap(find.text('OBS のシーン切替'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('action-open-folder')));
    await _settle(tester);
    expect(runner.runs.single.$1, 'explorer.exe');
    expect(runner.runs.single.$2, ['$_configDir/actions/obs-scene'.replaceAll('/', r'\')]);
    expect(find.textContaining('フォルダを開けませんでした'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('アクションのタブを開き直すと、選んでいるアクションを読み直す（フォルダで編集した内容が出る）', (tester) async {
    final fake = FakeCreateDaemon()..actions['obs-scene'] = _existing();
    await _open(tester, fake, RunnerLog());
    await tester.tap(find.text('OBS のシーン切替'));
    await _settle(tester);
    expect(find.text('true'), findsWidgets);

    // フォルダで run.sh を書き換えた
    fake.actions['obs-scene'] = ActionDetail(
      id: 'obs-scene',
      name: 'OBS のシーン切替',
      status: ApprovalStatus.modified,
      hash: 'ffffffffffffffff',
      params: const [],
      runLinux: 'run.sh',
      files: const [FileEntry(path: 'run.sh', size: 10, content: 'echo edited')],
      changedFiles: const [FileChange(path: 'run.sh', change: 'modified')],
      dir: '$_configDir/actions/obs-scene',
    );
    await tester.tap(find.text('マクロ').last);
    await _settle(tester);
    await tester.tap(find.text('アクション'));
    await _settle(tester);
    expect(find.text('echo edited'), findsWidgets);
    expect(find.text('承認後に変更'), findsWidgets);
    await _unmount(tester);
  });

  testWidgets('最小ウィンドウ 880x640 でも、ダイアログ・詳細・トーストが溢れない', (tester) async {
    final fake = FakeCreateDaemon();
    await _open(tester, fake, RunnerLog(), size: const Size(880, 640));
    await tester.tap(find.byKey(const ValueKey('action-new')));
    await _settle(tester);
    await tester.enterText(_nameField, 'とても長い名前のアクション' * 4);
    await tester.enterText(_idField, 'long-id');
    await tester.enterText(find.byKey(const ValueKey('new-action-description')), '説明です。' * 40);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(_createButton);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('action-open-folder')), findsOneWidget);
    expect(find.widgetWithText(SnackBarAction, 'フォルダを開く'), findsOneWidget);
    await _unmount(tester);
  });
}
