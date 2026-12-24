import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/ipc/messages.dart';
import '../macros/approval_dialogs.dart';
import '../macros/macro_draft.dart';

/// 目に見えない文字（制御文字・書字方向の切り替え・ゼロ幅）を `⟨U+202E⟩` の形にして見えるようにする。
/// 画面の見た目と、実際に実行される文字列が食い違わないようにするため。改行とタブはそのまま。
String visibleText(String s) => s.replaceAllMapped(
  RegExp(r'[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u00AD\u061C\u200B-\u200F\u2028-\u202E\u2060-\u2069\uFEFF]'),
  (m) => '⟨U+${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase().padLeft(4, '0')}⟩',
);

/// CLI・エージェントのマクロの承認で見せる中身（ipc.md §4.35）。畳まずに全部出す。
class MacroReviewView extends StatelessWidget {
  const MacroReviewView({super.key, required this.review});
  final MacroReview review;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final r = review;
    final before = r.before, after = r.after;
    final shown = after ?? before;
    Widget heading(String s) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(s, style: text.titleSmall),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('マクロ: ${visibleText(r.name)}（ID: ${r.id}）', style: text.titleMedium),
        if (r.usedBy.isNotEmpty) Text('このマクロを呼んでいるマクロ: ${r.usedBy.join('、')}'),
        if (shown != null) ...[
          heading(switch (r.kind) {
            MacroReviewKind.delete => '削除するアクション',
            MacroReviewKind.test => '実行するアクション',
            _ => '保存するアクション',
          }),
          _Actions(file: shown),
        ],
        if (before != null && after != null) ...[
          heading('差分'),
          DiffView(lines: lineDiff(visibleText(before), visibleText(after))),
        ],
        if (shown != null) ...[heading('ファイルの全文'), CodeBlock(text: visibleText(shown))],
        for (final m in r.macros) ...[
          heading('呼び先のマクロ: ${visibleText(m.name)}（ID: ${m.id}）'),
          StatusChip(status: m.status),
          const SizedBox(height: 8),
          if (m.content case final content?) ...[
            _Actions(file: content),
            CodeBlock(text: visibleText(content)),
          ] else
            const Text('（中身がありません）'),
        ],
        for (final a in r.actions) ...[
          heading('呼び出すユーザー定義アクション: ${visibleText(a.name)}（ID: ${a.id}）'),
          StatusChip(status: a.status),
          const SizedBox(height: 8),
          ActionFiles(action: a),
        ],
      ],
    );
  }
}

/// `.atmacro` のアクションを1件ずつ、全部の項目をそのまま（`\n` などに書き換えず）見せる。
class _Actions extends StatelessWidget {
  const _Actions({required this.file});
  final String file;

  @override
  Widget build(BuildContext context) {
    final List<Object?> actions;
    try {
      actions = (jsonDecode(file) as Map)['actions'] as List;
    } catch (_) {
      return const Text('アクションとして読めません。下の全文を確かめてください');
    }
    final text = Theme.of(context).textTheme;
    String show(Object? v) => visibleText(v is String ? v : jsonEncode(v));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, action) in actions.indexed) ...[
          if (action case final Map<String, Object?> a) ...[
            Text('${i + 1}. ${a['type']}', style: text.labelLarge),
            for (final e in a.entries)
              if (e.key != 'type')
                if (e.value case final Map<String, Object?> params)
                  for (final p in params.entries) _field('${e.key}.${p.key}', show(p.value), text)
                else
                  _field(e.key, show(e.value), text),
          ] else
            CodeBlock(text: show(action)),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _field(String label, String value, TextTheme text) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(visibleText(label), style: text.labelSmall),
        CodeBlock(text: value),
      ],
    ),
  );
}
