import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/palette.dart';

/// 色相环：在环上点或拖，挑一个色相。
///
/// 环上画的**就是挑出来以后标签真正的颜色**（明暗已经按当前主题配好），
/// 不是那种饱和到刺眼的彩虹。挑什么看到什么，不会出现「环上明明很亮，
/// 用上去发灰」的落差。
class HueRing extends StatelessWidget {
  final int hue;
  final ValueChanged<int> onChanged;
  final double size;

  const HueRing({
    super.key,
    required this.hue,
    required this.onChanged,
    this.size = 168,
  });

  static const double _thickness = 22;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    void pick(Offset p) => onChanged(hueAt(p, size));

    return GestureDetector(
      onPanDown: (d) => pick(d.localPosition),
      onPanUpdate: (d) => pick(d.localPosition),
      child: CustomPaint(
        size: Size.square(size),
        painter: _HueRingPainter(hue, brightness, _thickness),
      ),
    );
  }

  /// 点在 [p] 上对应哪个色相。
  ///
  /// 角度从三点钟方向开始、顺时针增加——和画环用的 SweepGradient 是
  /// 同一个起点和方向，点哪儿就是哪儿的颜色。
  @visibleForTesting
  static int hueAt(Offset p, double size) {
    final center = size / 2;
    final degrees = math.atan2(p.dy - center, p.dx - center) * 180 / math.pi;
    return ((degrees.round() % 360) + 360) % 360;
  }
}

class _HueRingPainter extends CustomPainter {
  final int hue;
  final Brightness brightness;
  final double thickness;

  _HueRingPainter(this.hue, this.brightness, this.thickness);

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2 - thickness / 2;

    final colors = [
      for (var h = 0; h <= 360; h += 10) hueTones(h % 360, brightness).accent,
    ];
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness
        ..shader = SweepGradient(colors: colors).createShader(
          Rect.fromCircle(center: center, radius: radius),
        ),
    );

    // 把手：当前色相的位置，里面填当前颜色。
    final rad = hue * math.pi / 180;
    final knob = center + Offset(math.cos(rad), math.sin(rad)) * radius;
    canvas.drawCircle(
      knob,
      thickness / 2 + 4,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.25)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    canvas.drawCircle(knob, thickness / 2 + 3, Paint()..color = Colors.white);
    canvas.drawCircle(
      knob,
      thickness / 2 - 1,
      Paint()..color = hueTones(hue, brightness).accent,
    );
  }

  @override
  bool shouldRepaint(_HueRingPainter old) =>
      old.hue != hue || old.brightness != brightness;
}
