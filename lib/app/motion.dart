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

  final SpringDescription spring;
  late final Duration duration;
  late final Curve curve;

  /// ばねが落ち着くまでの時間（暗黙アニメーションの長さにする）。
  Duration _settleTime() {
    final sim = SpringSimulation(spring, 0, 1, 0, tolerance: const Tolerance(distance: 0.002, velocity: 0.02));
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

class _SpringCurve extends Curve {
  _SpringCurve(this.spring, Duration duration) : _seconds = duration.inMicroseconds / 1e6;

  final SpringDescription spring;
  final double _seconds;
  late final SpringSimulation _sim = SpringSimulation(spring, 0, 1, 0);

  @override
  double transformInternal(double t) => _sim.x(t * _seconds);
}
