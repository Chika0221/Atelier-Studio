import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';
import '../../app/motion.dart';
import '../../app/theme.dart';
import '../../core/keyboard/keycodes.dart';

/// キーコードを選ぶパネル。左の列に検索と分類、右の残り全部にキーの格子。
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
  final _search = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 格子の中身が変わるときは先頭に戻す。
  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _setQuery(String v) {
    _toTop();
    setState(() => _query = v);
  }

  void _setCategory(KeycodeCategory c) {
    _toTop();
    setState(() => _category = c);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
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

    // 左列の幅と分類ボタンの高さは、一番長い分類名が切れないように実測で決める
    final categoryStyle = DefaultTextStyle.of(context).style.merge(text.labelMedium);
    final painter = TextPainter(textDirection: Directionality.of(context), textScaler: MediaQuery.textScalerOf(context));
    var longest = 0.0, lineHeight = 0.0;
    for (final c in categories) {
      painter
        ..text = TextSpan(text: c.label, style: categoryStyle)
        ..layout();
      longest = math.max(longest, painter.width);
      lineHeight = math.max(lineHeight, painter.height);
    }
    painter.dispose();
    final leftWidth = ((longest.ceilToDouble() + 12) * 2 + _categoryGap).clamp(192.0, 240.0);
    final categoryHeight = math.max(28.0, lineHeight.ceilToDouble() + 8);
    final searchHeight = math.max(38.0, MediaQuery.textScalerOf(context).scale(14) + 20);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: leftWidth,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SearchBar(
                controller: _search,
                constraints: BoxConstraints.tightFor(height: searchHeight),
                textStyle: WidgetStatePropertyAll(text.bodyMedium?.copyWith(color: scheme.onSurface)),
                hintStyle: WidgetStatePropertyAll(text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                leading: const Icon(AppIcons.search, size: 18),
                trailing: [
                  if (_query.isNotEmpty)
                    IconButton(
                      tooltip: '検索語を消す',
                      style: const ButtonStyle(
                        minimumSize: WidgetStatePropertyAll(Size.square(28)),
                        fixedSize: WidgetStatePropertyAll(Size.square(28)),
                        padding: WidgetStatePropertyAll(EdgeInsets.zero),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.standard,
                      ),
                      iconSize: 16,
                      onPressed: () {
                        _search.clear();
                        _setQuery('');
                      },
                      icon: const Icon(AppIcons.close),
                    ),
                ],
                onChanged: _setQuery,
                padding: const WidgetStatePropertyAll(EdgeInsets.only(left: 10, right: 6)),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: AnimatedOpacity(
                  opacity: q.isEmpty ? 1 : 0.4,
                  duration: SpringMotion.defaultEffects.durationOf(context),
                  curve: SpringMotion.defaultEffects.curve,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: _categoryGap,
                      children: [
                        for (var i = 0; i < categories.length; i += 2)
                          Row(
                            spacing: _categoryGap,
                            children: [
                              for (var k = i; k < i + 2; k++)
                                Expanded(
                                  child: k < categories.length
                                      ? _CategoryButton(
                                          label: categories[k].label,
                                          style: text.labelMedium,
                                          height: categoryHeight,
                                          selected: categories[k] == _category,
                                          onTap: q.isEmpty ? () => _setCategory(categories[k]) : null,
                                        )
                                      : const SizedBox.shrink(),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Text('見つかりません', style: TextStyle(color: scheme.onSurfaceVariant)),
                )
              // 下に続きがあることが分かるように、つまみを常に出す
              : ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                  child: Scrollbar(
                    controller: _scroll,
                    thumbVisibility: true,
                    child: GridView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.only(right: 12),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 52,
                        mainAxisSpacing: 5,
                        crossAxisSpacing: 5,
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
                ),
        ),
      ],
    );
  }
}

const _categoryGap = 4.0;

/// 分類の切り替え（2 列に並べる小さなボタン）。[onTap] が null の間は無効。
class _CategoryButton extends StatelessWidget {
  const _CategoryButton({
    required this.label,
    required this.style,
    required this.height,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final TextStyle? style;
  final double height;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      enabled: onTap != null,
      child: Material(
        color: selected ? scheme.secondaryContainer : scheme.surfaceContainerHigh,
        borderRadius: selected ? AppShapes.large : AppShapes.small,
        child: InkWell(
          onTap: onTap,
          borderRadius: selected ? AppShapes.large : AppShapes.small,
          child: SizedBox(
            height: height,
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: style?.copyWith(
                  color: selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                  fontWeight: selected ? FontWeight.w700 : null,
                ),
              ),
            ),
          ),
        ),
      ),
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
            padding: const EdgeInsets.all(3),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  entry.label.isEmpty ? '∅' : entry.label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: isCurrent ? scheme.onPrimaryContainer : scheme.onSurface,
                    fontSize: 13,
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
