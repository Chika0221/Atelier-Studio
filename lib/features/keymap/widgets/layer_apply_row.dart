import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/motion.dart';
import '../../../app/theme.dart';
import '../../../core/keyboard/keycodes.dart';
import '../keymap_controller.dart';
import '../keymap_history.dart';

/// 適用バーの詰め方。後ろほど狭い。
enum _BarDensity {
  /// 全文の状態文と、文字のボタン。
  full,

  /// 状態文を件数だけに（変更なしはアイコンだけ）。
  shortMessage,

  /// さらに［破棄］をアイコンボタンに。
  iconDiscard,

  /// さらに［適用］もアイコンボタンに（最小幅で文字を拡大したときなどの最後の手段）。
  iconApply,
}

const _gap = 8.0;
const _barHeight = 48.0;
const _iconButtonWidth = 36.0;
const _buttonPadding = 14.0;
const _buttonIconSize = 18.0;

/// 「未適用の変更はありません」。タブの詰め方を決めるときの基準の文言でもある。
const _noChangeMessage = '未適用の変更はありません';

/// レイヤーの切り替えと適用バーの行。使える幅を実測の文字幅と比べて、重ならない詰め方を選ぶ。
///
/// - タブ: 全文のタブと全文の適用バー（変更なし）が並ぶなら「レイヤー n」、足りなければ数字だけ。
///   適用バーの今の文言には左右されない（下書きの有無でタブがちらつかないように）
/// - 適用バー: タブを除いた残りに入る、一番詳しい [_BarDensity]
/// - それでも入らないときは適用バーを次の行へ
class LayerApplyRow extends StatelessWidget {
  const LayerApplyRow({
    super.key,
    required this.layers,
    required this.selected,
    required this.onSelectLayer,
    required this.state,
    required this.table,
    required this.onApply,
    required this.onDiscard,
    required this.onUndo,
    required this.onRedo,
  });

  final int layers;
  final int selected;
  final ValueChanged<int> onSelectLayer;
  final KeymapViewState state;
  final KeycodeTable table;
  final VoidCallback onApply;
  final VoidCallback onDiscard;
  final VoidCallback onUndo;
  final VoidCallback onRedo;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final base = DefaultTextStyle.of(context).style;
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double measure(String s, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: s, style: base.merge(style)),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = painter.width.ceilToDouble();
      painter.dispose();
      return w;
    }

    final message = _BarMessage.of(state);
    double barWidth(_BarDensity density, _BarMessage m) {
      final label = m.label(density);
      final discard = density.index >= _BarDensity.iconDiscard.index
          ? _iconButtonWidth
          : math.max(48.0, measure('破棄', text.labelLarge) + _buttonPadding * 2);
      final apply = density == _BarDensity.iconApply
          ? _iconButtonWidth + 4
          : measure('適用', text.labelLarge) + _buttonPadding * 2 + _buttonIconSize + 8;
      return (density == _BarDensity.full ? 16.0 : 10.0) + // 左の余白
          20 + // 状態のアイコン
          (label == null ? 0 : 6 + measure(label, text.titleSmall)) +
          4 +
          _iconButtonWidth * 2 + // 戻す・やり直す
          discard +
          4 +
          apply +
          4 + // 右の余白
          2; // 丸め誤差の分
    }

    const tabStyle = TextStyle(fontWeight: FontWeight.w700);
    final fullTabs = _TabMetrics(
      widths: [for (var i = 0; i < layers; i++) measure('レイヤー $i', tabStyle) + 36],
      selectedExtra: 12,
      spacing: 4,
      leading: 0,
    );
    final compactTabs = _TabMetrics(
      widths: [for (var i = 0; i < layers; i++) math.max(36.0, measure('$i', tabStyle) + 16)],
      selectedExtra: 8,
      spacing: 2,
      leading: 20,
    );
    const reference = _BarMessage(icon: Icons.check_rounded, full: _noChangeMessage, short: null);

    return LayoutBuilder(
      builder: (context, c) {
        final width = c.maxWidth;
        final compact = fullTabs.total + _gap + barWidth(_BarDensity.full, reference) > width;
        final tabs = compact ? compactTabs : fullTabs;
        // レイヤーが多くて入りきらないときは横スクロールにして、適用バーの分を残す
        final fourTabs = compactTabs.widthOfFirst(4);
        final tabsReserved = math.min(tabs.total, math.max(width * 0.4, fourTabs));
        final barMax = width - tabsReserved - _gap;
        _BarDensity? density;
        for (final d in _BarDensity.values) {
          if (barWidth(d, message) <= barMax) {
            density = d;
            break;
          }
        }
        final wrapped = density == null;
        if (wrapped) {
          density = _BarDensity.values.firstWhere(
            (d) => barWidth(d, message) <= width,
            orElse: () => _BarDensity.iconApply,
          );
        }
        final selector = _LayerSelector(
          layers: layers,
          selected: selected,
          compact: compact,
          metrics: tabs,
          onSelected: onSelectLayer,
        );
        final bar = ConstrainedBox(
          key: const ValueKey('keymap-apply-bar'),
          constraints: BoxConstraints(maxWidth: math.max(0, wrapped ? width : barMax)),
          child: _ApplyBar(
            density: density,
            message: message,
            state: state,
            table: table,
            onApply: onApply,
            onDiscard: onDiscard,
            onUndo: onUndo,
            onRedo: onRedo,
          ),
        );
        if (wrapped) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              selector,
              const SizedBox(height: _gap),
              Align(alignment: Alignment.centerRight, child: bar),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: selector),
            const SizedBox(width: _gap),
            bar,
          ],
        );
      },
    );
  }
}

/// タブの並びの寸法（実測した文字幅から決める）。
class _TabMetrics {
  const _TabMetrics({required this.widths, required this.selectedExtra, required this.spacing, required this.leading});

  final List<double> widths;
  final double selectedExtra;
  final double spacing;

  /// 先頭のレイヤーアイコンの分。
  final double leading;

  double get total => widthOfFirst(widths.length);

  double widthOfFirst(int n) {
    final count = math.min(n, widths.length);
    var sum = leading + selectedExtra;
    for (var i = 0; i < count; i++) {
      sum += widths[i];
    }
    return sum + spacing * math.max(0, count - 1);
  }
}

/// レイヤーの切り替え（M3E の connected button group 風）。
///
/// 入りきらないときは横スクロールし、続きがある端をフェードさせる。選択中のタブは見える位置へ寄せる。
class _LayerSelector extends StatefulWidget {
  const _LayerSelector({
    required this.layers,
    required this.selected,
    required this.compact,
    required this.metrics,
    required this.onSelected,
  });

  final int layers;
  final int selected;

  /// 数字だけのタブにする。
  final bool compact;
  final _TabMetrics metrics;
  final ValueChanged<int> onSelected;

  @override
  State<_LayerSelector> createState() => _LayerSelectorState();
}

class _LayerSelectorState extends State<_LayerSelector> {
  final _controller = ScrollController();

  /// タブごとの固定のキー。付け替えるとタブが作り直されて、ばねアニメーションが出なくなる。
  final _tabKeys = <GlobalKey>[];

  /// 前に選択中のタブを寄せたときの状況。変わったときだけ寄せ直す（手でのスクロールを邪魔しない）。
  (int, double, bool)? _revealed;
  bool _moreBefore = false;
  bool _moreAfter = false;

  static const _fade = 24.0;

  @override
  void initState() {
    super.initState();
    _syncTabKeys();
  }

  @override
  void didUpdateWidget(_LayerSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTabKeys();
  }

  /// キーの数を layers に合わせる（残る分は使い回す）。
  void _syncTabKeys() {
    while (_tabKeys.length < widget.layers) {
      _tabKeys.add(GlobalKey());
    }
    _tabKeys.length = widget.layers;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _onMetrics(ScrollMetrics m) {
    final before = m.extentBefore > 0.5, after = m.extentAfter > 0.5;
    if (before != _moreBefore || after != _moreAfter) {
      // レイアウト中にも呼ばれるので、次のフレームで反映する
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {
            _moreBefore = before;
            _moreAfter = after;
          });
        }
      });
    }
    return false;
  }

  void _reveal(double viewport) {
    final situation = (widget.selected, viewport, widget.compact);
    if (situation == _revealed) return;
    _revealed = situation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.selected >= _tabKeys.length) return;
      final tab = _tabKeys[widget.selected].currentContext;
      if (tab == null || !_controller.hasClients) return;
      _controller.position.ensureVisible(tab.findRenderObject()!, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, c) {
        _reveal(c.maxWidth);
        return SizedBox(
          height: _barHeight,
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (n) => _onMetrics(n.metrics),
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: (n) => _onMetrics(n.metrics),
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) {
                  final edge = bounds.width <= 0 ? 0.0 : (_fade / bounds.width).clamp(0.0, 0.5);
                  const opaque = Color(0xFF000000), clear = Color(0x00000000);
                  return LinearGradient(
                    colors: [_moreBefore ? clear : opaque, opaque, opaque, _moreAfter ? clear : opaque],
                    stops: [0, edge, 1 - edge, 1],
                  ).createShader(bounds);
                },
                child: SingleChildScrollView(
                  controller: _controller,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      if (widget.compact)
                        SizedBox(
                          width: widget.metrics.leading,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Icon(Icons.layers_rounded, size: 16, color: scheme.onSurfaceVariant),
                          ),
                        ),
                      for (var i = 0; i < widget.layers; i++)
                        Padding(
                          key: _tabKeys[i],
                          padding: EdgeInsets.only(left: i == 0 ? 0 : widget.metrics.spacing),
                          child: _tab(context, i),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _tab(BuildContext context, int i) {
    final scheme = Theme.of(context).colorScheme;
    final spatial = SpringMotion.fastSpatial;
    final effects = SpringMotion.fastEffects;
    final isSelected = i == widget.selected;
    final name = 'レイヤー $i';
    final width = widget.metrics.widths[i] + (isSelected ? widget.metrics.selectedExtra : 0);
    // 選ばれたものは丸く、それ以外は内側の角を小さく（connected group の形）
    final radius = isSelected
        ? AppShapes.extraLarge
        : BorderRadius.horizontal(
            left: Radius.circular(i == 0 ? 24 : 8),
            right: Radius.circular(i == widget.layers - 1 ? 24 : 8),
          );
    Widget tab = Material(
      key: ValueKey('keymap-layer-$i'),
      color: Colors.transparent,
      child: InkWell(
        onTap: () => widget.onSelected(i),
        borderRadius: AppShapes.extraLarge,
        // 幅と角丸は spatial、面と文字の色は effects
        child: AnimatedContainer(
          duration: spatial.durationOf(context),
          curve: spatial.curve,
          width: width,
          height: _barHeight,
          child: TweenAnimationBuilder<BorderRadius?>(
            tween: BorderRadiusTween(end: radius),
            duration: spatial.durationOf(context),
            curve: spatial.curve,
            builder: (context, shape, label) => SpringColor(
              color: isSelected ? scheme.primary : scheme.surfaceContainerHighest,
              motion: effects,
              builder: (context, color) => DecoratedBox(
                decoration: BoxDecoration(color: color, borderRadius: shape),
                child: Center(child: label),
              ),
            ),
            child: SpringColor(
              color: isSelected ? scheme.onPrimary : scheme.onSurfaceVariant,
              motion: effects,
              builder: (context, color) => Text(
                widget.compact ? '$i' : name,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(color: color, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.compact) {
      tab = Tooltip(
        message: name,
        child: Semantics(
          label: name,
          button: true,
          selected: isSelected,
          onTap: () => widget.onSelected(i),
          excludeSemantics: true,
          child: tab,
        ),
      );
    }
    return tab;
  }
}

/// 適用バーの状態の表し方。[short] は狭いときの文（null ならアイコンだけ）。
class _BarMessage {
  const _BarMessage({required this.icon, required this.full, required this.short});

  factory _BarMessage.of(KeymapViewState state) {
    final draft = state.draft!;
    final n = draft.count;
    final count = n > 0 ? '$n キー' : null;
    final (icon, full) = state.applying
        ? (Icons.upload_rounded, '$n キーを書き込んでいます…')
        : state.vialMode
        ? (Icons.lock_rounded, 'Vialモード中は読み取り専用です')
        : draft.isHistoryJump
        ? (Icons.history_rounded, n == 0 ? '履歴の時点（今と同じ）' : '履歴の時点・未適用 $n キー')
        : n == 0
        ? (Icons.check_rounded, _noChangeMessage)
        : (Icons.edit_note_rounded, '未適用 $n キー');
    return _BarMessage(icon: icon, full: full, short: count);
  }

  final IconData icon;
  final String full;
  final String? short;

  String? label(_BarDensity density) => density == _BarDensity.full ? full : short;
}

/// 適用バー: 「未適用 n キー」［破棄］［適用］と、下書きの戻す / やり直す。
class _ApplyBar extends StatelessWidget {
  const _ApplyBar({
    required this.density,
    required this.message,
    required this.state,
    required this.table,
    required this.onApply,
    required this.onDiscard,
    required this.onUndo,
    required this.onRedo,
  });

  final _BarDensity density;
  final _BarMessage message;
  final KeymapViewState state;
  final KeycodeTable table;
  final VoidCallback onApply;
  final VoidCallback onDiscard;
  final VoidCallback onUndo;
  final VoidCallback onRedo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final draft = state.draft!;
    final n = draft.count;
    // 下書きの Undo / Redo が尽きたら、適用済みの履歴へ続く。ツールチップに戻す先を出す
    final undoEntry = state.historyUndoEntry, redoEntry = state.historyRedoEntry;
    final undoTip = !draft.canUndo && undoEntry != null
        ? '戻す: ${describeHistory(undoEntry, table, reverse: true)}'
        : '戻す（Ctrl+Z）';
    final redoTip = !draft.canRedo && redoEntry != null
        ? 'やり直す: ${describeHistory(redoEntry, table)}'
        : 'やり直す（Ctrl+Shift+Z）';

    final effects = SpringMotion.defaultEffects;
    final fg = n > 0 ? scheme.onSecondaryContainer : scheme.onSurfaceVariant;
    final busy = state.applying || state.historyBusy;
    final label = message.label(density);
    final onDiscardPressed = state.canDiscard ? onDiscard : null;
    final onApplyPressed = state.canApply ? onApply : null;

    // 幅を見積もれるように、ボタンの寸法は固定する
    const iconStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(_iconButtonWidth, 40)),
      fixedSize: WidgetStatePropertyAll(Size(_iconButtonWidth, 40)),
      padding: WidgetStatePropertyAll(EdgeInsets.zero),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
    );
    final textButtonStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(48, 40)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: _buttonPadding)),
      textStyle: WidgetStatePropertyAll(text.labelLarge),
      iconSize: const WidgetStatePropertyAll(_buttonIconSize),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
    );

    Widget status = busy
        ? const LoadingIndicator(constraints: BoxConstraints.tightFor(width: 20, height: 20))
        : Icon(message.icon, size: 20, color: fg);
    status = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        status,
        if (label != null) ...[
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: text.titleSmall?.copyWith(color: fg),
            ),
          ),
        ],
      ],
    );
    if (density != _BarDensity.full) status = Tooltip(message: message.full, child: status);

    return AnimatedContainer(
      duration: effects.durationOf(context),
      curve: effects.curve,
      height: _barHeight,
      padding: EdgeInsets.only(left: density == _BarDensity.full ? 16 : 10, right: 4),
      decoration: ShapeDecoration(
        color: n > 0 ? scheme.secondaryContainer : scheme.surfaceContainerHighest,
        shape: const StadiumBorder(),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: status),
          const SizedBox(width: 4),
          IconButton(
            style: iconStyle,
            tooltip: undoTip,
            onPressed: state.canUndo ? onUndo : null,
            icon: const Icon(Icons.undo_rounded),
          ),
          IconButton(
            style: iconStyle,
            tooltip: redoTip,
            onPressed: state.canRedo ? onRedo : null,
            icon: const Icon(Icons.redo_rounded),
          ),
          if (density.index >= _BarDensity.iconDiscard.index)
            IconButton(
              style: iconStyle,
              tooltip: '破棄',
              onPressed: onDiscardPressed,
              icon: const Icon(Icons.delete_outline_rounded),
            )
          else
            TextButton(style: textButtonStyle, onPressed: onDiscardPressed, child: const Text('破棄')),
          const SizedBox(width: 4),
          if (density == _BarDensity.iconApply)
            IconButton.filled(
              style: iconStyle,
              tooltip: '適用（Ctrl+S）',
              onPressed: onApplyPressed,
              icon: const Icon(Icons.save_rounded),
            )
          else
            Tooltip(
              message: 'Ctrl+S',
              child: FilledButton.icon(
                style: textButtonStyle,
                onPressed: onApplyPressed,
                icon: const Icon(Icons.save_rounded),
                label: const Text('適用'),
              ),
            ),
        ],
      ),
    );
  }
}
