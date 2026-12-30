import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanban/ui/grouped/grouped_card_menu.dart';
import 'package:kanban/ui/grouped/manual_order.dart';

/// 分组卡片「…」菜单：调顺序的四项收进「移动」子菜单。
void main() {
  late List<String> log;
  setUp(() => log = []);

  Future<void> open(
    WidgetTester tester, {
    bool up = true,
    bool down = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GroupedCardMenu(
              color: Colors.black,
              canMoveUp: up,
              canMoveDown: down,
              onMove: (how) => log.add(how.name),
              onOpen: () => log.add('open'),
              onEditTags: () => log.add('tags'),
              onMoveToBoard: () => log.add('board'),
              onArchive: () => log.add('archive'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();
  }

  Future<void> tapItem(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, String label) => tester
      .widget<MenuItemButton>(find.widgetWithText(MenuItemButton, label))
      .enabled;

  testWidgets('外层只有五项，调顺序的点开「移动」才出现', (tester) async {
    await open(tester);
    for (final label in ['打开详情', '改标签', '移动', '搬到别的看板…', '收进干草仓库']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('上移'), findsNothing);

    await tapItem(tester, '移动');
    final heights = [
      for (final label in ['上移', '下移', '置顶', '置底'])
        tester.getTopLeft(find.text(label)).dy,
    ];
    expect(heights, [...heights]..sort(), reason: '从上到下就是这个顺序');
  });

  testWidgets('每一项都接对了', (tester) async {
    for (final label in ['上移', '下移', '置顶', '置底']) {
      await open(tester);
      await tapItem(tester, '移动');
      await tapItem(tester, label);
    }
    for (final label in ['打开详情', '改标签', '搬到别的看板…', '收进干草仓库']) {
      await open(tester);
      await tapItem(tester, label);
    }
    expect(log, [
      for (final how in CardMove.values) how.name,
      'open',
      'tags',
      'board',
      'archive',
    ]);
  });

  testWidgets('最上面那张：上移、置顶灰；最下面那张：下移、置底灰', (tester) async {
    await open(tester, up: false);
    await tapItem(tester, '移动');
    expect(
      [
        for (final l in ['上移', '置顶', '下移', '置底']) enabled(tester, l),
      ],
      [false, false, true, true],
    );
    await tester.pumpWidget(const SizedBox());

    await open(tester, down: false);
    await tapItem(tester, '移动');
    expect(
      [
        for (final l in ['上移', '置顶', '下移', '置底']) enabled(tester, l),
      ],
      [true, true, false, false],
    );
  });

  testWidgets('列里只有一张时，「移动」点不开', (tester) async {
    await open(tester, up: false, down: false);
    await tapItem(tester, '移动');
    expect(find.text('上移'), findsNothing);
  });

  testWidgets('鼠标移上去已经展开，再点一下「移动」不能收起来', (tester) async {
    // Flutter 自带的行为是点击切换开关：悬停先打开，点击正好把它关掉。
    // 习惯点击的人会觉得「移动」怎么点都点不开。
    await open(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    await mouse.moveTo(tester.getCenter(find.text('移动')));
    await tester.pumpAndSettle();
    expect(find.text('上移'), findsOneWidget, reason: '悬停就该展开');

    for (var i = 0; i < 2; i++) {
      await mouse.down(tester.getCenter(find.text('移动')));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('上移'), findsOneWidget, reason: '第 ${i + 1} 次点击');
    }

    // 移到别的项上，子菜单还是要自己收起来的。
    await mouse.moveTo(tester.getCenter(find.text('改标签')));
    await tester.pumpAndSettle();
    expect(find.text('上移'), findsNothing);
  });
}
