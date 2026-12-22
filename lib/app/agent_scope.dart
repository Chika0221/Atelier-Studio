import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// AI が操作しているときのアクセント色（`agentAccent`）。
///
/// 今のアクセント（detent の黄 `#D1D856`、OKLCH で L 0.852 / C 0.152 / h 112°）の**補色**
/// （色相を 180° 回した h 292°、紫）。明暗それぞれで、背景に対する比と、上に載せる文字の比を
/// WCAG の基準（文字 4.5:1、UI 部品 3:1）以上にするよう、明るさ（L）だけ変えた。
///
/// | 組み合わせ | 比 |
/// |---|---|
/// | ライト `#6247AA` 上の白 | 7.00 |
/// | ライト `#6247AA` と surface `#F7FAF8` | 6.66 |
/// | ライト `#6247AA` と surfaceContainer `#F1F4F3` | 6.32 |
/// | ダーク `#BFB1FF` 上の `#242625` | 7.94 |
/// | ダーク `#BFB1FF` と surface `#111312` | 9.73 |
/// | ダーク `#BFB1FF` と surfaceContainer `#181A19` | 9.12 |
///
/// ラベルのチップなど、塗り面には紫の container 系（[container] / [onContainer]）を使う。
///
/// | 組み合わせ | 比 |
/// |---|---|
/// | ライト `#372169` 上の `#E5DFFF`（container） | 10.31 |
/// | ダーク `#E5DFFF` 上の `#3F3268`（container） | 8.74 |
class AgentColors {
  const AgentColors({
    required this.accent,
    required this.onAccent,
    required this.container,
    required this.onContainer,
  });

  /// AI が操作している区間のアクセント。
  final Color accent;

  /// [accent] の上の文字。
  final Color onAccent;

  /// ラベルなど塗り面用の淡い（ダークでは深い）紫。
  final Color container;

  /// [container] の上の文字・アイコン。
  final Color onContainer;

  static const light = AgentColors(
    accent: Color(0xFF6247AA),
    onAccent: Color(0xFFFFFFFF),
    container: Color(0xFFE5DFFF),
    onContainer: Color(0xFF372169),
  );
  static const dark = AgentColors(
    accent: Color(0xFFBFB1FF),
    onAccent: Color(0xFF242625),
    container: Color(0xFF3F3268),
    onContainer: Color(0xFFE5DFFF),
  );

  static AgentColors of(Brightness b) => b == Brightness.light ? light : dark;
}

/// WCAG 2.x のコントラスト比（1〜21）。
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/// AI が操作している区間用のテーマにする。
///
/// アクセント（`primary` / `onPrimary` / `primaryContainer` / `onPrimaryContainer`）だけを差し替える。
/// エラーの赤は変えない。**2 回かけても結果は同じ**（入れ子にしても壊れない）。
ThemeData asAgent(ThemeData theme) {
  final c = AgentColors.of(theme.colorScheme.brightness);
  final s = theme.colorScheme;
  if (s.primary == c.accent &&
      s.onPrimary == c.onAccent &&
      s.primaryContainer == c.container &&
      s.onPrimaryContainer == c.onContainer) {
    return theme;
  }
  return theme.copyWith(
    colorScheme: s.copyWith(
      primary: c.accent,
      onPrimary: c.onAccent,
      primaryContainer: c.container,
      onPrimaryContainer: c.onContainer,
    ),
  );
}

/// AI が操作している区間を示す。
///
/// [active] が true の間、子孫のテーマを [asAgent] で上書きし、子を囲む角丸の枠を出す。
/// 枠は薄い静止線で形を示し、その上をアクセント色の明るい区間（先頭がはっきりした尾を引く光）が
/// 一定速度で周回する（約 2.8 秒で 1 周）。左上には Stadium 形のラベルチップを添える。
///
/// - **[active] を切り替えてもウィジェットの木の形と大きさは変わらない**（余白は常に取る）ので、子の State は保たれる
/// - 枠・周回区間・ラベル・塗りは、[active] の切り替えで effects 系の spring で補間（フェード）する。消え切るまでは描画を続ける
/// - テーマの色そのものはすぐ切り替える（補間しない）
/// - 「動きを減らす」設定（`MediaQuery.disableAnimations`）のときは周回を止め、枠をアクセント色のフル不透明度で静止表示する
class AgentScope extends StatefulWidget {
  const AgentScope({
    super.key,
    required this.active,
    required this.child,
    this.label = 'AI が操作中',
    this.padding = const EdgeInsets.all(12),
    this.radius = const BorderRadius.all(Radius.circular(38)),
    this.labelOverlap = true,
    this.fill = false,
    this.frameBrightness,
  });

  final bool active;
  final Widget child;

  /// ラベルチップの文字。
  final String label;

  /// 枠と子のあいだの余白。[active] に関係なく常に取る。
  final EdgeInsetsGeometry padding;

  /// 枠の角丸半径。子の角丸に外側の [padding] 分を足した値が自然（既定は Card の
  /// `AppShapes.extraLargeIncreased`（32）+ 6）。ウィンドウ全体に使うときは小さめにする。
  final BorderRadius radius;

  /// ラベルを枠の上辺にまたがせる。ウィンドウ全体のように外側に余白が無いときは false（枠の内側に出す）。
  final bool labelOverlap;

  /// 背景を塗る（ウィンドウ全体用）。[active] なら背景をアクセントで薄く染める。
  final bool fill;

  /// 枠が乗る面の明暗。テーマと違う面（チャットパネルのフレーム）の上に描くときに指定する。
  final Brightness? frameBrightness;

  /// 周回区間が枠を 1 周する時間（等速）。
  static const orbitPeriod = Duration(milliseconds: 2800);

  /// 周回区間（コメット）の長さ。周長に対する割合。
  static const cometFraction = 0.3;

  /// コメットの尾を不透明度で段階的に下げるための分割数。
  static const cometSteps = 24;

  /// 静止ベース線の不透明度（周回中）。
  static const baseAlpha = 0.3;

  /// 枠線の太さ。
  static const strokeWidth = 2.5;

  @override
  State<AgentScope> createState() => _AgentScopeState();
}

class _AgentScopeState extends State<AgentScope> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AgentScope.orbitPeriod,
  );
  bool _animate = false;

  void _sync() {
    final run = widget.active && !MediaQuery.disableAnimationsOf(context);
    if (run && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!run && _controller.isAnimating) {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(AgentScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final theme = widget.active ? asAgent(base) : base;
    final colors = AgentColors.of(theme.colorScheme.brightness);
    final frameColors = AgentColors.of(widget.frameBrightness ?? theme.colorScheme.brightness);
    final motion = SpringMotion.defaultEffects;
    // 「動きを減らす」ときは回さない（フェード中の active=false でも回転はしない）
    _animate = !MediaQuery.disableAnimationsOf(context);
    // 木の形は active に関係なく同じ（Theme → Builder → TweenAnimationBuilder → ColoredBox → Stack → CustomPaint → Padding → child）
    return Theme(
      data: theme,
      child: Builder(
        builder: (context) {
          final bg = Theme.of(context).scaffoldBackgroundColor;
          final tinted = Color.alphaBlend(colors.accent.withValues(alpha: 0.07), bg);
          return TweenAnimationBuilder<double>(
            tween: Tween(end: widget.active ? 1.0 : 0.0),
            duration: motion.duration,
            curve: motion.curve,
            builder: (context, presence, _) {
              final p = presence.clamp(0.0, 1.0);
              return ColoredBox(
                color: widget.fill ? Color.lerp(bg, tinted, p)! : const Color(0x00000000),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    CustomPaint(
                      foregroundPainter: p > 0.001
                          ? _OrbitFramePainter(
                              orbit: _controller,
                              animate: _animate,
                              presence: p,
                              color: frameColors.accent,
                              radius: widget.radius,
                            )
                          : null,
                      child: Padding(padding: widget.padding, child: widget.child),
                    ),
                    if (p > 0.001)
                      Positioned(
                        top: 0,
                        left: 16,
                        child: FractionalTranslation(
                          translation: Offset(0, widget.labelOverlap ? -0.5 : 0),
                          child: Opacity(
                            opacity: p,
                            child: _AgentLabel(label: widget.label, colors: colors),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Stadium 形のラベルチップ（アイコン + 文字）。
class _AgentLabel extends StatelessWidget {
  const _AgentLabel({required this.label, required this.colors});

  final String label;
  final AgentColors colors;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: colors.onContainer,
      fontWeight: FontWeight.w700,
      decoration: TextDecoration.none,
    );
    return DecoratedBox(
      decoration: ShapeDecoration(color: colors.container, shape: const StadiumBorder()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.smart_toy_rounded, size: 16, color: colors.onContainer),
            const SizedBox(width: 6),
            Text(label, style: style),
          ],
        ),
      ),
    );
  }
}

/// 角丸の枠の周りを、アクセント色の明るい区間（コメット）が一定速度で周回する様子を描く。
///
/// 下には薄い静止ベース線を常に描く。コメットは先頭がはっきりしていて、尾に向かって不透明度が下がる。
/// [orbit]（0〜1）が 1 周の進み具合。[animate] が false のときは回転せず、ベース線をフル不透明度で描く。
/// 全体は [presence]（0〜1）でフェードする。
class _OrbitFramePainter extends CustomPainter {
  _OrbitFramePainter({
    required this.orbit,
    required this.animate,
    required this.presence,
    required this.color,
    required this.radius,
  }) : super(repaint: orbit);

  final Animation<double> orbit;
  final bool animate;
  final double presence;
  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    const w = AgentScope.strokeWidth;
    final rrect = radius.toRRect(Offset.zero & size).deflate(w / 2);
    final path = Path()..addRRect(rrect);

    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..color = color.withValues(alpha: (animate ? AgentScope.baseAlpha : 1.0) * presence);
    canvas.drawPath(path, base);
    if (!animate) return;

    // 周長に沿った距離で区間を切り出すので、角でも速度は均一になる
    for (final metric in path.computeMetrics()) {
      final len = metric.length;
      final head = orbit.value * len;
      final seg = len * AgentScope.cometFraction;
      const n = AgentScope.cometSteps;
      for (var i = 0; i < n; i++) {
        // i = 0 が先頭側。尾に向かって不透明度を下げる
        final end = head - seg * i / n;
        final start = head - seg * (i + 1) / n;
        final alpha = math.pow(1 - i / n, 1.5).toDouble() * presence;
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..color = color.withValues(alpha: alpha);
        _drawRange(canvas, metric, start, end, len, paint);
      }
    }
  }

  /// [start]〜[end]（周長を超えたり負になったりしてよい）を、周をまたぐ場合は 2 つに分けて描く。
  void _drawRange(Canvas canvas, ui.PathMetric m, double start, double end, double len, Paint paint) {
    if (start < 0) {
      canvas.drawPath(m.extractPath(start + len, len), paint);
      canvas.drawPath(m.extractPath(0, end), paint);
    } else {
      canvas.drawPath(m.extractPath(start, end), paint);
    }
  }

  @override
  bool shouldRepaint(_OrbitFramePainter old) =>
      old.orbit != orbit ||
      old.animate != animate ||
      old.presence != presence ||
      old.color != color ||
      old.radius != radius;
}
