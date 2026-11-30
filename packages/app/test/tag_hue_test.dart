import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanban/ui/tags/hue_ring.dart';
import 'package:kanban/ui/theme/palette.dart';

/// 标签的自定义色相。
///
/// 用户的需求是「标签颜色不够，给个色圈自己挑」。放开色相、锁住明暗，
/// 这组测试钉的就是「锁住」那一半：**不管挑哪个色相，字都看得清**。
void main() {
  /// WCAG 对比度。标签上的字用的就是 accent 色。
  double contrast(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
  }

  group('key', () {
    test('写出去、读回来', () {
      expect(hueKey(215), 'hue:215');
      expect(hueOf('hue:215'), 215);
    });

    test('超过一圈的折回来', () {
      expect(hueKey(360), 'hue:0');
      expect(hueKey(725), 'hue:5');
    });

    test('预设色和乱七八糟的东西都不算自定义色相', () {
      expect(hueOf('blue'), isNull);
      expect(hueOf(null), isNull);
      expect(hueOf('hue:'), isNull);
      expect(hueOf('hue:abc'), isNull);
      expect(hueOf('hue:400'), isNull, reason: '越界的不认，免得画出怪色');
    });

    test('预设色还是原来那个颜色，一点没变', () {
      // 加了自定义色相之后，已有标签的颜色不能有任何变化。
      expect(
        tonesForKey('blue', Brightness.light)!.accent,
        kSwatchByKey['blue']!.light.accent,
      );
    });

    test('认不出的 key 返回 null，由调用方退回灰色', () {
      expect(tonesForKey('不存在的颜色', Brightness.light), isNull);
    });
  });

  group('怎么挑都看得清', () {
    test('浅色主题：360 个色相，字对白底的对比度全都 ≥ 4.5', () {
      // 4.5 是正文字号的无障碍标准。现有预设色里黄、柠、橙只有 2.9 左右，
      // 自定义色相不能比它们还差。
      const white = Color(0xFFFFFFFF);
      for (var h = 0; h < 360; h++) {
        final accent = hueTones(h, Brightness.light).accent;
        expect(contrast(accent, white), greaterThanOrEqualTo(4.5),
            reason: '色相 $h');
      }
    });

    test('深色主题：360 个色相，字对深色卡片的对比度全都 ≥ 7', () {
      const darkCard = Color(0xFF26262A);
      for (var h = 0; h < 360; h++) {
        final accent = hueTones(h, Brightness.dark).accent;
        expect(contrast(accent, darkCard), greaterThanOrEqualTo(7),
            reason: '色相 $h');
      }
    });

    test('不同色相确实是不同的颜色', () {
      // 防一种悄悄坏掉的情况：换算写错了，算出来全是同一个灰。
      final colors = {
        for (var h = 0; h < 360; h += 30) hueTones(h, Brightness.light).accent,
      };
      expect(colors.length, 12);
    });
  });

  group('色相环', () {
    // 角度从三点钟方向开始、顺时针——和画环的渐变同一个起点和方向，
    // 点哪儿就是哪儿的颜色。
    const size = 168.0;
    const c = size / 2;

    test('右边是 0°', () => expect(HueRing.hueAt(const Offset(size, c), size), 0));
    test('下边是 90°', () => expect(HueRing.hueAt(const Offset(c, size), size), 90));
    test('左边是 180°', () => expect(HueRing.hueAt(const Offset(0, c), size), 180));
    test('上边是 270°', () => expect(HueRing.hueAt(const Offset(c, 0), size), 270));
  });
}
