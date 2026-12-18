import 'package:material_ui/material_ui.dart';

import '../../app/motion.dart';
import '../../app/theme.dart';
import '../../core/keyboard/keycodes.dart';

/// キーコードを選ぶパネル。分類のチップ・検索・キーの格子。
class KeycodePicker extends StatefulWidget {
  const KeycodePicker({
    super.key,
    required this.table,
    required this.layers,
    required this.current,
    required this.onPick,
    this.enabled = true,
  });

  final KeycodeTable table;
  final int layers;

  /// 選択中のキーの今の値（格子で強調する）。
  final int? current;
  final ValueChanged<KeycodeEntry> onPick;
  final bool enabled;

  @override
  State<KeycodePicker> createState() => _KeycodePickerState();
}

class _KeycodePickerState extends State<KeycodePicker> {
  KeycodeCategory _category = KeycodeCategory.basic;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final all = widget.table.pickerEntries(widget.layers);
    final q = _query.trim().toLowerCase();
    final entries = q.isEmpty
        ? all.where((e) => e.category == _category).toList()
        : all
              .where(
                (e) =>
                    e.qmkId.toLowerCase().contains(q) ||
                    e.label.toLowerCase().replaceAll('\n', ' ').contains(q) ||
                    (e.description?.toLowerCase().contains(q) ?? false),
              )
              .toList();
    final categories = KeycodeCategory.values.where((c) => all.any((e) => e.category == c)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SearchBar(
          hintText: 'キーコードを検索（例: esc, KC_VOLU, MO）',
          leading: const Icon(Icons.search_rounded),
          onChanged: (v) => setState(() => _query = v),
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16)),
        ),
        const SizedBox(height: 12),
        AnimatedOpacity(
          opacity: q.isEmpty ? 1 : 0.4,
          duration: SpringMotion.defaultEffects.duration,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in categories)
                ChoiceChip(
                  label: Text(c.label),
                  selected: c == _category,
                  onSelected: q.isEmpty ? (_) => setState(() => _category = c) : null,
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Text('見つかりません', style: TextStyle(color: scheme.onSurfaceVariant)),
                )
              : GridView.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 72,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final e = entries[i];
                    return _KeycodeTile(
                      entry: e,
                      isCurrent: e.code == widget.current,
                      enabled: widget.enabled,
                      onTap: () => widget.onPick(e),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _KeycodeTile extends StatelessWidget {
  const _KeycodeTile({required this.entry, required this.isCurrent, required this.enabled, required this.onTap});

  final KeycodeEntry entry;
  final bool isCurrent;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tooltip = [
      entry.qmkId,
      if (entry.description != null) entry.description!,
      formatKeycode(entry.code),
    ].join('\n');
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: Material(
        color: isCurrent ? scheme.primaryContainer : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: isCurrent ? AppShapes.largeIncreased : AppShapes.medium,
          side: isCurrent ? BorderSide(color: scheme.primary, width: 2) : BorderSide.none,
        ),
        child: InkWell(
          onTap: enabled ? onTap : null,
          customBorder: const RoundedRectangleBorder(borderRadius: AppShapes.medium),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  entry.label.isEmpty ? '∅' : entry.label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: isCurrent ? scheme.onPrimaryContainer : scheme.onSurface,
                    fontWeight: FontWeight.w600,
                    height: 1.15,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
