import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/ipc/messages.dart';
import '../approval_dialogs.dart';
import '../macro_draft.dart';

/// アクション1個のカード（種類ごとのフォーム）。並べ替えの取っ手と削除ボタン付き。
class ActionCard extends StatelessWidget {
  const ActionCard({
    super.key,
    required this.index,
    required this.action,
    required this.enabled,
    required this.onChanged,
    required this.onRemove,
    required this.customActions,
    required this.actionDetails,
    required this.onPickCustom,
  });

  final int index;
  final MacroAction action;
  final bool enabled;
  final ValueChanged<MacroAction> onChanged;
  final VoidCallback onRemove;

  /// 選べるユーザー定義アクション。
  final List<ActionSummary> customActions;

  /// 読み込んだアクションの詳細（引数定義からフォームを作る）。
  final Map<String, ActionDetail> actionDetails;

  /// custom で呼び先を選んだとき（詳細を読みに行く）。
  final ValueChanged<String> onPickCustom;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final problem = actionProblem(action);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReorderableDragStartListener(
              index: index,
              enabled: enabled,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(Icons.drag_indicator_rounded, color: scheme.onSurfaceVariant),
              ),
            ),
            Container(
              width: 36,
              height: 36,
              margin: const EdgeInsets.only(top: 2, right: 12),
              decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: AppShapes.medium),
              child: Icon(actionIcon(action.type), size: 20, color: scheme.onSecondaryContainer),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text('${index + 1}. ${actionLabel(action.type)}', style: text.titleSmall),
                      const SizedBox(width: 8),
                      Text(action.type, style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _form(context),
                  if (problem != null) ...[
                    const SizedBox(height: 6),
                    Text(problem, style: text.bodySmall?.copyWith(color: scheme.error)),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: 'このアクションを削除',
              onPressed: enabled ? onRemove : null,
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          ],
        ),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final a = action;
    SyncedTextField field(
      String key,
      String label, {
      String? hint,
      bool mono = false,
      int maxLines = 1,
      String? helper,
    }) => SyncedTextField(
      value: a.str(key) ?? '',
      label: label,
      hint: hint,
      helper: helper,
      monospace: mono,
      maxLines: maxLines,
      enabled: enabled,
      onChanged: (v) => onChanged(a.withField(key, v)),
    );

    SyncedTextField msField(String key, String label, {String? hint}) => SyncedTextField(
      value: a.integer(key)?.toString() ?? '',
      label: label,
      hint: hint,
      enabled: enabled,
      keyboardType: TextInputType.number,
      normalize: (s) => int.tryParse(s.trim())?.toString() ?? '',
      onChanged: (v) => onChanged(a.withField(key, int.tryParse(v.trim()))),
    );

    switch (a.type) {
      case MacroAction.sendKeys:
        return SyncedTextField(
          value: formatKeys((a['keys'] as List?) ?? const []),
          label: 'キー（同時押し）',
          hint: 'LCTL + C',
          helper: 'QMK 風の名前を + でつなぐ（LCTL / LSFT / LALT / LGUI / A〜Z / 0〜9 / ENT / ESC / TAB / F1 …）。左から押して逆順に離します',
          monospace: true,
          enabled: enabled,
          normalize: (s) => formatKeys(parseKeys(s)),
          onChanged: (v) => onChanged(a.withField('keys', parseKeys(v))),
        );
      case MacroAction.pasteText:
        return field('text', '貼り付けるテキスト', maxLines: 4, helper: 'クリップボード経由で貼り付け（Ctrl+V）、終わったら元のクリップボードの内容に戻します');
      case MacroAction.openApp:
        return field('app', 'アプリ', hint: 'firefox', helper: 'デスクトップエントリの名前（<名前>.desktop）か、PATH にある実行ファイルの名前');
      case MacroAction.runCommand:
        return Column(
          children: [
            field(
              'command',
              'コマンド',
              hint: 'notify-send hello',
              mono: true,
              helper: 'Linux は sh -c で実行。終わるまで次のアクションに進みません',
            ),
            const SizedBox(height: 8),
            msField('timeout_ms', 'タイムアウト（ms）', hint: '30000（空なら既定）'),
          ],
        );
      case MacroAction.transformPaste:
        return Column(
          children: [
            field(
              'command',
              '変換コマンド',
              hint: 'claude -p "敬語にして"',
              mono: true,
              helper: '選択中のテキストを Ctrl+C でコピー → このコマンドの標準入力 → 標準出力を貼り付け',
            ),
            const SizedBox(height: 8),
            msField('timeout_ms', 'タイムアウト（ms）', hint: '60000（空なら既定）'),
          ],
        );
      case MacroAction.delay:
        return msField('ms', '待ち時間（ms）', hint: '100');
      case MacroAction.notify:
        return Column(
          children: [
            field('title', 'タイトル（省略可）', hint: 'Atelier'),
            const SizedBox(height: 8),
            field('text', '本文'),
          ],
        );
      case MacroAction.custom:
        return _CustomForm(
          action: a,
          enabled: enabled,
          customActions: customActions,
          actionDetails: actionDetails,
          onChanged: onChanged,
          onPick: onPickCustom,
        );
      default:
        return CodeBlock(text: const JsonEncoder.withIndent('  ').convert(a.toJson()));
    }
  }
}

IconData actionIcon(String type) => switch (type) {
  MacroAction.sendKeys => Icons.keyboard_command_key_rounded,
  MacroAction.pasteText => Icons.content_paste_rounded,
  MacroAction.openApp => Icons.open_in_new_rounded,
  MacroAction.runCommand => Icons.terminal_rounded,
  MacroAction.transformPaste => Icons.auto_fix_high_rounded,
  MacroAction.delay => Icons.hourglass_bottom_rounded,
  MacroAction.notify => Icons.notifications_rounded,
  MacroAction.custom => Icons.extension_rounded,
  _ => Icons.help_outline_rounded,
};

/// custom: 呼び先の選択と、引数定義から作るフォーム。
class _CustomForm extends StatelessWidget {
  const _CustomForm({
    required this.action,
    required this.enabled,
    required this.customActions,
    required this.actionDetails,
    required this.onChanged,
    required this.onPick,
  });

  final MacroAction action;
  final bool enabled;
  final List<ActionSummary> customActions;
  final Map<String, ActionDetail> actionDetails;
  final ValueChanged<MacroAction> onChanged;
  final ValueChanged<String> onPick;

  Map<String, Object?> get _params => ((action['params'] as Map?) ?? const {}).cast<String, Object?>();

  void _setParam(String name, Object? value) {
    final next = Map<String, Object?>.of(_params);
    if (value == null) {
      next.remove(name);
    } else {
      next[name] = value;
    }
    onChanged(action.withField('params', next.isEmpty ? null : next));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final id = action.str('action') ?? '';
    final detail = actionDetails[id];
    final known = customActions.any((c) => c.id == id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownMenu<String>(
          key: ValueKey('custom-$id'),
          initialSelection: id.isEmpty ? null : id,
          enabled: enabled,
          label: const Text('ユーザー定義アクション'),
          width: 360,
          dropdownMenuEntries: [
            for (final c in customActions) DropdownMenuEntry(value: c.id, label: '${c.name}（${c.id}）'),
            if (!known && id.isNotEmpty) DropdownMenuEntry(value: id, label: '$id（見つかりません）'),
          ],
          onSelected: (v) {
            if (v == null || v == id) return;
            // 呼び先を変えたら引数は空から
            onChanged(MacroAction(MacroAction.custom, {'action': v}));
            onPick(v);
          },
        ),
        if (detail != null) ...[
          if (detail.status != ApprovalStatus.approved)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  StatusChip(status: detail.status),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '承認されていないアクションは実行されません（「ユーザー定義アクション」で承認）',
                      style: text.bodySmall?.copyWith(color: scheme.tertiary),
                    ),
                  ),
                ],
              ),
            ),
          if (detail.description != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(detail.description!, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ),
          for (final p in detail.params)
            Padding(padding: const EdgeInsets.only(top: 8), child: _paramField(context, p)),
        ],
      ],
    );
  }

  Widget _paramField(BuildContext context, ParamDef p) {
    final value = _params[p.name];
    final label = '${p.name}${p.required ? '（必須）' : ''}';
    final helper = [
      if (p.description != null) p.description!,
      if (p.defaultValue != null) '既定: ${p.defaultValue}',
    ].join('・');
    switch (p.type) {
      case ParamType.boolean:
        final current = value as bool? ?? p.defaultValue as bool? ?? false;
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          subtitle: helper.isEmpty ? null : Text(helper),
          value: current,
          onChanged: enabled ? (v) => _setParam(p.name, v) : null,
        );
      case ParamType.choice:
        return DropdownMenu<String>(
          key: ValueKey('choice-${p.name}-$value'),
          initialSelection: value as String?,
          enabled: enabled,
          label: Text(label),
          helperText: helper.isEmpty ? null : helper,
          width: 360,
          dropdownMenuEntries: [
            if (!p.required) const DropdownMenuEntry(value: '', label: '（指定しない）'),
            for (final c in p.choices ?? const <String>[]) DropdownMenuEntry(value: c, label: c),
          ],
          onSelected: (v) => _setParam(p.name, v == null || v.isEmpty ? null : v),
        );
      default:
        final isNumber = p.type == ParamType.number;
        return SyncedTextField(
          value: value?.toString() ?? '',
          label: label,
          helper: helper.isEmpty ? null : helper,
          enabled: enabled,
          keyboardType: isNumber ? TextInputType.number : null,
          normalize: isNumber ? (s) => paramValueFromText(p, s)?.toString() ?? '' : null,
          onChanged: (v) => _setParam(p.name, paramValueFromText(p, v)),
        );
    }
  }
}

/// 外から値が変わったときだけ中身を差し替える TextField（打っている最中にカーソルが飛ばないように）。
///
/// [normalize] を渡すと、「打っている文字列」と「外の値」を同じ形にそろえてから比べる
/// （`LCTL + ` を打っている途中で `LCTL` に戻されない、など）。
class SyncedTextField extends StatefulWidget {
  const SyncedTextField({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
    this.hint,
    this.helper,
    this.enabled = true,
    this.monospace = false,
    this.maxLines = 1,
    this.keyboardType,
    this.normalize,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String label;
  final String? hint;
  final String? helper;
  final bool enabled;
  final bool monospace;
  final int maxLines;
  final TextInputType? keyboardType;
  final String Function(String)? normalize;

  @override
  State<SyncedTextField> createState() => _SyncedTextFieldState();
}

class _SyncedTextFieldState extends State<SyncedTextField> {
  late final _controller = TextEditingController(text: widget.value);

  @override
  void didUpdateWidget(SyncedTextField old) {
    super.didUpdateWidget(old);
    final norm = widget.normalize ?? (s) => s;
    if (norm(_controller.text) != norm(widget.value)) _controller.text = widget.value;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _controller,
    enabled: widget.enabled,
    maxLines: widget.maxLines,
    minLines: 1,
    keyboardType: widget.keyboardType,
    style: widget.monospace ? const TextStyle(fontFamily: 'monospace') : null,
    decoration: InputDecoration(
      labelText: widget.label,
      hintText: widget.hint,
      helperText: widget.helper,
      helperMaxLines: 3,
      border: const OutlineInputBorder(),
      isDense: true,
    ),
    onChanged: widget.onChanged,
  );
}
