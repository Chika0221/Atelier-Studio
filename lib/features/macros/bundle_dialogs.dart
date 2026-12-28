import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';
import '../../core/ipc/messages.dart';
import 'macros_controller.dart';

/// `.atpack` の取り込み前の確認画面（ipc.md §4.29 の結果を見せる）。取り込むなら、ID が重なる項目の選び方を返す。
/// キャンセルなら `null`。
///
/// 取り込んだものはすべて未承認になる（承認の流れを通るまで実行されない）。中身は［ファイル］で確かめられる。
/// ID が重なる項目は、既定が「スキップ」で、項目ごとに「別の ID で追加」「上書き」を選べる。
Future<List<ImportResolution>?> confirmImport(BuildContext context, PackPreview preview) => showDialog(
  context: context,
  builder: (_) => _ImportDialog(preview: preview),
);

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({required this.preview});
  final PackPreview preview;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  /// `kind/id` → 選び方（ID が重なる項目だけ。既定は skip）。
  final _choices = <String, String>{};

  String _key(String kind, String id) => '$kind/$id';
  String _choice(String kind, String id) => _choices[_key(kind, id)] ?? ConflictResolution.skip;

  /// 取り込むものが1つでもあるか（重ならない項目は常に追加。重なる項目は skip 以外を選んだとき）。
  bool get _hasWork {
    final info = widget.preview.info;
    return info.macros.any((m) => !m.exists || _choice(BundleKind.macro, m.id) != ConflictResolution.skip) ||
        info.actions.any((a) => !a.exists || _choice(BundleKind.action, a.id) != ConflictResolution.skip);
  }

  List<ImportResolution> _resolutions() {
    final info = widget.preview.info;
    return [
      for (final m in info.macros)
        if (m.exists) ImportResolution(kind: BundleKind.macro, id: m.id, resolution: _choice(BundleKind.macro, m.id)),
      for (final a in info.actions)
        if (a.exists) ImportResolution(kind: BundleKind.action, id: a.id, resolution: _choice(BundleKind.action, a.id)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.preview.info;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final size = MediaQuery.sizeOf(context);
    return AlertDialog(
      icon: const Icon(AppIcons.download),
      title: const Text('インポートの確認'),
      content: SizedBox(
        width: (size.width * 0.7).clamp(320, 760).toDouble(),
        height: (size.height * 0.6).clamp(240, 640).toDouble(),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.preview.fileName, style: text.titleSmall),
              const SizedBox(height: 8),
              const Text(
                '取り込んだものはすべて未承認です。マクロは保存（承認）、アクションは承認するまで実行されません。'
                'コマンドや定型文、スクリプトなどの中身がそのまま入っているので、内容を確かめてから取り込んでください。',
              ),
              if (info.macros.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('マクロ（${info.macros.length}）', style: text.titleSmall),
                for (final m in info.macros)
                  _ItemTile(
                    key: ValueKey('import-macro-${m.id}'),
                    title: m.name,
                    subtitle:
                        '${m.id}・${m.actionCount} 個のアクション'
                        '${m.uses.isEmpty ? '' : '・呼び出すアクション: ${m.uses.join('、')}'}'
                        '${m.calls.isEmpty ? '' : '・呼び出すマクロ: ${m.calls.join('、')}'}',
                    exists: m.exists,
                    choice: _choice(BundleKind.macro, m.id),
                    choiceKey: ValueKey('resolution-macro-${m.id}'),
                    existsLabel: '同じ ID のマクロがあります',
                    renameNote: '新しい ID は自動で付けます',
                    onChoice: (v) => setState(() => _choices[_key(BundleKind.macro, m.id)] = v),
                  ),
              ],
              if (info.actions.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('ユーザー定義アクション（${info.actions.length}）', style: text.titleSmall),
                for (final a in info.actions)
                  _ItemTile(
                    key: ValueKey('import-action-${a.id}'),
                    title: a.name,
                    subtitle: '${a.id}・${a.files.length} 個のファイル',
                    exists: a.exists,
                    choice: _choice(BundleKind.action, a.id),
                    choiceKey: ValueKey('resolution-action-${a.id}'),
                    existsLabel: '同じ ID のアクションがあります',
                    renameNote: '新しい ID は自動で付け、取り込むマクロの呼び出しも書き換えます',
                    onChoice: (v) => setState(() => _choices[_key(BundleKind.action, a.id)] = v),
                    files: [for (final f in a.files) '${f.path}（${f.size} バイト）'],
                  ),
              ],
              if (!_hasWork)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    '取り込むものがありません。重なる項目は、別の ID で追加するか上書きを選んでください',
                    style: text.bodySmall?.copyWith(color: scheme.error),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('キャンセル')),
        FilledButton(
          onPressed: _hasWork ? () => Navigator.pop(context, _resolutions()) : null,
          child: const Text('インポート'),
        ),
      ],
    );
  }
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.exists,
    required this.choice,
    required this.choiceKey,
    required this.existsLabel,
    required this.renameNote,
    required this.onChoice,
    this.files = const [],
  });

  final String title;
  final String subtitle;
  final bool exists;
  final String choice;
  final Key choiceKey;
  final String existsLabel;
  final String renameNote;
  final ValueChanged<String> onChoice;
  final List<String> files;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Card(
        margin: EdgeInsets.zero,
        color: scheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(subtitle, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              if (files.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    files.join('\n'),
                    style: text.bodySmall?.copyWith(fontFamily: 'monospace', color: scheme.onSurfaceVariant),
                  ),
                ),
              if (exists) ...[
                const SizedBox(height: 8),
                Text(existsLabel, style: text.labelMedium?.copyWith(color: scheme.error)),
                const SizedBox(height: 4),
                SegmentedButton<String>(
                  key: choiceKey,
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: ConflictResolution.skip, label: Text('スキップ')),
                    ButtonSegment(value: ConflictResolution.rename, label: Text('別の ID で追加')),
                    ButtonSegment(value: ConflictResolution.overwrite, label: Text('上書き')),
                  ],
                  selected: {choice},
                  onSelectionChanged: (s) => onChoice(s.first),
                ),
                if (choice == ConflictResolution.rename)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(renameNote, style: text.bodySmall),
                  ),
                if (choice == ConflictResolution.overwrite)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('既存の内容は置き換わり、承認も取り消されます', style: text.bodySmall),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
