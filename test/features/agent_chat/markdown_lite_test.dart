import 'package:atelier_studio/features/agent/chat/markdown_lite.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

TableBlock _table(String source) => parseMarkdownLite(source).whereType<TableBlock>().single;

bool _hasTable(String source) => parseMarkdownLite(source).any((b) => b is TableBlock);

void main() {
  group('表のパース', () {
    test('ヘッダーと行に分ける', () {
      final table = _table('| キー | 動作 |\n|---|---|\n| A | 入力 |\n| B | 削除 |');
      expect(table.header, ['キー', '動作']);
      expect(table.rows, [
        ['A', '入力'],
        ['B', '削除'],
      ]);
    });

    test('列ごとの揃えを読む', () {
      final table = _table('|a|b|c|d|\n|---|:--|:-:|--:|');
      expect(table.aligns, [TextAlign.left, TextAlign.left, TextAlign.center, TextAlign.right]);
      expect(table.rows, isEmpty);
    });

    test('前後の | は省略できる', () {
      final table = _table('a | b\n--- | ---\n1 | 2');
      expect(table.header, ['a', 'b']);
      expect(table.rows, [
        ['1', '2'],
      ]);
    });

    test(r'\| は文字の | になる', () {
      final table = _table('| a \\| b | c |\n|---|---|\n| x | y\\|');
      expect(table.header, ['a | b', 'c']);
      expect(table.rows, [
        ['x', 'y|'],
      ]);
    });

    test('行のセルは足りなければ空、多ければ切り捨てる', () {
      final table = _table('|a|b|\n|-|-|\n|1|\n|1|2|3|');
      expect(table.rows, [
        ['1', ''],
        ['1', '2'],
      ]);
    });

    test('区切り行の列数がヘッダーと違えば表にしない', () {
      expect(_hasTable('|a|b|\n|---|\n|1|2|'), isFalse);
      expect(_hasTable('|a|\n|---|---|'), isFalse);
    });

    test('区切り行がなければ段落のまま', () {
      final blocks = parseMarkdownLite('| a | b |\n| 1 | 2 |');
      expect(blocks.single, isA<ParagraphBlock>());
      expect(_hasTable('a\n---'), isFalse);
    });

    test('段落の直後の行もヘッダーになる', () {
      final blocks = parseMarkdownLite('説明です\n|a|b|\n|-|-|\n|1|2|');
      expect(blocks, [isA<ParagraphBlock>(), isA<TableBlock>()]);
      expect(blocks.first.text, '説明です');
    });

    test('空行・見出し・箇条書き・コードで表が終わる', () {
      const table = '|a|\n|-|\n|1|\n';
      expect(parseMarkdownLite('$table\n後の段落'), [isA<TableBlock>(), isA<ParagraphBlock>()]);
      expect(parseMarkdownLite('$table## 見出し'), [isA<TableBlock>(), isA<HeadingBlock>()]);
      expect(parseMarkdownLite('$table- 項目'), [isA<TableBlock>(), isA<BulletBlock>()]);
      expect(parseMarkdownLite('$table```\nx\n```'), [isA<TableBlock>(), isA<CodeBlock>()]);
    });

    test('コードブロックの中は表にしない', () {
      final blocks = parseMarkdownLite('```\n|a|b|\n|-|-|\n```');
      expect(blocks.single, isA<CodeBlock>());
      expect(blocks.single.text, '|a|b|\n|-|-|');
    });

    test('受信の途中のどこで切れても例外を出さない', () {
      const source = '前置き\n| a \\| b | `c` |\n|:--|--:|\n| **1** | 2 |\n| 3 |\n\n後の段落';
      for (var end = 0; end <= source.length; end++) {
        expect(() => parseMarkdownLite(source.substring(0, end)), returnsNormally);
      }
    });
  });

  testWidgets('狭い列でも広い表を横スクロールで出す', (tester) async {
    final long = '長い説明の文章です。' * 8;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 340,
            child: MarkdownLite('| キー | 動作 | 説明 | 備考 |\n|---|:-:|---|--:|\n| `KC_A` | **入力** | $long | $long |'),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('キー', findRichText: true), findsOneWidget);
    expect(find.text('KC_A', findRichText: true), findsOneWidget);
    expect(find.text('入力', findRichText: true), findsOneWidget);
    expect(find.textContaining('|---', findRichText: true), findsNothing);
    expect(tester.getSize(find.byType(SingleChildScrollView)).width, lessThanOrEqualTo(340));
    expect(tester.getSize(find.byType(Table)).width, greaterThan(340));
    // 長いセルは最大幅で折り返す（220 + 左右の余白）
    expect(tester.getSize(find.text(long, findRichText: true).first).width, lessThanOrEqualTo(220));
  });
}
