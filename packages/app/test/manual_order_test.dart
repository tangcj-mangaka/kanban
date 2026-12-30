import 'package:flutter_test/flutter_test.dart';
import 'package:kanban/data/database.dart';
import 'package:kanban/ui/grouped/manual_order.dart';

/// 分组视图「手动」排序：上移、下移，每列各排各的，新卡片在最上面。
void main() {
  CardRow card(String id, {int created = 0, bool done = false}) => CardRow(
    id: id,
    boardId: 'b',
    title: id,
    body: '',
    x: 0,
    y: 0,
    width: 260,
    z: 0,
    collapsed: false,
    done: done,
    archived: false,
    createdAt: created,
    updatedAt: 0,
    deleted: false,
  );

  /// 拿一张序号表当这一列的手动顺序。
  double? Function(CardRow) ordersOf(Map<String, double> orders) =>
      (c) => orders[c.id];

  List<String> ids(Iterable<CardRow> cards) => [for (final c in cards) c.id];

  /// 把一次挪动的结果写回序号表，再按手动顺序排出来——模拟「写库、刷新」。
  List<String> apply(
    List<CardRow> cards,
    Map<String, double> orders,
    Map<String, double> updates,
  ) {
    orders.addAll(updates);
    return ids(sortManually(cards, ordersOf(orders)));
  }

  group('显示顺序', () {
    test('排过的按序号从小到大', () {
      final cards = [card('a'), card('b'), card('c')];
      final order = sortManually(cards, ordersOf({'a': 2, 'b': 0, 'c': 1}));
      expect(ids(order), ['b', 'c', 'a']);
    });

    test('没排过的在最上面，新建的在前——新卡片出现在最上面', () {
      final cards = [
        card('旧的', created: 1),
        card('新卡', created: 9),
        card('排过的', created: 5),
      ];
      final order = sortManually(cards, ordersOf({'排过的': 0}));
      expect(ids(order), ['新卡', '旧的', '排过的']);
    });

    test('序号碰巧一样时，顺序也是确定的', () {
      // 两台设备同时往同一个缝里插，会得到同一个序号。两边必须排得一样。
      final cards = [card('y'), card('x')];
      final order = sortManually(cards, ordersOf({'x': 1, 'y': 1}));
      expect(ids(order), ['x', 'y']);
    });
  });

  group('切到手动时的起点', () {
    test('从没排过的列，照着眼下看到的顺序编号', () {
      final displayed = [card('c'), card('a'), card('b')];
      expect(seedColumn(displayed, ordersOf({})), {'c': 0, 'a': 1, 'b': 2});
    });

    test('排过的列不动——切回手动，看到的是以前排好的样子', () {
      final displayed = [card('c'), card('a'), card('b')];
      expect(seedColumn(displayed, ordersOf({'a': 0})), isNull);
    });

    test('空列不用管', () {
      expect(seedColumn(const [], ordersOf({})), isNull);
    });
  });

  group('上移、下移', () {
    late List<CardRow> cards;
    late Map<String, double> orders;

    setUp(() {
      cards = [card('a'), card('b'), card('c'), card('d')];
      orders = {'a': 0, 'b': 1, 'c': 2, 'd': 3};
    });

    List<CardRow> column() => sortManually(cards, ordersOf(orders));

    test('上移一格', () {
      final updates = moveCard(
        column: column(),
        orderOf: ordersOf(orders),
        cardId: 'c',
        move: CardMove.up,
      );
      expect(apply(cards, orders, updates), ['a', 'c', 'b', 'd']);
    });

    test('下移一格', () {
      final updates = moveCard(
        column: column(),
        orderOf: ordersOf(orders),
        cardId: 'b',
        move: CardMove.down,
      );
      expect(apply(cards, orders, updates), ['a', 'c', 'b', 'd']);
    });

    test('整列都排过时，只写被挪的那一张', () {
      // 不然挪一格就是整列几十条记录，同步和改动记录都会被刷屏。
      final updates = moveCard(
        column: column(),
        orderOf: ordersOf(orders),
        cardId: 'c',
        move: CardMove.up,
      );
      expect(updates.keys, ['c']);
    });

    test('挪到最上、最下也只写一张', () {
      final toTop = moveCard(
        column: column(),
        orderOf: ordersOf(orders),
        cardId: 'b',
        move: CardMove.up,
      );
      expect(toTop.keys, ['b']);
      expect(apply(cards, orders, toTop), ['b', 'a', 'c', 'd']);

      final toBottom = moveCard(
        column: column(),
        orderOf: ordersOf(orders),
        cardId: 'c',
        move: CardMove.down,
      );
      expect(toBottom.keys, ['c']);
      expect(apply(cards, orders, toBottom), ['b', 'a', 'd', 'c']);
    });

    test('已经在最上面再上移、在最下面再下移，什么都不做', () {
      expect(
        moveCard(
          column: column(),
          orderOf: ordersOf(orders),
          cardId: 'a',
          move: CardMove.up,
        ),
        isEmpty,
      );
      expect(
        moveCard(
          column: column(),
          orderOf: ordersOf(orders),
          cardId: 'd',
          move: CardMove.down,
        ),
        isEmpty,
      );
    });

    test('连着上移到顶，每一步都对', () {
      for (final expected in [
        ['a', 'b', 'd', 'c'],
        ['a', 'd', 'b', 'c'],
        ['d', 'a', 'b', 'c'],
      ]) {
        final updates = moveCard(
          column: column(),
          orderOf: ordersOf(orders),
          cardId: 'd',
          move: CardMove.up,
        );
        expect(apply(cards, orders, updates), expected);
      }
    });

    test('列里有新卡片（没排过）时，整列重新编号，眼下的位置不变', () {
      // 新卡片显示在最上面。挪动的时候把它也编进去，编号照着眼下的顺序
      // 来——否则它会在挪完之后突然跳到别处。
      cards.add(card('新', created: 99));
      final before = ids(column());
      expect(before.first, '新');

      final updates = moveCard(
        column: column(),
        orderOf: ordersOf(orders),
        cardId: 'c',
        move: CardMove.up,
      );
      expect(updates.keys.toSet(), {'新', 'a', 'b', 'c', 'd'});
      expect(apply(cards, orders, updates), ['新', 'a', 'c', 'b', 'd']);
    });

    test('筛选时越过的是看得见的那张，被藏起来的不算', () {
      // 「未完成」筛选下，b 已完成被藏了。用户看到的是 a、c、d，
      // c 上移应该越过 a，而不是越过一张他看不见的 b。
      cards[1] = card('b', done: true);
      final updates = moveCard(
        column: column(),
        orderOf: ordersOf(orders),
        cardId: 'c',
        move: CardMove.up,
        isVisible: (c) => !c.done,
      );
      final visibleOrder = [
        for (final id in apply(cards, orders, updates))
          if (id != 'b') id,
      ];
      expect(visibleOrder, ['c', 'a', 'd']);
    });

    test('反复往同一个缝里挪，缝窄到插不进时会整列重排，顺序照样对', () {
      // 序号是小数，每次插中间，缝就减半。一直往「第一张和第二张之间」
      // 塞卡片，几十次以后小数精度就不够用了。
      //
      // 做法：每一轮把最底下那张一路上移到第二的位置。每一轮都落在 a 和
      // 当前第二张中间，那个缝每轮减半。（只拿一张卡来回上下挪是测不到的：
      // 它会在两个缝之间来回跳，哪个缝都不会变窄——这条测试第一版就是
      // 那么写的，跑过了但什么都没测到。）
      var rebalanced = 0;
      for (var round = 0; round < 60; round++) {
        final id = column().last.id;
        for (var step = 0; step < cards.length - 2; step++) {
          final updates = moveCard(
            column: column(),
            orderOf: ordersOf(orders),
            cardId: id,
            move: CardMove.up,
          );
          if (updates.length > 1) rebalanced++;
          apply(cards, orders, updates);
        }
        expect(ids(column())[1], id, reason: '第 $round 轮应该停在第二位');
        expect(ids(column()).first, 'a');
      }

      expect(rebalanced, greaterThan(0), reason: '缝早该窄到需要整列重排了');
      // 重排之后，每两张之间都还插得进。
      final sorted = [for (final c in column()) orders[c.id]!];
      for (var i = 1; i < sorted.length; i++) {
        expect(sorted[i] - sorted[i - 1], greaterThan(1e-9));
      }
    });
  });

  group('置顶、置底', () {
    late List<CardRow> cards;
    late Map<String, double> orders;

    setUp(() {
      cards = [card('a'), card('b'), card('c'), card('d')];
      orders = {'a': 0, 'b': 1, 'c': 2, 'd': 3};
    });

    Map<String, double> run(
      String id,
      CardMove move, {
      bool Function(CardRow)? isVisible,
    }) => moveCard(
      column: sortManually(cards, ordersOf(orders)),
      orderOf: ordersOf(orders),
      cardId: id,
      move: move,
      isVisible: isVisible,
    );

    test('置顶一步到最上面，只写这一张', () {
      final updates = run('d', CardMove.top);
      expect(updates.keys, ['d']);
      expect(apply(cards, orders, updates), ['d', 'a', 'b', 'c']);
    });

    test('置底一步到最下面，只写这一张', () {
      final updates = run('a', CardMove.bottom);
      expect(updates.keys, ['a']);
      expect(apply(cards, orders, updates), ['b', 'c', 'd', 'a']);
    });

    test('已经在顶上置顶、在底下置底，什么都不做', () {
      expect(run('a', CardMove.top), isEmpty);
      expect(run('d', CardMove.bottom), isEmpty);
    });

    test('置顶会越过还没排过的新卡片', () {
      // 新卡片本来显示在最上面，置顶的卡得到它上面去。
      cards.add(card('新', created: 99));
      final updates = run('c', CardMove.top);
      expect(apply(cards, orders, updates), ['c', '新', 'a', 'b', 'd']);
    });

    test('置顶只挪一次：之后新加的卡片还是排到它上面', () {
      // 用户选的 A。要是做成一直钉着，新卡片就会排在它下面。
      apply(cards, orders, run('c', CardMove.top));
      cards.add(card('后来新加的', created: 99));
      expect(ids(sortManually(cards, ordersOf(orders))), [
        '后来新加的',
        'c',
        'a',
        'b',
        'd',
      ]);
    });

    test('筛选时置顶，也越过被藏起来的卡', () {
      // a 被筛掉了。不越过它的话，取消筛选会发现「置顶」的卡上面还有一张。
      final updates = run('c', CardMove.top, isVisible: (c) => c.id != 'a');
      expect(apply(cards, orders, updates), ['c', 'a', 'b', 'd']);
    });

    test('上面只剩看不见的卡时，置顶不做事——和菜单置灰一致', () {
      expect(run('b', CardMove.top, isVisible: (c) => c.id != 'a'), isEmpty);
    });
  });
}
