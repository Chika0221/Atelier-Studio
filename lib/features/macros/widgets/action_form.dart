import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_icons.dart';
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
    required this.macros,
    required this.selfId,
  });

  final int index;
  final MacroAction action;
  final bool enabled;
  final ValueChanged<MacroAction> onChanged;
  final VoidCallback onRemove;

  /// `call_macro` で選べるマクロ（[selfId] は除いて出す）。
  final List<MacroSummary> macros;

  /// 編集中のマクロの ID。
  final String selfId;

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
                child: Icon(AppIcons.grip, color: scheme.onSurfaceVariant),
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
                      Flexible(
                        child: Text(
                          action.type,
                          style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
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
            IconButton(tooltip: 'このアクションを削除', onPressed: enabled ? onRemove : null, icon: const Icon(AppIcons.trash)),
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
        return _PasteTextForm(action: a, enabled: enabled, onChanged: onChanged);
      case MacroAction.openUrl:
        return field(
          'url',
          'URL',
          hint: 'https://example.com/',
          mono: true,
          helper: '既定のブラウザやメーラーで開きます（http / https / mailto）',
        );
      case MacroAction.media:
        final command = a.str('command');
        return DropdownMenu<String>(
          key: ValueKey('media-$command'),
          trailingIcon: const Icon(AppIcons.chevronDown),
          selectedTrailingIcon: const Icon(AppIcons.chevronUp),
          initialSelection: command,
          enabled: enabled,
          label: const Text('操作'),
          helperText: 'キーボードのメディアキーと同じキーを送ります',
          expandedInsets: EdgeInsets.zero,
          dropdownMenuEntries: [for (final c in MediaCommand.all) DropdownMenuEntry(value: c, label: mediaLabel(c))],
          onSelected: (v) {
            if (v != null) onChanged(a.withField('command', v));
          },
        );
      case MacroAction.callMacro:
        return _CallMacroForm(action: a, enabled: enabled, macros: macros, selfId: selfId, onChanged: onChanged);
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
  MacroAction.sendKeys => AppIcons.command,
  MacroAction.pasteText => AppIcons.clipboard,
  MacroAction.openApp => AppIcons.externalLink,
  MacroAction.runCommand => AppIcons.terminal,
  MacroAction.transformPaste => AppIcons.wand,
  MacroAction.delay => AppIcons.hourglass,
  MacroAction.notify => AppIcons.bell,
  MacroAction.custom => AppIcons.puzzle,
  MacroAction.openUrl => AppIcons.link,
  MacroAction.media => AppIcons.playCircle,
  MacroAction.callMacro => AppIcons.tree,
  _ => AppIcons.helpCircle,
};

/// paste_text: 本文と、差し込み（`{date}` など）の切り替え。
class _PasteTextForm extends StatefulWidget {
  const _PasteTextForm({required this.action, required this.enabled, required this.onChanged});
  final MacroAction action;
  final bool enabled;
  final ValueChanged<MacroAction> onChanged;

  @override
  State<_PasteTextForm> createState() => _PasteTextFormState();
}

class _PasteTextFormState extends State<_PasteTextForm> {
  late final _controller = TextEditingController(text: widget.action.str('text') ?? '');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// カーソル位置（選択していればその範囲）に差し込む。
  void _insert(String placeholder) {
    final value = _controller.value;
    final at = value.selection.isValid ? value.selection : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(at.start, at.end, placeholder);
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: at.start + placeholder.length),
    );
    widget.onChanged(widget.action.withField('text', text));
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.action;
    final expand = a['expand'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SyncedTextField(
          controller: _controller,
          value: a.str('text') ?? '',
          label: '貼り付けるテキスト',
          helper: 'クリップボード経由で貼り付け（Ctrl+V）、終わったら元のクリップボードの内容に戻します',
          maxLines: 4,
          enabled: widget.enabled,
          onChanged: (v) => widget.onChanged(a.withField('text', v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('差し込みを使う'),
          subtitle: const Text('実行するときに {date} などを置き換えます'),
          value: expand,
          onChanged: widget.enabled ? (v) => widget.onChanged(a.withField('expand', v ? true : null)) : null,
        ),
        if (expand) ...[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final p in placeholders.entries)
                ActionChip(
                  label: Text(p.key),
                  tooltip: '${p.value}を挿入',
                  onPressed: widget.enabled ? () => _insert(p.key) : null,
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text('波かっこそのものは {{ }} と書きます', style: Theme.of(context).textTheme.bodySmall),
        ],
      ],
    );
  }
}

/// call_macro: 呼び先を今あるマクロから選ぶ（自分自身は出さない）。
class _CallMacroForm extends StatelessWidget {
  const _CallMacroForm({
    required this.action,
    required this.enabled,
    required this.macros,
    required this.selfId,
    required this.onChanged,
  });
  final MacroAction action;
  final bool enabled;
  final List<MacroSummary> macros;
  final String selfId;
  final ValueChanged<MacroAction> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final id = action.str('macro') ?? '';
    final selected = macros.where((m) => m.id == id && m.id != selfId).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownMenu<String>(
          key: ValueKey('call-$id-${macros.length}'),
          trailingIcon: const Icon(AppIcons.chevronDown),
          selectedTrailingIcon: const Icon(AppIcons.chevronUp),
          initialSelection: id.isEmpty ? null : id,
          enabled: enabled,
          label: const Text('呼び出すマクロ'),
          expandedInsets: EdgeInsets.zero,
          dropdownMenuEntries: [
            for (final m in macros)
              if (m.id != selfId) DropdownMenuEntry(value: m.id, label: '${m.name}（${m.id}）'),
            if (selected == null && id.isNotEmpty)
              DropdownMenuEntry(value: id, label: id == selfId ? '$id（自分自身）' : '$id（見つかりません）'),
          ],
          onSelected: (v) {
            if (v != null) onChanged(action.withField('macro', v));
          },
        ),
        if (selected != null && selected.status != ApprovalStatus.approved)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                StatusChip(status: selected.status),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('呼び出し先が承認されていないと、このマクロは実行されません', style: text.bodySmall?.copyWith(color: scheme.tertiary)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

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
          trailingIcon: const Icon(AppIcons.chevronDown),
          selectedTrailingIcon: const Icon(AppIcons.chevronUp),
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
          trailingIcon: const Icon(AppIcons.chevronDown),
          selectedTrailingIcon: const Icon(AppIcons.chevronUp),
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
    this.controller,
  });

  /// 呼ぶ側で持つコントローラ（カーソル位置への挿入に使う）。破棄も呼ぶ側がする。
  final TextEditingController? controller;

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
  late final _controller = widget.controller ?? TextEditingController(text: widget.value);

  @override
  void didUpdateWidget(SyncedTextField old) {
    super.didUpdateWidget(old);
    final norm = widget.normalize ?? (s) => s;
    if (norm(_controller.text) != norm(widget.value)) _controller.text = widget.value;
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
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
