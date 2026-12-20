import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanban/data/database.dart';
import 'package:kanban/providers.dart';
import 'package:kanban/ui/grouped/group_sort.dart';

/// 每块看板记住自己的列内排序。
///
/// 以前不记，每次打开都回到「最近修改」——手动排好的顺序每次都看不到。
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  ProviderContainer open() => ProviderContainer(
    overrides: [databaseProvider.overrideWithValue(db)],
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = open();
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> loaded() => Future<void>.delayed(Duration.zero);

  test('每块看板各记各的，重启后还在', () async {
    container.read(groupSortsProvider.notifier)
      ..set('高达', GroupSort.manual)
      ..set('工作', GroupSort.due);
    await loaded();

    // 换一个新的容器，相当于重启应用。
    final fresh = open();
    addTearDown(fresh.dispose);
    fresh.read(groupSortsProvider);
    await loaded();

    expect(fresh.read(groupSortsProvider), {
      '高达': GroupSort.manual,
      '工作': GroupSort.due,
    });
  });

  test('没记过的看板没有记录，由界面用「最近修改」', () async {
    container.read(groupSortsProvider);
    await loaded();
    expect(container.read(groupSortsProvider)['新看板'], isNull);
  });

  test('读盘回来得晚，也盖不掉用户刚选的', () async {
    await db.setSetting('group_sorts', '{"高达":"title"}');

    container.read(groupSortsProvider); // 开始读，还没回来
    container.read(groupSortsProvider.notifier).set('高达', GroupSort.manual);
    await loaded();

    expect(container.read(groupSortsProvider)['高达'], GroupSort.manual);
  });

  test('认不出的条目跳过，不影响别的', () async {
    // 比如以后删掉了某种排序方式，老机器上还存着它的名字。
    await db.setSetting('group_sorts', '{"甲":"不存在的排序","乙":"manual"}');

    container.read(groupSortsProvider);
    await loaded();

    expect(container.read(groupSortsProvider), {'乙': GroupSort.manual});
  });

  test('存坏了也不炸', () async {
    await db.setSetting('group_sorts', '这不是 JSON');

    container.read(groupSortsProvider);
    await loaded();

    expect(container.read(groupSortsProvider), isEmpty);
  });
}
