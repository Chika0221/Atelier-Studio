import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

/// Material 3 Expressive のモーション（spring）を、暗黙アニメーション（`AnimatedContainer` など）で
/// 使える「Curve と所要時間」の組にしたもの。
///
/// ばねの値そのものは `material_ui` の [Springs]（M3E の spring トークン、expressive スキーム）を使う。
/// - spatial（位置・大きさ・角丸が動くもの）: 少し弾む
/// - effects（色・不透明度）: 弾まない
class SpringMotion {
  SpringMotion._(this.spring) {
    duration = _settleTime();
    curve = _SpringCurve(spring, duration);
  }

  /// ばねが落ち着いたとみなす誤差。
  static const _tolerance = Tolerance(distance: 0.002, velocity: 0.02);

  final SpringDescription spring;
  late final Duration duration;
  late final Curve curve;

  /// 暗黙アニメーションに渡す長さ。「動きを減らす」設定では即時にする。
  Duration durationOf(BuildContext context) => MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

  /// ばねが落ち着くまでの時間（暗黙アニメーションの長さにする）。
  Duration _settleTime() {
    final sim = SpringSimulation(spring, 0, 1, 0, tolerance: _tolerance);
    var t = 0.0;
    while (!sim.isDone(t) && t < 3) {
      t += 1 / 120;
    }
    return Duration(microseconds: (t * 1e6).round());
  }

  static final fastSpatial = SpringMotion._(Springs.expressiveFastSpatial);
  static final defaultSpatial = SpringMotion._(Springs.expressiveDefaultSpatial);
  static final slowSpatial = SpringMotion._(Springs.expressiveSlowSpatial);
  static final fastEffects = SpringMotion._(Springs.expressiveFastEffects);
  static final defaultEffects = SpringMotion._(Springs.expressiveDefaultEffects);
  static final slowEffects = SpringMotion._(Springs.expressiveSlowEffects);
}

/// [controller]（`AnimationController.unbounded`）を [motion] のばねで [target] へ動かす。
/// 途中で目標が変わったら、今の値と速度から続ける。「動きを減らす」設定では即時にする。
/// [onDone] は着いたときに呼ぶ（途中で中断されたら呼ばない）。
void springTo(
  BuildContext context,
  AnimationController controller,
  double target, {
  required SpringMotion motion,
  VoidCallback? onDone,
}) {
  if (MediaQuery.disableAnimationsOf(context)) {
    controller.value = target;
    onDone?.call();
    return;
  }
  final simulation = SpringSimulation(
    motion.spring,
    controller.value,
    target,
    controller.velocity,
    tolerance: SpringMotion._tolerance,
  );
  // 中断されたときは then は呼ばれない
  controller.animateWith(simulation).then((_) {
    controller.value = target;
    onDone?.call();
  });
}

/// [target] をばねで追いかける値。`TweenAnimationBuilder` と違って、途中で目標が変わっても速度が切れない。
/// ばねは行き過ぎるので、大きさや不透明度に使う側で範囲に収める。
class SpringValue extends StatefulWidget {
  const SpringValue({super.key, required this.target, required this.motion, required this.builder});

  final double target;
  final SpringMotion motion;
  final Widget Function(BuildContext context, double value) builder;

  @override
  State<SpringValue> createState() => _SpringValueState();
}

class _SpringValueState extends State<SpringValue> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(vsync: this, value: widget.target);

  @override
  void didUpdateWidget(SpringValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.target != oldWidget.target) springTo(context, _controller, widget.target, motion: widget.motion);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AnimatedBuilder(animation: _controller, builder: (context, _) => widget.builder(context, _controller.value));
}

/// [color] へ effects のばねで移る色（弾まない）。形や大きさのばねと分けて動かすときに使う。
class SpringColor extends StatelessWidget {
  const SpringColor({super.key, required this.color, required this.motion, required this.builder});

  final Color color;
  final SpringMotion motion;
  final Widget Function(BuildContext context, Color color) builder;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<Color?>(
    tween: ColorTween(end: color),
    duration: motion.durationOf(context),
    curve: motion.curve,
    builder: (context, value, _) => builder(context, value ?? color),
  );
}

class _SpringCurve extends Curve {
  _SpringCurve(this.spring, Duration duration) : _seconds = duration.inMicroseconds / 1e6;

  final SpringDescription spring;
  final double _seconds;
  late final SpringSimulation _sim = SpringSimulation(spring, 0, 1, 0);

  @override
  double transformInternal(double t) => _sim.x(t * _seconds);
}
