import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 一个色板项在某个主题下的两个值。
///
/// [surface] 是卡片底色，大面积铺开，必须够浅/够深不抢眼；
/// [accent] 是同一色相的饱和版，用在标签色点这类小面积高辨识的地方。
@immutable
class SwatchTones {
  final Color surface;
  final Color accent;

  const SwatchTones(this.surface, this.accent);
}

/// 色板中的一色。
///
/// 卡片底色和标签色共用同一套色板，视觉才统一。每色在浅色和深色主题下
/// **各有一组值**，不是把浅色值调暗了事——直接调暗会让文字对比度掉到
/// 不可读，深色那组是单独定的。
@immutable
class Swatch {
  /// 存进数据库的标识。存 key 而不是十六进制值，以后换色板不用迁移数据。
  final String key;
  final String label;
  final SwatchTones light;
  final SwatchTones dark;

  const Swatch(this.key, this.label, this.light, this.dark);

  SwatchTones tones(Brightness b) => b == Brightness.dark ? dark : light;
}

/// 色板 B「明快」。见设计文档 §7.2。
///
/// 12 色 + 无色，不提供任意取色器——个人取色十有八九会把画布搞得很花，
/// 预设色板能保证怎么点都好看。
const List<Swatch> kSwatches = [
  Swatch('red', '红',
      SwatchTones(Color(0xFFFFE0DC), Color(0xFFD93A2B)),
      SwatchTones(Color(0xFF4A2320), Color(0xFFFF9C90))),
  Swatch('orange', '橙',
      SwatchTones(Color(0xFFFFE7CE), Color(0xFFE07A00)),
      SwatchTones(Color(0xFF45301A), Color(0xFFFFB74D))),
  Swatch('yellow', '黄',
      SwatchTones(Color(0xFFFFF3C9), Color(0xFFB99000)),
      SwatchTones(Color(0xFF403716), Color(0xFFF0C93B))),
  Swatch('lime', '柠',
      SwatchTones(Color(0xFFECF7C6), Color(0xFF78A600)),
      SwatchTones(Color(0xFF2E3818), Color(0xFFC3E256))),
  Swatch('green', '绿',
      SwatchTones(Color(0xFFD6F2DD), Color(0xFF1F9D51)),
      SwatchTones(Color(0xFF1D3527), Color(0xFF6EDB99))),
  Swatch('teal', '青',
      SwatchTones(Color(0xFFCFF0EF), Color(0xFF009490)),
      SwatchTones(Color(0xFF143331), Color(0xFF4FD6CE))),
  Swatch('blue', '蓝',
      SwatchTones(Color(0xFFD8E8FD), Color(0xFF1B72D0)),
      SwatchTones(Color(0xFF182B42), Color(0xFF82BAF7))),
  Swatch('indigo', '靛',
      SwatchTones(Color(0xFFDFE0FC), Color(0xFF4A4FD0)),
      SwatchTones(Color(0xFF24254A), Color(0xFFA9ACF9))),
  Swatch('purple', '紫',
      SwatchTones(Color(0xFFEDDDFB), Color(0xFF8A3FC4)),
      SwatchTones(Color(0xFF33214A), Color(0xFFCB9BF0))),
  Swatch('pink', '粉',
      SwatchTones(Color(0xFFFDDCEA), Color(0xFFCE3A7E)),
      SwatchTones(Color(0xFF43202F), Color(0xFFF893BE))),
  Swatch('brown', '棕',
      SwatchTones(Color(0xFFEFE2D4), Color(0xFF8D6134)),
      SwatchTones(Color(0xFF38291B), Color(0xFFD2A776))),
  Swatch('gray', '灰',
      SwatchTones(Color(0xFFE6E8EA), Color(0xFF5F676D)),
      SwatchTones(Color(0xFF262A2D), Color(0xFFA8B0B6))),
];

final Map<String, Swatch> kSwatchByKey = {
  for (final s in kSwatches) s.key: s,
};

// ---------------------------------------------------------------------------
// 自定义色相（只给标签用）
//
// 标签多了以后 12 色不够分。用户要「给个色圈自己挑」，但完全自由取色会
// 出事：挑到太浅或太深的颜色，标签上的字就看不清了，深色模式还得另配
// 一套。所以只让用户挑**色相**，明暗和鲜艳度由这里定死。
//
// 定死的方式是 OKLCH——它的「亮度」是按人眼感受算的，同一个亮度换任何
// 色相，看起来一样亮。HSL 做不到：同样 50% 亮度的黄色和蓝色，人眼看
// 差得很远。
//
// 取值是拿那 12 个预设色量出来再定的：浅色主题下预设色对白底的对比度
// 最低只有 2.9（黄、柠、橙），这里定在 L=0.55，360 个色相全部 ≥4.5，
// 比一半以上的预设色都清楚。深色主题 L=0.80，全部 ≥7.6。
// ---------------------------------------------------------------------------

/// 自定义色相的 key：`hue:215`。和预设色的 key 存在同一个字段里。
///
/// 老版本客户端认不出这种 key，会把它显示成灰色——不出错，只是颜色不对，
/// 升级就好了。
const kHuePrefix = 'hue:';

String hueKey(int hue) => '$kHuePrefix${hue % 360}';

/// 从 key 里读出色相；不是自定义色相就是 null。
int? hueOf(String? key) {
  if (key == null || !key.startsWith(kHuePrefix)) return null;
  final hue = int.tryParse(key.substring(kHuePrefix.length));
  if (hue == null || hue < 0 || hue >= 360) return null;
  return hue;
}

final Map<(int, Brightness), SwatchTones> _hueCache = {};

/// 一个色相在某个主题下的颜色。
SwatchTones hueTones(int hue, Brightness brightness) =>
    _hueCache.putIfAbsent((hue, brightness), () {
      final dark = brightness == Brightness.dark;
      return SwatchTones(
        // 标签用不到 surface，但给齐了，别处误用也不至于出一片怪色。
        _oklch(dark ? 0.27 : 0.94, 0.04, hue.toDouble()),
        _oklch(dark ? 0.80 : 0.55, dark ? 0.12 : 0.16, hue.toDouble()),
      );
    });

/// 按 key 取颜色，预设色和自定义色相都认。认不出就是 null。
SwatchTones? tonesForKey(String? key, Brightness brightness) {
  if (key == null) return null;
  final preset = kSwatchByKey[key];
  if (preset != null) return preset.tones(brightness);
  final hue = hueOf(key);
  if (hue != null) return hueTones(hue, brightness);
  return null;
}

/// OKLCH → sRGB。鲜艳度超出 sRGB 能显示的范围时，往下收到刚好能显示。
///
/// 收鲜艳度而不是硬截 RGB：硬截会把色相也带偏（比如蓝色截着截着发紫），
/// 收鲜艳度只是让颜色稍微灰一点，色相和亮度都保住。
Color _oklch(double l, double c, double h) {
  var rgb = _oklchToLinearRgb(l, c, h);
  if (!_inGamut(rgb)) {
    var lo = 0.0, hi = c;
    for (var i = 0; i < 24; i++) {
      final mid = (lo + hi) / 2;
      if (_inGamut(_oklchToLinearRgb(l, mid, h))) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    rgb = _oklchToLinearRgb(l, lo, h);
  }
  int channel(double v) {
    final x = v.clamp(0.0, 1.0);
    final s = x <= 0.0031308 ? 12.92 * x : 1.055 * math.pow(x, 1 / 2.4) - 0.055;
    return (s * 255).round().clamp(0, 255);
  }

  return Color.fromARGB(255, channel(rgb.$1), channel(rgb.$2), channel(rgb.$3));
}

(double, double, double) _oklchToLinearRgb(double l, double c, double h) {
  final rad = h * math.pi / 180;
  final a = c * math.cos(rad);
  final b = c * math.sin(rad);
  final l_ = math.pow(l + 0.3963377774 * a + 0.2158037573 * b, 3).toDouble();
  final m_ = math.pow(l - 0.1055613458 * a - 0.0638541728 * b, 3).toDouble();
  final s_ = math.pow(l - 0.0894841775 * a - 1.2914855480 * b, 3).toDouble();
  return (
    4.0767416621 * l_ - 3.3077115913 * m_ + 0.2309699292 * s_,
    -1.2684380046 * l_ + 2.6097574011 * m_ - 0.3413193965 * s_,
    -0.0041960863 * l_ - 0.7034186147 * m_ + 1.7076147010 * s_,
  );
}

bool _inGamut((double, double, double) rgb) {
  const eps = 1e-6;
  return rgb.$1 >= -eps &&
      rgb.$1 <= 1 + eps &&
      rgb.$2 >= -eps &&
      rgb.$2 <= 1 + eps &&
      rgb.$3 >= -eps &&
      rgb.$3 <= 1 + eps;
}

/// 界面主色。只用在按钮、选中态、状态指示器上，不参与卡片配色。
const Color kBrandColor = Color(0xFF4A4FD0);

/// 无色卡片的底色。
const SwatchTones kPlainCard = SwatchTones(Color(0xFFFFFFFF), Color(0xFF9C978E));
const Color kPlainCardDark = Color(0xFF26262A);
