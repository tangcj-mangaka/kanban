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

  testWidgets('在菜单里选完，卡片不能留着一层灰', (tester) async {
    // 用户报的：对哪几张卡片用过菜单，哪几张就一直灰着。灰的是卡片
    // InkWell 的「有焦点」高亮，只在用鼠标时显示，所以全程用鼠标点。
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    const away = Offset(700, 500);
    await mouse.addPointer(location: away);
    addTearDown(mouse.removePointer);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 和真的分组卡片一样：整张卡是一个 InkWell，菜单在它里面。
              for (var i = 0; i < 2; i++)
                Material(
                  key: ValueKey(i),
                  child: InkWell(
                    onTap: () {},
                    child: SizedBox(
                      width: 280,
                      height: 60,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: GroupedCardMenu(
                          color: Colors.black,
                          canMoveUp: true,
                          canMoveDown: true,
                          onMove: (how) => log.add(how.name),
                          onOpen: () {},
                          onEditTags: () => log.add('tags'),
                          onMoveToBoard: () {},
                          onArchive: () {},
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    int highlights(int card) {
      final inside = tester.element(
        find
            .descendant(
              of: find.byKey(ValueKey(card)),
              matching: find.byType(InkWell),
            )
            .first,
      );
      final features =
          (Material.of(inside) as dynamic).debugInkFeatures as List? ?? [];
      return features.where((f) => f is InkHighlight && f.active).length;
    }

    Future<void> click(Finder target) async {
      final at = tester.getCenter(target);
      await mouse.moveTo(at);
      await tester.pumpAndSettle();
      await mouse.down(at);
      await mouse.up();
      await tester.pumpAndSettle();
    }

    // 先确认这个量法量得出高亮，不然下面的 0 说明不了什么。
    await mouse.moveTo(
      tester.getTopLeft(find.byKey(const ValueKey(0))) + const Offset(20, 30),
    );
    await tester.pumpAndSettle();
    expect(highlights(0), 1, reason: '鼠标停在卡片上，该有悬停高亮');

    await click(find.byIcon(Icons.more_horiz).at(0));
    await click(find.text('改标签'));
    await click(find.byIcon(Icons.more_horiz).at(1));
    await click(find.text('移动'));
    await click(find.text('置顶'));
    await mouse.moveTo(away);
    await tester.pumpAndSettle();

    expect(log, ['tags', 'top']);
    expect([highlights(0), highlights(1)], [0, 0]);
  });
}
