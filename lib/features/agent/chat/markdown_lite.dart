// AI の返事を、段落・見出し・箇条書き・コードの行ぐらいで読みやすく出す（本格的な Markdown は描かない）。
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

final _bullet = RegExp(r'^\s*([-*]|\d+[.)])\s+(.*)$');
final _heading = RegExp(r'^#{1,6}\s+(.*)$');

List<MarkdownBlock> parseMarkdownLite(String source) {
  final blocks = <MarkdownBlock>[];
  final paragraph = <String>[];
  List<String>? code;

  void flush() {
    if (paragraph.isNotEmpty) blocks.add(ParagraphBlock(paragraph.join('\n')));
    paragraph.clear();
  }

  for (final line in source.split('\n')) {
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
          },
      ],
    );
  }
}
