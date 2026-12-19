import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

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
/// stipple の `StThemeData.agentAccent` / `onAgentAccent` / `asAgent()` と同じ考え方。stipple に
/// 乗り換えるときは、[asAgent] と [AgentScope] をそれに置き換えればよい（API を `active` / `label` /
/// `child` に揃えてある）。
class AgentColors {
  const AgentColors({required this.accent, required this.onAccent});

  /// AI が操作している区間のアクセント。
  final Color accent;

  /// [accent] の上の文字。
  final Color onAccent;

  static const light = AgentColors(accent: Color(0xFF6247AA), onAccent: Color(0xFFFFFFFF));
  static const dark = AgentColors(accent: Color(0xFFBFB1FF), onAccent: Color(0xFF242625));

  static AgentColors of(Brightness b) => b == Brightness.light ? light : dark;
}

/// WCAG 2.x のコントラスト比（1〜21）。
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/// AI が操作している区間用のテーマにする（`StThemeData.asAgent()` 相当）。
///
/// アクセント（`primary` / `onPrimary`）だけを差し替える。エラーの赤は変えない。
/// **2 回かけても結果は同じ**（入れ子にしても壊れない）。
ThemeData asAgent(ThemeData theme) {
  final c = AgentColors.of(theme.colorScheme.brightness);
  final s = theme.colorScheme;
  if (s.primary == c.accent && s.onPrimary == c.onAccent) return theme;
  return theme.copyWith(
    colorScheme: s.copyWith(primary: c.accent, onPrimary: c.onAccent),
  );
}

/// AI が操作している区間を示す（`StAgentScope` 相当）。
///
/// [active] が true の間、子孫のテーマを [asAgent] で上書きし、色以外の合図として点線の枠をコマ送りで流し
/// （120ms ごとに 1 コマ、3 コマで 1 周）、等幅の [label] を出す。
///
/// - **[active] を切り替えてもウィジェットの木の形と大きさは変わらない**（余白は常に取る）ので、子の State は保たれる
/// - 色はすぐ切り替える（補間しない）
/// - 「動きを減らす」設定（`MediaQuery.disableAnimations`）のときは点線を止めて表示する
class AgentScope extends StatefulWidget {
  const AgentScope({
    super.key,
    required this.active,
    required this.child,
    this.label = 'AGENT',
    this.padding = const EdgeInsets.all(12),
    this.labelOverlap = true,
    this.fill = false,
  });

  final bool active;
  final Widget child;

  /// 枠に添える等幅のラベル。
  final String label;

  /// 枠と子のあいだの余白。[active] に関係なく常に取る。
  final EdgeInsetsGeometry padding;

  /// ラベルを枠の上辺にまたがせる。ウィンドウ全体のように外側に余白が無いときは false（枠の内側に出す）。
  final bool labelOverlap;

  /// 背景を塗る（ウィンドウ全体用）。[active] なら背景をアクセントで薄く染める。
  final bool fill;

  /// 点線が 1 コマ進む間隔。
  static const frame = Duration(milliseconds: 120);

  /// 1 周のコマ数。
  static const frames = 3;

  @override
  State<AgentScope> createState() => _AgentScopeState();
}

class _AgentScopeState extends State<AgentScope> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AgentScope.frame * AgentScope.frames,
  );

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
    final accent = theme.colorScheme.primary;
    // 木の形は active に関係なく同じ（Theme → ColoredBox → Stack → CustomPaint → Padding → child）
    return Theme(
      data: theme,
      child: Builder(
        builder: (context) {
          final bg = Theme.of(context).scaffoldBackgroundColor;
          return ColoredBox(
            color: widget.fill
                ? (widget.active ? Color.alphaBlend(accent.withValues(alpha: 0.07), bg) : bg)
                : const Color(0x00000000),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                CustomPaint(
                  foregroundPainter: widget.active ? _MarchingDotsPainter(animation: _controller, color: accent) : null,
                  child: Padding(padding: widget.padding, child: widget.child),
                ),
                if (widget.active)
                  Positioned(
                    top: 0,
                    left: 16,
                    child: FractionalTranslation(
                      translation: Offset(0, widget.labelOverlap ? -0.5 : 0),
                      child: ColoredBox(
                        color: accent,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          child: Text(
                            widget.label,
                            style: TextStyle(
                              color: theme.colorScheme.onPrimary,
                              fontFamily: 'monospace',
                              fontFamilyFallback: const ['DejaVu Sans Mono', 'Noto Sans Mono'],
                              fontSize: 10,
                              height: 1.2,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 外周に点線を描き、コマ単位で（補間せず）流す。3 つのうち 1 つを空け、その位置が 1 コマごとに進む。
class _MarchingDotsPainter extends CustomPainter {
  _MarchingDotsPainter({required this.animation, required this.color}) : super(repaint: animation);

  final Animation<double> animation;
  final Color color;

  static const _dot = 3.0;
  static const _spacing = 8.0;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(_dot / 2);
    final w = rect.width, h = rect.height;
    final length = 2 * (w + h);
    if (w <= 0 || h <= 0) return;
    final count = (length / _spacing).floor();
    if (count == 0) return;
    final step = length / count;
    final phase = (animation.value * AgentScope.frames).floor() % AgentScope.frames;

    final points = <double>[];
    for (var i = 0; i < count; i++) {
      if ((i + AgentScope.frames - phase) % AgentScope.frames == 0) continue;
      var t = i * step;
      double x, y;
      if (t < w) {
        x = t;
        y = 0;
      } else if ((t -= w) < h) {
        x = w;
        y = t;
      } else if ((t -= h) < w) {
        x = w - t;
        y = h;
      } else {
        t -= w;
        x = 0;
        y = h - t;
      }
      points.addAll([rect.left + x, rect.top + y]);
    }
    canvas.drawRawPoints(
      ui.PointMode.points,
      Float32List.fromList(points),
      Paint()
        ..color = color
        ..strokeWidth = _dot
        ..strokeCap = StrokeCap.square,
    );
  }

  @override
  bool shouldRepaint(_MarchingDotsPainter old) => old.animation != animation || old.color != color;
}
