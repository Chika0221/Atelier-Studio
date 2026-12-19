import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:atelier_studio/features/macros/macro_draft.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const def = MacroDef(
    id: 'copy',
    name: 'コピー',
    actions: [
      MacroAction(MacroAction.sendKeys, {
        'keys': ['LCTL', 'C'],
      }),
      MacroAction(MacroAction.delay, {'ms': 50}),
    ],
  );

  test('保存済みを開いて変えると differsFrom が true、戻すと false', () {
    final d = MacroDraft.fromDef(def, 'rev1');
    expect(d.isNew, isFalse);
    expect(d.baseRevision, 'rev1');
    expect(d.differsFrom(def), isFalse);
    final changed = d.withName('別名');
    expect(changed.differsFrom(def), isTrue);
    expect(changed.withName('コピー').differsFrom(def), isFalse);
  });

  test('ID を変えられるのは新規だけ', () {
    expect(MacroDraft.fromDef(def, 'r').withId('x').id, 'copy');
    expect(MacroDraft.blank(const []).withId('x').id, 'x');
  });

  test('新規・複製の ID は既存とぶつからない', () {
    expect(MacroDraft.blank(const ['macro']).id, 'macro-2');
    expect(MacroDraft.duplicate(def, const ['copy', 'copy-copy']).id, 'copy-copy-2');
    expect(MacroDraft.duplicate(def, const ['copy']).name, 'コピー のコピー');
  });

  test('アクションの追加・差し替え・削除・並べ替え', () {
    var d = MacroDraft.fromDef(def, 'r');
    d = d.addAction(MacroAction.notify);
    expect(d.actions.map((a) => a.type), [MacroAction.sendKeys, MacroAction.delay, MacroAction.notify]);
    d = d.moveAction(2, 0);
    expect(d.actions.map((a) => a.type), [MacroAction.notify, MacroAction.sendKeys, MacroAction.delay]);
    d = d.moveAction(0, 2);
    expect(d.actions.map((a) => a.type), [MacroAction.sendKeys, MacroAction.delay, MacroAction.notify]);
    d = d.replaceAction(2, const MacroAction(MacroAction.notify, {'text': 'やあ'}));
    expect(d.actions[2].str('text'), 'やあ');
    d = d.removeAction(1);
    expect(d.actions.map((a) => a.type), [MacroAction.sendKeys, MacroAction.notify]);
    // 範囲外は何もしない
    expect(identical(d.removeAction(9), d), isTrue);
    expect(identical(d.moveAction(5, 0), d), isTrue);
  });

  test('problems は ID・名前・空のアクション列・各アクションの不備を挙げる', () {
    expect(MacroDraft.fromDef(def, 'r').problems(), isEmpty);
    final bad = MacroDraft(id: 'Bad ID', name: ' ', actions: const [], isNew: true);
    expect(bad.problems().length, 3);
    final d = MacroDraft.fromDef(def, 'r').addAction(MacroAction.runCommand);
    expect(d.problems().single, contains('3 番目（コマンド実行）'));
    expect(actionProblem(const MacroAction(MacroAction.delay, {'ms': 700000})), isNotNull);
    expect(actionProblem(const MacroAction(MacroAction.custom, {'action': 'x'})), isNull);
  });

  test('キー名の入力を読む', () {
    expect(parseKeys('lctl + c'), ['LCTL', 'C']);
    expect(parseKeys(' LSFT,LALT  F4 '), ['LSFT', 'LALT', 'F4']);
    expect(parseKeys(''), isEmpty);
    expect(formatKeys(['LCTL', 'C']), 'LCTL + C');
  });

  test('引数の文字列を型に合わせる', () {
    const n = ParamDef(name: 'n', type: ParamType.number);
    const b = ParamDef(name: 'b', type: ParamType.boolean);
    const s = ParamDef(name: 's', type: ParamType.string);
    expect(paramValueFromText(n, '12'), 12);
    expect(paramValueFromText(n, '1.5'), 1.5);
    expect(paramValueFromText(n, 'x'), isNull);
    expect(paramValueFromText(b, 'true'), true);
    expect(paramValueFromText(s, ' a '), ' a ');
    expect(paramValueFromText(s, '  '), isNull);
  });

  test('lineDiff は行の追加・削除を出す', () {
    expect(lineDiff('a\nb\nc\n', 'a\nx\nc\n'), const [
      DiffLine(DiffKind.same, 'a'),
      DiffLine(DiffKind.removed, 'b'),
      DiffLine(DiffKind.added, 'x'),
      DiffLine(DiffKind.same, 'c'),
    ]);
    expect(lineDiff('', 'a\n'), const [DiffLine(DiffKind.added, 'a')]);
    expect(lineDiff('a\n', 'a\n'), const [DiffLine(DiffKind.same, 'a')]);
  });
}
