import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kanban/ui/card/attachment_copy.dart';

/// 附件图片复制到剪贴板之前的格式整理。
///
/// Windows 上剪贴板组件交给 GDI+ 读图，GDI+ 不认 WebP——用户刚问过 webp
/// 的事，网上下载的图很多就是 webp。不转的话，右键「复制」会悄无声息地失败。
void main() {
  img.Image sample() {
    final image = img.Image(width: 40, height: 30);
    img.fill(image, color: img.ColorRgb8(30, 120, 200));
    return image;
  }

  test('剪贴板认得的格式，原样交出去', () {
    for (final (mime, bytes) in [
      ('image/png', img.encodePng(sample())),
      ('image/jpeg', img.encodeJpg(sample())),
      ('image/gif', img.encodeGif(sample())),
    ]) {
      final input = Uint8List.fromList(bytes);
      expect(clipboardReadyImage(input, mime), same(input), reason: mime);
    }
  });

  test('WebP 转成 PNG，尺寸不变', () {
    final webp = Uint8List.fromList(img.encodeWebP(sample()));

    final out = clipboardReadyImage(webp, 'image/webp');

    expect(out, isNotNull);
    final decoded = img.decodePng(out!);
    expect(decoded, isNotNull, reason: '得是一张真的 PNG');
    expect(decoded!.width, 40);
    expect(decoded.height, 30);
  });

  test('解不开的返回 null，不硬塞一堆乱码到剪贴板', () {
    final junk = Uint8List.fromList(List.filled(100, 3));
    expect(clipboardReadyImage(junk, 'image/webp'), isNull);
  });
}
