import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'theme/app_theme.dart';

/// 下不来的图（离线、对方还没传上来），隔多久再试一次。
const attachmentRetryAfter = Duration(seconds: 30);

/// 附件图片的字节，按哈希缓存。
///
/// **必须缓存，不能在 build 里直接取。** 以前是 `FutureBuilder` 配
/// `future: fetch(hash)`：卡片每重画一次就造一个新的 Future，
/// `FutureBuilder` 一看 Future 换了，立刻退回「加载中」——哪怕图早就在
/// 本地、下一帧就能拿到，中间也有一帧是转圈。画布卡片的高度跟着图走，
/// 这一帧还会让卡片先缩再撑开。
///
/// 而卡片重画得很频繁，而且都不是用户在操作的时候：
/// - 每分钟一次（卡片要重算「超时 X 天」）
/// - 别的设备改了**任何一张卡**——drift 按表通知，不看是哪一行、内容变没变
///
/// 用户看到的就是「带图的卡片不定时闪一下」。
///
/// 缓存之后，重画拿到的是同一份结果，不再经过「加载中」。autoDispose：
/// 没有任何地方在显示这张图时就释放，不会越攒越多。
final attachmentBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, hash) async {
      final bytes = await ref.read(attachmentSyncerProvider).fetch(hash);

      // 下不来就过一会儿再试。以前没有缓存，每分钟那次重画顺手就重试了；
      // 现在结果会一直留着，不安排重试的话「服务端离线」会一直挂到用户
      // 关掉看板为止——比如别的设备刚加的图、它还没传上去的时候。
      if (bytes == null && ref.mounted) {
        final retry = Timer(attachmentRetryAfter, ref.invalidateSelf);
        ref.onDispose(retry.cancel);
      }
      return bytes;
    });

/// 本地没有就去服务端下。服务端也不在的话显示占位符——**不报错、不卡住**。
/// 看不到一张图不该让整个界面出问题。
class AttachmentImage extends ConsumerWidget {
  final String hash;
  final BoxFit fit;

  /// 加载中占位块的高度。给 null 表示由外部约束决定（详情里的方格）。
  final double? placeholderHeight;

  const AttachmentImage({
    super.key,
    required this.hash,
    this.fit = BoxFit.contain,
    this.placeholderHeight,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final k = Theme.of(context).kanban;
    final image = ref.watch(attachmentBytesProvider(hash));

    // 只有「从来没拿到过结果」才转圈。重试时 Riverpod 会带着上一次的
    // 结果进入加载状态，那时照旧显示上一次的样子，不闪。
    if (!image.hasValue && !image.hasError) {
      return SizedBox(
        height: placeholderHeight,
        width: placeholderHeight == null ? null : double.infinity,
        child: Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              color: k.cardBody.withValues(alpha: 0.5),
            ),
          ),
        ),
      );
    }

    final bytes = image.value;
    if (bytes == null) {
      return SizedBox(
        height: placeholderHeight,
        width: placeholderHeight == null ? null : double.infinity,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_outlined,
                size: 20,
                color: k.cardBody.withValues(alpha: 0.6),
              ),
              const SizedBox(height: 3),
              Text(
                '服务端离线',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: k.cardBody.withValues(alpha: 0.6),
                  fontSize: 9.5,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Image.memory(bytes, fit: fit, gaplessPlayback: true);
  }
}
