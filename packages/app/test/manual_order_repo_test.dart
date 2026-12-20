import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanban/data/database.dart';
import 'package:kanban/data/repository.dart';
import 'package:shared/shared.dart';

/// 分组视图手动顺序的存取。
///
/// 每列各排各的：有标签的列存在卡片—标签关系上，「未分类」列存在卡片上。
void main() {
  late AppDatabase db;
  late Repository repo;
  late String boardId;
  late String cardId;
  late String tagA;
  late String tagB;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repository(db);
    boardId = await repo.createBoard(name: '高达');
    cardId = await repo.createCard(boardId: boardId, x: 0, y: 0);
    tagA = await repo.createTag(boardId: boardId, name: '观望的');
    tagB = await repo.createTag(boardId: boardId, name: '万代');
    await repo.setCardTag(boardId, cardId, tagA, on: true);
    await repo.setCardTag(boardId, cardId, tagB, on: true);
  });
  tearDown(() => db.close());

  Future<double?> orderIn(String tagId) async {
    final rows = await repo.watchCardTags(boardId).first;
    return rows.firstWhere((r) => r.id == cardTagId(cardId, tagId)).sortOrder;
  }

  Future<CardRow> cardRow() async => (await repo.watchCard(cardId).first)!;

  test('一张卡在两列里，各排各的', () async {
    // 用户的高达卡片大多挂着好几个标签。在「观望的」里挪，「万代」不动。
    await repo.setManualOrders(boardId, [
      (cardId: cardId, tagId: tagA, order: 5),
    ]);

    expect(await orderIn(tagA), 5);
    expect(await orderIn(tagB), isNull);
  });

  test('「未分类」列的顺序存在卡片上', () async {
    final loose = await repo.createCard(boardId: boardId, x: 0, y: 0);
    await repo.setManualOrders(boardId, [
      (cardId: loose, tagId: null, order: 3),
    ]);

    expect((await repo.watchCard(loose).first)!.untaggedOrder, 3);
  });

  test('挪位置不算改了卡片', () async {
    // 不然在「最近修改」排序下它会跳到最上面，改动记录里也会多一堆「改过」。
    final before = (await cardRow()).updatedAt;
    await Future<void>.delayed(const Duration(milliseconds: 5));

    await repo.setManualOrders(boardId, [
      (cardId: cardId, tagId: tagA, order: 1),
      (cardId: cardId, tagId: null, order: 1),
    ]);

    expect((await cardRow()).updatedAt, before);
  });

  test('摘掉标签再打回来，回到那一列的最上面', () async {
    // 关系的 id 是固定的 卡片:标签，摘了再打是同一条记录。不清掉旧位置，
    // 它会悄悄插回很久以前的那个地方。
    await repo.setManualOrders(boardId, [
      (cardId: cardId, tagId: tagA, order: 7),
    ]);
    await repo.setCardTag(boardId, cardId, tagA, on: false);
    await repo.setCardTag(boardId, cardId, tagA, on: true);

    expect(await orderIn(tagA), isNull);
  });

  test('搬到别的看板，旧看板上「未分类」的位置不带过去', () async {
    final other = await repo.createBoard(name: '别的板');
    await repo.setManualOrders(boardId, [
      (cardId: cardId, tagId: null, order: 4),
    ]);

    await repo.moveCardToBoard(
      cardId: cardId,
      fromBoardId: boardId,
      toBoardId: other,
    );

    expect((await cardRow()).untaggedOrder, isNull);
  });

  test('别的设备同步过来的顺序，照样生效', () async {
    // 字段没登记的话，远端的 op 会被当成未知字段跳过，顺序永远同步不过来。
    //
    // 用一条**只在远端发生**的标签关系：setUp 里本机打的那两个标签，会在
    // 本机留下「顺序清空」的 op，它还没被服务端确认，按同步规则本机未确认
    // 的改动优先——那是另一回事，这里不测它。
    final tagC = await repo.createTag(boardId: boardId, name: 'HG');
    Op remote(String field, Object? value, int seq) => Op(
      seq: seq,
      opId: 'remote-$field-$seq',
      boardId: boardId,
      entity: Entity.cardTag,
      entityId: cardTagId(cardId, tagC),
      field: field,
      value: value,
      deviceId: '手机',
      wallTs: 0,
      baseSeq: 0,
    );
    await db.applyOp(remote(CardTagF.deleted, false, 1));
    await db.applyOp(remote(CardTagF.sortOrder, 2.5, 2));
    await db.applyOp(
      Op(
        seq: 3,
        opId: 'remote-untagged',
        boardId: boardId,
        entity: Entity.card,
        entityId: cardId,
        field: CardF.untaggedOrder,
        value: 1.5,
        deviceId: '手机',
        wallTs: 0,
        baseSeq: 0,
      ),
    );

    expect(await orderIn(tagC), 2.5);
    await db.applyOp(
      Op(
        seq: 2,
        opId: 'remote-untagged',
        boardId: boardId,
        entity: Entity.card,
        entityId: cardId,
        field: CardF.untaggedOrder,
        value: 1.5,
        deviceId: '手机',
        wallTs: 0,
        baseSeq: 0,
      ),
    );

    expect((await cardRow()).untaggedOrder, 1.5);
  });

  group('两台设备同时挪', () {
    Op remote(String field, int seq, Object? value, String device) => Op(
      seq: seq,
      opId: 'op-$device-$seq',
      boardId: boardId,
      entity: Entity.card,
      entityId: cardId,
      field: field,
      value: value,
      deviceId: device,
      wallTs: seq,
      baseSeq: 100,
    );

    test('不标成「被多台设备同时改过」', () async {
      // 挪了一格而已，标出来只会让人去翻改动记录，结果什么都没有。
      await db.applyOp(remote(CardF.untaggedOrder, 101, 1.0, '手机'));
      await db.applyOp(remote(CardF.untaggedOrder, 102, 2.0, '台式机'));

      expect(await repo.watchCardConflicts(cardId).first, isEmpty);
    });

    test('对照：同样的时序改标题，是会标的', () async {
      // 证明上面那条不是因为造的 op 根本不算并发才「通过」的。
      await db.applyOp(remote(CardF.title, 101, '甲', '手机'));
      await db.applyOp(remote(CardF.title, 102, '乙', '台式机'));

      expect(await repo.watchCardConflicts(cardId).first, {CardF.title});
    });
  });
}
