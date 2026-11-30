import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:pasteboard/pasteboard.dart';

import '../../data/database.dart';
import '../../providers.dart';

/// 系统剪贴板直接认得的图片格式。
///
/// Windows 上剪贴板组件是交给 GDI+ 去读图的，GDI+ 只认这几种——
/// **不认 WebP**。安卓那边虽然自己会转一道，但它用的系统解码器在老手机上
/// 也不一定认 WebP。所以不在这个名单里的，先转成 PNG 再放上去。
const _clipboardReady = {'image/png', 'image/jpeg', 'image/gif', 'image/bmp'};

/// 把附件的原始字节整理成剪贴板吃得下的样子。解不开就返回 null。
///
/// 转格式只是为了「能贴出去」，不改附件本身——附件里存的还是原文件。
/// 转成 PNG 而不是 JPEG：这是要贴到别处去的东西，无损最稳妥，
/// 剪贴板里本来也是一张位图，用什么格式交过去不影响对方收到的体积。
@visibleForTesting
Uint8List? clipboardReadyImage(Uint8List bytes, String mime) {
  if (_clipboardReady.contains(mime)) return bytes;
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    return img.encodePng(decoded);
  } on Object {
    return null;
  }
}

Uint8List? _convertInBackground((Uint8List, String) args) =>
    clipboardReadyImage(args.$1, args.$2);

/// 把一张附件图片复制到系统剪贴板，复制完在屏幕下方提示一句。
///
/// 用的是**原图**，不是缩略图：贴到聊天工具里的东西，对方要能看清。
/// 原图本机没有、服务端又连不上时，提示一句就算了，不报错。
Future<void> copyAttachmentImage(
  BuildContext context,
  WidgetRef ref,
  AttachmentRow attachment,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void tell(String message) => messenger?.showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 2),
    ),
  );

  final raw = await ref.read(attachmentSyncerProvider).fetch(attachment.hash);
  if (raw == null) {
    tell('原图还没下载下来，连上服务端再试');
    return;
  }

  // WebP 转 PNG 要整张解码，大图能卡住界面一下，放到后台做。
  final ready = await compute(_convertInBackground, (raw, attachment.mime));
  if (ready == null) {
    tell('这张图的格式没法复制');
    return;
  }

  try {
    await Pasteboard.writeImage(ready);
  } on Object {
    tell('复制失败了');
    return;
  }
  tell('已复制，可以粘贴到别处了');
}

/// 在 [position]（全局坐标）弹出图片的右键菜单。
///
/// 电脑上右键、手机上长按都走这里。现在菜单里只有「复制图片」一项；
/// 做成菜单而不是长按直接复制，是因为直接复制什么提示都没有，
/// 用户会以为手指按歪了。
Future<void> showImageContextMenu(
  BuildContext context,
  WidgetRef ref,
  AttachmentRow attachment,
  Offset position,
) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final action = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      position & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: const [
      PopupMenuItem(
        value: 'copy',
        child: Row(
          children: [
            Icon(Icons.copy, size: 17),
            SizedBox(width: 10),
            Text('复制图片'),
          ],
        ),
      ),
    ],
  );
  if (action == 'copy' && context.mounted) {
    await copyAttachmentImage(context, ref, attachment);
  }
}
