import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kanban/data/database.dart';
import 'package:kanban/providers.dart';
import 'package:kanban/sync/attachment_store.dart';
import 'package:kanban/sync/attachment_syncer.dart';
import 'package:kanban/ui/attachment_image.dart';
import 'package:kanban/ui/theme/app_theme.dart';

/// 不走网络也不走磁盘的取图器：返回什么由测试决定，并且记下被取了几次。
class _FakeSyncer extends AttachmentSyncer {
  Uint8List? result;
  int fetches = 0;

  _FakeSyncer(this.result, AttachmentStore store)
    : super(store: store, endpoint: () => null);

  @override
  Future<Uint8List?> fetch(String hash) {
    fetches++;
    return Future.value(result);
  }
}

/// 带图的卡片「不定时闪一下」。
///
/// 用户报的。原因是图片组件在 build 里直接取图：卡片每重画一次就重新取一次，
/// 中间有一帧显示的是转圈。而卡片每分钟会重画一次（要重算超时天数），
/// 别的设备改了任何一张卡也会重画——所以闪得没有规律。
void main() {
  late AppDatabase db;
  late _FakeSyncer syncer;
  late StateSetter rebuild;
  final png = Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 4)));

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    syncer = _FakeSyncer(
      png,
      AttachmentStore(db, Directory.systemTemp.createTempSync('img-test')),
    );
  });
  tearDown(() => db.close());

  int spinners() => find.byType(CircularProgressIndicator).evaluate().length;
  int images() => find.byType(Image).evaluate().length;
  int offline() => find.text('服务端离线').evaluate().length;

  /// 摆一张（或几张）图，外面套一个能随时让它重画的壳。
  ///
  /// hash 故意不是常量：画布卡片、分组卡片里的图都是按运行时的值造出来的，
  /// 不是 const。const 的话 Flutter 重画时会直接跳过它，测不出问题——
  /// 第一版探针就是这么栽的。
  Future<void> show(WidgetTester tester, {int copies = 1}) async {
    final hash = ['h'].first;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [attachmentSyncerProvider.overrideWithValue(syncer)],
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Column(
                children: [
                  for (var i = 0; i < copies; i++)
                    SizedBox(
                      width: 100,
                      height: 100,
                      child: AttachmentImage(hash: hash, fit: BoxFit.cover),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('卡片重画时，图片不闪、也不重新取', (tester) async {
    await show(tester);
    expect(images(), 1);

    rebuild(() {});
    await tester.pump();

    expect(spinners(), 0, reason: '修之前这一帧是转圈，图片不见了');
    expect(images(), 1);
    expect(syncer.fetches, 1);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('同一张图摆在两处，只取一次', (tester) async {
    await show(tester, copies: 2);

    expect(images(), 2);
    expect(syncer.fetches, 1);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('下不来时显示占位，过一会儿自己再试，下来了就显示', (tester) async {
    // 别的设备刚加的图、还没传到服务端——以前是靠每分钟那次重画顺手重试，
    // 加了缓存之后得自己安排，不然「服务端离线」会一直挂着。
    syncer.result = null;
    await show(tester);
    expect(offline(), 1);

    // 对方传上来了。
    syncer.result = png;

    await tester.pump(attachmentRetryAfter - const Duration(seconds: 1));
    expect(syncer.fetches, 1, reason: '还没到点，不该重试');

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(syncer.fetches, 2);
    expect(images(), 1);
    expect(spinners(), 0);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('重试的那一下不转圈，还是显示占位', (tester) async {
    syncer.result = null;
    await show(tester);

    await tester.pump(attachmentRetryAfter);
    expect(syncer.fetches, 2);
    expect(spinners(), 0, reason: '重试不该让占位变成转圈，那也是闪');
    expect(offline(), 1);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('不再显示的图会被释放，下次再显示时重新取', (tester) async {
    // 缓存不能越攒越多：翻过几百张卡片的图都留在内存里，手机吃不消。
    await show(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    await show(tester);
    expect(syncer.fetches, 2);

    await tester.pumpWidget(const SizedBox());
  });
}
