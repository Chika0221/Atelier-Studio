import 'package:material_ui/material_ui.dart';

/// L 字の内側の角を面の色で埋めて、丸くへこんだ角にする（inverse radius）。
///
/// 右下が直角の角に当たる。[radius] 四方の外に [overlap] だけはみ出して描き、隣の面との継ぎ目を隠す。
/// このウィジェットの大きさは `radius + overlap` 四方にすること。
class InnerCornerPainter extends CustomPainter {
  const InnerCornerPainter({required this.radius, required this.color, this.overlap = 1});

  final double radius;
  final Color color;
  final double overlap;

  @override
  void paint(Canvas canvas, Size size) {
    final end = radius + overlap;
    final path = Path()
      ..moveTo(radius, 0)
      ..lineTo(end, 0)
      ..lineTo(end, end)
      ..lineTo(0, end)
      ..lineTo(0, radius)
      // 中心は左上。配列図の側へ弧を描く
      ..arcToPoint(Offset(radius, 0), radius: Radius.circular(radius), clockwise: false)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(InnerCornerPainter old) =>
      radius != old.radius || color != old.color || overlap != old.overlap;
}
