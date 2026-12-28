import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/agent_scope.dart';
import '../../../app/app_icons.dart';
import '../../../app/motion.dart';
import '../../../app/theme.dart';
import '../../../core/ipc/messages.dart';
import '../../../core/keyboard/keyboard_geometry.dart';
import '../../../core/keyboard/keycodes.dart';
import '../keymap_controller.dart';
import '../keymap_draft.dart';

/// 配列図（vial.json の KLE の配置どおり）にキーキャップを並べる。
///
/// 表示するのは下書きの値。未適用のキーは枠で囲む。
/// [preview] があれば、そのキーは履歴の項目の変更後の値で重ねて表示する（履歴パネルのホバー）。
class KeyboardView extends StatelessWidget {
  const KeyboardView({
    super.key,
    required this.draft,
    required this.layer,
    required this.selected,
    required this.onSelect,
    this.enabled = true,
    this.preview,
    this.agentKeys = const {},
    this.proposal = const {},
    this.focusedProposal,
  });

  final KeymapDraft draft;
  final int layer;
  final KeyPos? selected;
  final ValueChanged<KeyPos> onSelect;
  final bool enabled;

  /// 重ねて表示する変更（[layer] のキーだけ。位置 → 変わったキー）。
  final Map<KeyPos, KeyDiff>? preview;

  /// AI が書いたキー（[layer] の位置。AGENT の色の枠と印を付ける）。
  final Set<KeyPos> agentKeys;

  /// AI が提案していて、まだ書き込んでいない変更（[layer] のキーだけ）。提案の値を AGENT の色の枠と字で出す。
  final Map<KeyPos, KeyDiff> proposal;

  /// 提案の一覧で押して見ているキー（[proposal] のうち 1 つ。AGENT の色で塗る）。
  final KeyPos? focusedProposal;

  @override
  Widget build(BuildContext context) {
    final KeymapData data = draft.base;
    final keys = placeKeys(data.layout);
    final size = layoutSize(keys);
    final table = KeycodeTable(data.keycodeVersion);
    if (keys.isEmpty) {
      return const Center(child: Text('配列図にキーがありません'));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // 1u の大きさ。収まる範囲で最大 64px
        final unit = math.min(64.0, math.min(constraints.maxWidth / size.width, constraints.maxHeight / size.height));
        return Center(
          child: SizedBox(
            width: size.width * unit,
            height: size.height * unit,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final k in keys)
                  _positioned(k, unit, switch (preview?[(row: k.row, col: k.col)]) {
                    _ when proposal.containsKey((row: k.row, col: k.col)) => KeyCap(
                      label: table.describe(proposal[(row: k.row, col: k.col)]!.after),
                      selected: false,
                      proposed: true,
                      focused: focusedProposal == (row: k.row, col: k.col),
                      enabled: enabled,
                      unit: unit,
                      tooltip:
                          '(${k.row}, ${k.col})  ${table.qmkName(proposal[(row: k.row, col: k.col)]!.before)}'
                          ' → ${table.qmkName(proposal[(row: k.row, col: k.col)]!.after)}（AI の提案）',
                      onTap: () => onSelect((row: k.row, col: k.col)),
                    ),
                    final p? => KeyCap(
                      label: table.describe(p.after),
                      selected: false,
                      previewing: true,
                      agent: agentKeys.contains((row: k.row, col: k.col)),
                      enabled: enabled,
                      unit: unit,
                      tooltip: '(${k.row}, ${k.col})  ${table.qmkName(p.before)} → ${table.qmkName(p.after)}（履歴）',
                      onTap: () => onSelect((row: k.row, col: k.col)),
                    ),
                    null => KeyCap(
                      label: table.describe(draft.valueAt(layer, k.row, k.col)),
                      selected: selected == (row: k.row, col: k.col),
                      pending: draft.isPending(layer, k.row, k.col),
                      agent: agentKeys.contains((row: k.row, col: k.col)),
                      enabled: enabled,
                      unit: unit,
                      tooltip:
                          '(${k.row}, ${k.col})  ${table.qmkName(draft.valueAt(layer, k.row, k.col))}'
                          '${draft.isPending(layer, k.row, k.col) ? '（未適用）' : ''}'
                          '${agentKeys.contains((row: k.row, col: k.col)) ? '（AI が変更）' : ''}',
                      onTap: () => onSelect((row: k.row, col: k.col)),
                    ),
                  }),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _positioned(PlacedKey k, double unit, Widget child) {
    final box = SizedBox(width: k.w * unit, height: k.h * unit, child: child);
    final r = k.key.r;
    return Positioned(
      left: k.x * unit,
      top: k.y * unit,
      child: r == 0
          ? box
          : Transform.rotate(
              angle: r * math.pi / 180,
              // 回転の中心（KLE の rx, ry）をキーの左上からの位置に直す
              origin: Offset((k.pivot.dx - k.x) * unit - k.w * unit / 2, (k.pivot.dy - k.y) * unit - k.h * unit / 2),
              child: box,
            ),
    );
  }
}

/// キーキャップ1個。選ぶと形と色が spring で変わる（M3E の shape morph の代わり）。
class KeyCap extends StatefulWidget {
  const KeyCap({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.unit,
    this.tooltip,
    this.enabled = true,
    this.pending = false,
    this.previewing = false,
    this.agent = false,
    this.proposed = false,
    this.focused = false,
  });

  final KeycodeLabel label;

  /// AI が提案しているキー（面は変えず、丸い形と AGENT の色の枠・字）。
  final bool proposed;

  /// 提案の一覧で押して見ているキー（面を AGENT の色で塗る。[proposed] と一緒に使う）。
  final bool focused;

  /// AI が書いたキー（AGENT の色の枠と「AI」の印。色だけに頼らない）。
  final bool agent;
  final bool selected;

  /// 履歴の変更を重ねて表示しているキー（色と枠を変える）。
  final bool previewing;

  /// 下書きにあって、まだ書き込んでいないキー（枠で囲む）。
  final bool pending;
  final VoidCallback onTap;
  final double unit;
  final String? tooltip;
  final bool enabled;

  @override
  State<KeyCap> createState() => _KeyCapState();
}

class _KeyCapState extends State<KeyCap> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sel = widget.selected;
    final unknown = !widget.label.known;
    final empty = widget.label.text.isEmpty;

    final ai = AgentColors.of(scheme.brightness);
    final accent = ai.accent;
    final bg = widget.focused
        ? accent
        : sel
        ? scheme.primary
        : widget.previewing
        ? scheme.tertiaryContainer
        : unknown
        ? scheme.tertiaryContainer
        : _hover
        ? scheme.secondaryContainer
        : scheme.surfaceContainerHigh;
    final fg = widget.focused
        ? ai.onAccent
        : widget.proposed
        ? accent
        : sel
        ? scheme.onPrimary
        : widget.previewing
        ? scheme.onTertiaryContainer
        : unknown
        ? scheme.onTertiaryContainer
        : scheme.onSurface;
    // 選択中は角を大きく丸める（形の変化で選択を伝える）。AI の提案はさらに丸い形にして、ほかのキーと形で分ける
    final radius =
        widget.unit *
        (widget.proposed
            ? 0.45
            : sel
            ? 0.32
            : 0.14);
    final spatial = SpringMotion.fastSpatial;
    final effects = SpringMotion.fastEffects;
    final border = widget.proposed
        ? BorderSide(color: accent, width: 2)
        : widget.agent
        ? BorderSide(color: accent, width: 2.5)
        : widget.previewing
        ? BorderSide(color: scheme.tertiary, width: 2.5)
        : widget.pending
        ? BorderSide(color: sel ? scheme.onPrimaryContainer : scheme.primary, width: 2.5)
        : unknown && !sel
        ? BorderSide(color: scheme.tertiary, width: 1.5)
        : null;

    final face = Padding(
      padding: EdgeInsets.all(widget.unit * 0.06),
      child: Center(
        child: empty
            ? SpringColor(
                color: fg.withValues(alpha: 0.35),
                motion: effects,
                builder: (context, color) => Icon(AppIcons.ban, size: widget.unit * 0.26, color: color),
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(widget.label.text, textAlign: TextAlign.center, maxLines: 2),
              ),
      ),
    );

    // 角丸と枠の太さは spatial、面と枠の色は effects
    Widget cap = AnimatedScale(
      scale: _pressed ? 0.92 : 1,
      duration: spatial.durationOf(context),
      curve: spatial.curve,
      child: Padding(
        padding: EdgeInsets.all(widget.unit * 0.05),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: radius),
          duration: spatial.durationOf(context),
          curve: spatial.curve,
          builder: (context, corner, child) => TweenAnimationBuilder<double>(
            tween: Tween(end: border?.width ?? 0),
            duration: spatial.durationOf(context),
            curve: spatial.curve,
            builder: (context, width, _) => SpringColor(
              color: bg,
              motion: effects,
              builder: (context, color) => SpringColor(
                // 枠が無いときは、面の色へ溶かして消す
                color: border?.color ?? bg.withValues(alpha: 0),
                motion: effects,
                builder: (context, line) => DecoratedBox(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(math.max(0, corner)),
                    // 太さ 0 の枠は極細の線になるので、描かない
                    border: width > 0.05 ? Border.all(color: line, width: width) : null,
                  ),
                  // 枠の分だけ内側に寄せる
                  child: Padding(padding: EdgeInsets.all(math.max(0, width)), child: child),
                ),
              ),
            ),
          ),
          child: AnimatedDefaultTextStyle(
            duration: effects.durationOf(context),
            curve: effects.curve,
            style: TextStyle(
              fontFamily: 'Kosugi Maru',
              color: fg,
              fontSize: math.max(9, widget.unit * 0.2),
              height: 1.15,
              fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
            ),
            child: face,
          ),
        ),
      ),
    );

    cap = MouseRegion(
      cursor: widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _pressed = false;
      }),
      child: GestureDetector(
        onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: widget.enabled ? widget.onTap : null,
        child: cap,
      ),
    );

    if (widget.agent) {
      final c = AgentColors.of(scheme.brightness);
      cap = Stack(
        clipBehavior: Clip.none,
        children: [
          cap,
          Positioned(
            top: 0,
            right: 0,
            child: IgnorePointer(
              child: Container(
                color: c.accent,
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Text(
                  'AI',
                  style: TextStyle(
                    color: c.onAccent,
                    fontFamily: 'monospace',
                    fontSize: math.max(8, widget.unit * 0.15),
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Semantics(
      button: true,
      selected: sel,
      label: widget.tooltip,
      child: widget.tooltip == null
          ? cap
          : Tooltip(message: widget.tooltip!, waitDuration: const Duration(milliseconds: 500), child: cap),
    );
  }
}

/// キーキャップ1個ぶんの見本（ピッカーや確認ダイアログで使う）。
class KeyCapPreview extends StatelessWidget {
  const KeyCapPreview({super.key, required this.label, this.size = 56, this.highlighted = false});

  final KeycodeLabel label;
  final double size;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = highlighted
        ? scheme.primary
        : label.known
        ? scheme.surfaceContainerHigh
        : scheme.tertiaryContainer;
    final fg = highlighted
        ? scheme.onPrimary
        : label.known
        ? scheme.onSurface
        : scheme.onTertiaryContainer;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: bg, borderRadius: AppShapes.large),
      padding: const EdgeInsets.all(6),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label.text.isEmpty ? '∅' : label.text,
            textAlign: TextAlign.center,
            style: TextStyle(color: fg, fontWeight: FontWeight.w600, height: 1.15),
          ),
        ),
      ),
    );
  }
}
