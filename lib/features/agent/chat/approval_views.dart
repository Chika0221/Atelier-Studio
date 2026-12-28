// 会話の中の承認: 帯（広げた状態）・カード（たたんだ状態）・「どう変わるか」の面と、2 つをつなぐ形。
import 'dart:async';
import 'dart:math' as math;

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/agent_scope.dart';
import '../../../app/app_icons.dart';
import '../../../app/motion.dart';
import '../../../app/theme.dart';
import '../../../core/ipc/messages.dart';
import '../../../core/keyboard/keycodes.dart';
import '../../keymap/keymap_controller.dart';
import '../agent_controller.dart';
import 'proposal.dart';

/// 面と帯の外側の角の半径（[AppShapes.extraLargeIncreased] と同じ）。
const proposalRadius = 32.0;

/// 帯との付け根のへこんだ角の半径。
const proposalFillet = 28.0;

/// 「どう変わるか」の面と、会話のパネルの帯を 1 つにつないだ形。
///
/// [big] は配列図の下の面、[band] はパネルの中の帯。[t]（0〜1、ばねで少し超える）が 0 なら帯だけの
/// 角丸で、大きくなるほど帯が左へ伸びて [big] になる。帯が [big] の右端を越えたら、付け根を丸くへこませる。
Path proposalPath({required Rect big, required Rect band, required double t}) {
  const r = proposalRadius, fillet = proposalFillet;
  final left = band.left + (big.left - band.left) * t;
  final edge = big.right;
  if (left >= edge) {
    return Path()..addRRect(
      RRect.fromRectAndRadius(Rect.fromLTRB(left, band.top, band.right, band.bottom), const Radius.circular(r)),
    );
  }
  // 入力欄が伸びて帯が上がったときは、面も上へ伸ばして付け根の丸みを残す
  final fullTop = math.min(big.top, band.top - fillet - 16);
  final top = band.top + (fullTop - band.top) * t;
  final bottom = band.bottom + (big.bottom - band.bottom) * t;
  final width = edge - left;
  double atMost(double v) => math.max(0, math.min(r, v));

  final upper = math.min(fillet, atMost((band.top - top) / 2));
  final lower = math.min(fillet, atMost((bottom - band.bottom) / 2));
  final leftR = atMost(math.min(width / 2, (bottom - top) / 2));
  final topR = atMost(math.min(width / 2, band.top - top - upper));
  final bottomR = atMost(math.min(width / 2, bottom - band.bottom - lower));
  final bandR = atMost((band.bottom - band.top) / 2);
  Radius c(double v) => Radius.circular(v);

  return Path()
    ..moveTo(left + leftR, top)
    ..lineTo(edge - topR, top)
    ..arcToPoint(Offset(edge, top + topR), radius: c(topR))
    ..lineTo(edge, band.top - upper)
    ..arcToPoint(Offset(edge + upper, band.top), radius: c(upper), clockwise: false)
    ..lineTo(band.right - bandR, band.top)
    ..arcToPoint(Offset(band.right, band.top + bandR), radius: c(bandR))
    ..lineTo(band.right, band.bottom - bandR)
    ..arcToPoint(Offset(band.right - bandR, band.bottom), radius: c(bandR))
    ..lineTo(edge + lower, band.bottom)
    ..arcToPoint(Offset(edge, band.bottom + lower), radius: c(lower), clockwise: false)
    ..lineTo(edge, bottom - bottomR)
    ..arcToPoint(Offset(edge - bottomR, bottom), radius: c(bottomR))
    ..lineTo(left + leftR, bottom)
    ..arcToPoint(Offset(left, bottom - leftR), radius: c(leftR))
    ..lineTo(left, top + leftR)
    ..arcToPoint(Offset(left + leftR, top), radius: c(leftR))
    ..close();
}

/// [proposalPath] を塗る。帯の位置は、描くときに [bandKey] の実際の大きさから取る（組み立てと同じフレームでずれない）。
class ProposalSurfacePainter extends CustomPainter {
  ProposalSurfacePainter({
    required this.big,
    required this.bandKey,
    required this.areaKey,
    required this.progress,
    required this.color,
  }) : super(repaint: progress);

  final Rect big;
  final GlobalKey bandKey;

  /// この絵と同じ原点を持つ祖先。
  final GlobalKey areaKey;
  final Animation<double> progress;
  final Color color;

  Path? _path;

  @override
  void paint(Canvas canvas, Size size) {
    final band = bandKey.currentContext?.findRenderObject();
    final area = areaKey.currentContext?.findRenderObject();
    if (band is! RenderBox || area == null || !band.attached || !band.hasSize) {
      _path = null;
      return;
    }
    final rect = band.localToGlobal(Offset.zero, ancestor: area) & band.size;
    final path = proposalPath(big: big, band: rect, t: progress.value);
    _path = path;
    canvas.drawPath(path, Paint()..color = color);
  }

  /// 面の下の部品（キーコードの一覧）は押せない。
  @override
  bool hitTest(Offset position) => _path?.contains(position) ?? false;

  @override
  bool shouldRepaint(ProposalSurfacePainter old) => true;
}

/// 承認の操作。結果が返るまで、もう一度は押せない。
class _Actions extends StatefulWidget {
  const _Actions({super.key, required this.builder});
  final Widget Function(void Function(Future<void> Function()) run, bool busy) builder;

  @override
  State<_Actions> createState() => _ActionsState();
}

class _ActionsState extends State<_Actions> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    await action();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => widget.builder(_run, _busy);
}

class _Dot extends StatelessWidget {
  const _Dot();

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(color: AgentColors.of(Theme.of(context).brightness).accent, shape: BoxShape.circle),
  );
}

ButtonStyle _outlined(BuildContext context) => OutlinedButton.styleFrom(
  minimumSize: const Size(44, 44),
  side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
);

/// 広げたときの帯（背景は [ProposalSurfacePainter] が塗る）。
class ApprovalBand extends StatelessWidget {
  const ApprovalBand({
    super.key,
    required this.pending,
    required this.others,
    required this.onApprove,
    required this.onReject,
  });

  final Pending pending;

  /// ほかの承認待ちの件数。
  final int others;
  final Future<void> Function() onApprove;
  final Future<void> Function() onReject;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blocked = pending.findings.any((f) => f.blocking);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Text(
            '承認待ち${others > 0 ? '（ほか $others 件）' : ''}',
            style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          _Actions(
            key: ValueKey(pending.id),
            builder: (run, busy) => _ConnectedButtons(
              onApprove: busy || blocked ? null : () => run(onApprove),
              onReject: busy ? null : () => run(onReject),
            ),
          ),
        ],
      ),
    );
  }
}

/// M3E の connected button group。外側の角は丸く、向かい合う角は小さい。押している間はそのボタンの角がばねで変わる。
class _ConnectedButtons extends StatelessWidget {
  const _ConnectedButtons({required this.onApprove, required this.onReject});

  final VoidCallback? onApprove;
  final VoidCallback? onReject;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: '提案の扱い',
    child: Row(
      spacing: 3,
      children: [
        Expanded(
          child: _GroupButton(
            leading: true,
            onPressed: onApprove,
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 8,
              children: [
                Icon(AppIcons.check, size: 20),
                Flexible(child: Text('適用する', overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
        ),
        SizedBox(
          width: 104,
          child: _GroupButton(leading: false, onPressed: onReject, child: const Text('取り消す', maxLines: 1)),
        ),
      ],
    ),
  );
}

class _GroupButton extends StatefulWidget {
  const _GroupButton({required this.leading, required this.onPressed, required this.child});

  /// 左端（塗り）か、右端（tonal）か。
  final bool leading;
  final VoidCallback? onPressed;
  final Widget child;

  @override
  State<_GroupButton> createState() => _GroupButtonState();
}

class _GroupButtonState extends State<_GroupButton> {
  bool _pressed = false;

  void _press(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final spring = SpringMotion.fastSpatial;
    final pressed = _pressed && widget.onPressed != null;
    return Listener(
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: pressed ? 1.0 : 0.0),
        duration: spring.durationOf(context),
        curve: spring.curve,
        builder: (context, t, child) {
          // 押すと外側の角は締まり、内側の角は丸くなる
          final outer = Radius.circular(28 - 8 * t), inner = Radius.circular(10 + 10 * t);
          final left = widget.leading ? outer : inner, right = widget.leading ? inner : outer;
          final scheme = Theme.of(context).colorScheme;
          final style = ButtonStyle(
            // 明るいテーマは secondaryContainer が帯の面と同じ色になるので、一段濃くする
            backgroundColor: !widget.leading && scheme.brightness == Brightness.light
                ? WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.disabled) ? null : scheme.surfaceContainerHighest,
                  )
                : null,
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(
                borderRadius: BorderRadius.horizontal(left: left, right: right),
              ),
            ),
            fixedSize: const WidgetStatePropertyAll(Size.fromHeight(56)),
            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
            textStyle: WidgetStatePropertyAll(
              Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: widget.leading ? 16 : 14),
            ),
            visualDensity: VisualDensity.standard,
            // 形はこちらのばねで動かすので、ボタン側の補間は切る
            animationDuration: Duration.zero,
          );
          return widget.leading
              ? FilledButton(style: style, onPressed: widget.onPressed, child: child!)
              : FilledButton.tonal(style: style, onPressed: widget.onPressed, child: child!);
        },
        child: widget.child,
      ),
    );
  }
}

/// たたんだ承認のカード（別の画面・配列図に重ねられないもの）。
class ApprovalCard extends StatelessWidget {
  const ApprovalCard({
    super.key,
    required this.pending,
    required this.others,
    required this.onExpand,
    required this.onDetails,
    required this.onReject,
  });

  final Pending pending;
  final int others;

  /// キーマップ画面で広げる。配列図に重ねられないものは `null`。
  final VoidCallback? onExpand;
  final VoidCallback onDetails;
  final Future<void> Function() onReject;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(borderRadius: AppShapes.extraLarge),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Row(
              children: [
                const _Dot(),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '承認待ち・${switch (pending.macro?.kind) {
                      null => '${pending.changedCount} キー',
                      MacroReviewKind.save => 'マクロの保存',
                      MacroReviewKind.delete => 'マクロの削除',
                      _ => 'マクロの実行',
                    }}${others > 0 ? '（ほか $others 件）' : ''}',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            Text(
              pending.summary,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (onExpand != null)
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: onExpand,
                icon: const Icon(AppIcons.expand),
                label: const Text('広げて確かめる'),
              )
            else
              _Actions(
                key: ValueKey(pending.id),
                builder: (run, busy) => Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                        onPressed: onDetails,
                        child: const Text('詳細を見る'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      style: _outlined(context),
                      onPressed: busy ? null : () => run(onReject),
                      child: const Text('取り消す'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 「どう変わるか」: 変わるキーを、今の値 → 提案の値で並べる。
class ProposalChanges extends StatelessWidget {
  const ProposalChanges({super.key, required this.item, required this.table});

  final PendingItem item;
  final KeycodeTable table;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = AgentColors.of(theme.brightness).accent;
    final p = item.pending;
    final layers = ({for (final c in p.changes) c.layer}.toList()..sort());

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'どう変わるか',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 20, 28, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            Row(
              spacing: 16,
              children: [
                Text(
                  '${p.changedCount}',
                  key: const ValueKey('proposal-count'),
                  style: theme.textTheme.displayMedium?.copyWith(fontSize: 48, height: 1, color: accent),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        'キーの変更',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(fontSize: 18),
                      ),
                    ],
                  ),
                ),
                _Remaining(item: item),
              ],
            ),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    if (p.findings.isNotEmpty)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final f in p.findings)
                            Text(
                              '${f.blocking ? 'ブロック' : '警告'} [${f.guard}] ${f.message}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: f.blocking ? scheme.error : scheme.onSurface,
                              ),
                            ),
                        ],
                      ),
                    LayoutBuilder(
                      builder: (context, box) {
                        final columns = box.maxWidth >= 560 ? 2 : 1;
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 12,
                          children: [
                            for (var col = 0; col < columns; col++)
                              Expanded(
                                child: _ChangeGroup(
                                  proposalId: p.id,
                                  changes: [for (var i = col; i < p.changes.length; i += columns) p.changes[i]],
                                  table: table,
                                  showLayer: layers.length > 1,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 1 列ぶんの変更。行をまとめて 1 かたまりに見せる（端の角は大きく、行の間の角は小さく）。
class _ChangeGroup extends StatelessWidget {
  const _ChangeGroup({required this.proposalId, required this.changes, required this.table, required this.showLayer});

  final String proposalId;
  final List<KeyDiff> changes;
  final KeycodeTable table;
  final bool showLayer;

  @override
  Widget build(BuildContext context) {
    const outer = Radius.circular(20), inner = Radius.circular(6);
    return Column(
      spacing: 3,
      children: [
        for (final (i, c) in changes.indexed)
          _ChangeRow(
            key: ValueKey('change-${c.layer}-${c.row}-${c.col}'),
            proposalId: proposalId,
            change: c,
            table: table,
            showLayer: showLayer,
            borderRadius: BorderRadius.vertical(
              top: i == 0 ? outer : inner,
              bottom: i == changes.length - 1 ? outer : inner,
            ),
          ),
      ],
    );
  }
}

/// 1 件の変更。押すと配列図がそのレイヤーに移り、対象のキーを塗る。
class _ChangeRow extends ConsumerWidget {
  const _ChangeRow({
    super.key,
    required this.proposalId,
    required this.change,
    required this.table,
    required this.showLayer,
    required this.borderRadius,
  });

  final String proposalId;
  final KeyDiff change;
  final KeycodeTable table;
  final bool showLayer;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = AgentColors.of(theme.brightness).accent;

    Widget chip(int code, double width, {bool proposed = false}) {
      final label = table.describe(code).text;
      return Container(
        width: width,
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(proposed ? 20 : 10),
          border: proposed ? Border.all(color: accent, width: 2) : null,
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label.isEmpty ? 'なし' : label,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelMedium?.copyWith(color: proposed ? accent : scheme.onSurface),
            ),
          ),
        ),
      );
    }

    final focus = (id: proposalId, layer: change.layer, row: change.row, col: change.col);
    // 別のレイヤーを見ている間は、配列図と同じく印を出さない
    final selected =
        ref.watch(proposalFocusProvider) == focus &&
        ref.watch(keymapControllerProvider.select((s) => s.layer)) == change.layer;

    void show() {
      ref.read(keymapControllerProvider.notifier).selectLayer(change.layer);
      ref.read(proposalFocusProvider.notifier).show(focus);
    }

    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        child: SpringColor(
          color: accent.withValues(alpha: selected ? 1 : 0),
          motion: SpringMotion.fastEffects,
          builder: (context, line) => Container(
            constraints: const BoxConstraints(minHeight: 60),
            decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: borderRadius),
            // 枠は前面に描いて、行の寸法を変えない
            foregroundDecoration: BoxDecoration(
              border: Border.all(color: line, width: 2),
              borderRadius: borderRadius,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: borderRadius,
                mouseCursor: SystemMouseCursors.click,
                onTap: show,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Row(
                    spacing: 12,
                    children: [
                      chip(change.before, 60),
                      Icon(AppIcons.arrowRight, size: 20, color: scheme.onSurfaceVariant, semanticLabel: 'から'),
                      chip(change.after, 96, proposed: true),
                      Expanded(
                        child: Text(
                          '${showLayer ? 'レイヤー ${change.layer}・' : ''}${table.qmkName(change.after)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(fontSize: 13, height: 1.5),
                        ),
                      ),
                    ],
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

/// 承認の期限までの残り。
class _Remaining extends StatefulWidget {
  const _Remaining({required this.item});
  final PendingItem item;

  @override
  State<_Remaining> createState() => _RemainingState();
}

class _RemainingState extends State<_Remaining> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final secs = widget.item.remainingSecs(DateTime.now());
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: ShapeDecoration(color: scheme.surfaceContainerHighest, shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Icon(AppIcons.clock, size: 16, color: scheme.onSurface),
          Text('期限まで ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}', style: theme.textTheme.labelMedium),
        ],
      ),
    );
  }
}
