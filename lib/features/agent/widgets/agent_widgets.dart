import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/agent_scope.dart';
import '../../../app/app_icons.dart';
import '../../../app/motion.dart';
import '../../../features/keymap/keymap_history.dart';
import '../agent_controller.dart';

/// タイトルバーの承認待ち件数。押すと承認ダイアログを開く。0 件のときは何も出さない。
class PendingCountChip extends StatelessWidget {
  const PendingCountChip({super.key, required this.count, required this.onPressed});
  final int count;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (count == 0) return const SizedBox.shrink();
    final c = AgentColors.of(Theme.of(context).colorScheme.brightness);
    return Tooltip(
      message: 'AI の変更の承認待ち。押して確認します',
      child: Material(
        color: c.accent,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.agentFilled, size: 16, color: c.onAccent),
                const SizedBox(width: 6),
                Text(
                  '承認待ち $count',
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: c.onAccent, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// バナーの置き場所。出るとき・消えるときに高さと透明度を動かして、下の画面が急にずれないようにする。
/// 消える間は直前の内容のまま、押せず、フォーカスも読み上げも受けない。
class AgentBannerSlot extends StatefulWidget {
  const AgentBannerSlot({super.key, required this.banner, required this.onUndo, required this.onDismiss});

  /// 出すもの。無ければ `null`。
  final AgentBanner? banner;
  final void Function(AgentBanner) onUndo;
  final VoidCallback onDismiss;

  @override
  State<AgentBannerSlot> createState() => _AgentBannerSlotState();
}

class _AgentBannerSlotState extends State<AgentBannerSlot> with TickerProviderStateMixin {
  late final AnimationController _height = AnimationController.unbounded(
    vsync: this,
    value: widget.banner == null ? 0 : 1,
  )..addListener(_onHeightTick);
  late final AnimationController _fade = AnimationController.unbounded(vsync: this, value: _height.value);

  /// 出している内容。消え切ったら捨てる。
  late AgentBanner? _shown = widget.banner;

  /// 高さが 0 まで縮んだら終わり。行き過ぎて戻る分で出直さないようにする。
  void _onHeightTick() {
    if (widget.banner != null || _shown == null || _height.value > 0.001) return;
    _shown = null;
    _fade.value = 0;
    _height.value = 0; // ばねを止める
  }

  @override
  void didUpdateWidget(AgentBannerSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    final visible = widget.banner != null;
    if (visible) _shown = widget.banner;
    if (visible == (oldWidget.banner != null)) return;
    final target = visible ? 1.0 : 0.0;
    springTo(context, _fade, target, motion: SpringMotion.defaultEffects);
    springTo(context, _height, target, motion: SpringMotion.defaultSpatial);
  }

  @override
  void dispose() {
    _height.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([_height, _fade]),
    builder: (context, _) {
      final banner = _shown;
      if (banner == null) return const SizedBox.shrink();
      final closing = widget.banner == null;
      return ClipRect(
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: math.max(0, _height.value),
          child: IgnorePointer(
            ignoring: closing,
            child: ExcludeFocus(
              excluding: closing,
              child: ExcludeSemantics(
                excluding: closing,
                child: Opacity(
                  opacity: _fade.value.clamp(0.0, 1.0),
                  child: AgentBannerBar(
                    banner: banner,
                    onUndo: () => widget.onUndo(banner),
                    onDismiss: widget.onDismiss,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 「AI が n 件変更」バナー。［元に戻す］と閉じる。
class AgentBannerBar extends StatelessWidget {
  const AgentBannerBar({super.key, required this.banner, required this.onUndo, required this.onDismiss});
  final AgentBanner banner;
  final VoidCallback onUndo;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = AgentColors.of(Theme.of(context).colorScheme.brightness);
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 16, 8),
      child: Material(
        color: c.accent,
        shape: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 4),
          child: Row(
            children: [
              Icon(AppIcons.agentFilled, size: 20, color: c.onAccent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'AI が ${banner.count} 件変更しました（${historySourceLabel(banner.source)}）',
                  style: text.titleSmall?.copyWith(color: c.onAccent),
                ),
              ),
              TextButton(
                onPressed: onUndo,
                style: TextButton.styleFrom(foregroundColor: c.onAccent),
                child: const Text('元に戻す'),
              ),
              IconButton(tooltip: '閉じる', onPressed: onDismiss, color: c.onAccent, icon: const Icon(AppIcons.close)),
            ],
          ),
        ),
      ),
    );
  }
}

/// AI が動いている間のアイコン。目は正面を向いたまま、波打つ外側だけが回る。
/// 「動きを減らす」設定では止めて、[AppIcons.agent] と同じ絵にする。
class AgentSpinner extends StatefulWidget {
  const AgentSpinner({super.key, required this.size, required this.color});

  final double size;
  final Color color;

  @override
  State<AgentSpinner> createState() => _AgentSpinnerState();
}

class _AgentSpinnerState extends State<AgentSpinner> with SingleTickerProviderStateMixin {
  // 周回する枠と同じ速さで回す
  late final AnimationController _controller = AnimationController(vsync: this, duration: AgentScope.orbitPeriod);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller
        ..stop()
        ..value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      RotationTransition(
        turns: _controller,
        child: Icon(AppIcons.agentRing, size: widget.size, color: widget.color),
      ),
      Icon(AppIcons.agentFace, size: widget.size, color: widget.color),
    ],
  );
}
