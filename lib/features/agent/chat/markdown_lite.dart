// AI の返事を、段落・見出し・箇条書き・コード・表の行ぐらいで読みやすく出す（本格的な Markdown は描かない）。
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';

sealed class MarkdownBlock {
  const MarkdownBlock(this.text);
  final String text;
}

class ParagraphBlock extends MarkdownBlock {
  const ParagraphBlock(super.text);
}

class HeadingBlock extends MarkdownBlock {
  const HeadingBlock(super.text);
}

class BulletBlock extends MarkdownBlock {
  const BulletBlock(this.marker, super.text);
  final String marker;
}

class CodeBlock extends MarkdownBlock {
  const CodeBlock(super.text);
}

class TableBlock extends MarkdownBlock {
  const TableBlock(this.header, this.rows, this.aligns) : super('');

  /// [rows] の各行と [aligns] の長さは [header] と同じ。
  final List<String> header;
  final List<List<String>> rows;
  final List<TextAlign> aligns;
}

final _bullet = RegExp(r'^\s*([-*]|\d+[.)])\s+(.*)$');
final _heading = RegExp(r'^#{1,6}\s+(.*)$');
final _pipe = RegExp(r'(?<!\\)\|');
final _delimiter = RegExp(r'^:?-+:?$');

/// 表の 1 行をセルに分ける。前後の `|` は省略でき、`\|` は文字の `|`。
List<String> _cells(String line) {
  var row = line.trim();
  if (row.startsWith('|')) row = row.substring(1);
  if (row.endsWith('|') && !row.endsWith(r'\|')) row = row.substring(0, row.length - 1);
  return [for (final cell in row.split(_pipe)) cell.trim().replaceAll(r'\|', '|')];
}

/// 表の区切り行なら列ごとの揃えを、違えば null を返す。
List<TextAlign>? _aligns(String line) {
  if (!line.contains('|')) return null;
  final cells = _cells(line);
  if (!cells.every(_delimiter.hasMatch)) return null;
  return [
    for (final cell in cells)
      !cell.endsWith(':')
          ? TextAlign.left
          : cell.startsWith(':')
          ? TextAlign.center
          : TextAlign.right,
  ];
}

/// 空行・見出し・箇条書き・コードの区切りで表は終わる。
bool _endsTable(String line) =>
    line.trim().isEmpty || line.trimLeft().startsWith('```') || _heading.hasMatch(line) || _bullet.hasMatch(line);

List<MarkdownBlock> parseMarkdownLite(String source) {
  final blocks = <MarkdownBlock>[];
  final paragraph = <String>[];
  List<String>? code;

  void flush() {
    if (paragraph.isNotEmpty) blocks.add(ParagraphBlock(paragraph.join('\n')));
    paragraph.clear();
  }

  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trimLeft().startsWith('```')) {
      if (code == null) {
        flush();
        code = [];
      } else {
        blocks.add(CodeBlock(code.join('\n')));
        code = null;
      }
    } else if (code != null) {
      code.add(line);
    } else if (line.trim().isEmpty) {
      flush();
    } else if (_heading.firstMatch(line) case final m?) {
      flush();
      blocks.add(HeadingBlock(m[1]!));
    } else if (_bullet.firstMatch(line) case final m?) {
      flush();
      blocks.add(BulletBlock(m[1] == '-' || m[1] == '*' ? '•' : m[1]!, m[2]!));
    } else if (i + 1 < lines.length ? _aligns(lines[i + 1]) : null case final aligns?
        when aligns.length == _cells(line).length) {
      // 次が区切り行なら、この行は表のヘッダー
      flush();
      final header = _cells(line);
      final rows = <List<String>>[];
      for (i += 2; i < lines.length && !_endsTable(lines[i]); i++) {
        final cells = _cells(lines[i]);
        rows.add([for (var c = 0; c < header.length; c++) c < cells.length ? cells[c] : '']);
      }
      i--; // 表を終わらせた行は、次の周で読み直す
      blocks.add(TableBlock(header, rows, aligns));
    } else {
      paragraph.add(line);
    }
  }
  flush();
  // 閉じていないコード（受信の途中）もコードとして出す
  if (code != null) blocks.add(CodeBlock(code.join('\n')));
  return blocks;
}

final _inline = RegExp(r'`([^`]+)`|\*\*([^*]+)\*\*');

/// 行の中の `コード` と **太字** を反映する。
TextSpan inlineSpan(String text, TextStyle? codeStyle) {
  final spans = <TextSpan>[];
  var end = 0;
  for (final m in _inline.allMatches(text)) {
    spans.add(TextSpan(text: text.substring(end, m.start)));
    spans.add(
      m[1] != null
          ? TextSpan(text: m[1], style: codeStyle)
          : TextSpan(
              text: m[2],
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
    );
    end = m.end;
  }
  spans.add(TextSpan(text: text.substring(end)));
  return TextSpan(children: spans);
}

class MarkdownLite extends StatelessWidget {
  const MarkdownLite(this.source, {super.key});
  final String source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(fontSize: 15, height: 1.75);
    final code = TextStyle(fontFamily: 'monospace', backgroundColor: theme.colorScheme.surfaceContainerHigh);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        for (final block in parseMarkdownLite(source))
          switch (block) {
            ParagraphBlock() => Text.rich(inlineSpan(block.text, code), style: style),
            HeadingBlock() => Text.rich(inlineSpan(block.text, code), style: theme.textTheme.titleSmall),
            BulletBlock(:final marker) => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 20, child: Text(marker, style: style)),
                Expanded(child: Text.rich(inlineSpan(block.text, code), style: style)),
              ],
            ),
            CodeBlock() => Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: theme.colorScheme.surfaceContainerHigh, borderRadius: AppShapes.medium),
              child: Text(block.text, style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
            ),
            TableBlock() => _MarkdownTable(block, style: style, codeStyle: code),
          },
      ],
    );
  }
}

/// 表。チャットの列は狭いので、幅を超えたら横にスクロールする。
class _MarkdownTable extends StatelessWidget {
  const _MarkdownTable(this.table, {required this.style, required this.codeStyle});
  final TableBlock table;
  final TextStyle? style;
  final TextStyle codeStyle;

  /// これより長いセルは折り返す。
  static const _maxCellWidth = 220.0;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    TableRow row(List<String> cells, {TextStyle? style, Decoration? decoration}) => TableRow(
      decoration: decoration,
      children: [
        for (final (i, cell) in cells.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxCellWidth),
              child: Text.rich(inlineSpan(cell, codeStyle), style: style, textAlign: table.aligns[i]),
            ),
          ),
      ],
    );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ClipRRect(
        borderRadius: AppShapes.medium,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: colors.outlineVariant, borderRadius: AppShapes.medium),
          children: [
            row(
              table.header,
              style: style?.copyWith(fontWeight: FontWeight.w700),
              decoration: BoxDecoration(color: colors.surfaceContainerHigh),
            ),
            for (final cells in table.rows) row(cells, style: style),
          ],
        ),
      ),
    );
  }
}
