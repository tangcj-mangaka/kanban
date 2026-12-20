import 'dart:convert';

import 'dart:math';

import 'package:drift/drift.dart';
import 'package:meta/meta.dart';
import 'package:shared/shared.dart';
import 'package:uuid/uuid.dart';

import 'database.dart';

const _uuid = Uuid();
final _random = Random();

/// 封面图盖在面色上的不透明度范围。
///
/// 上限卡在 0.6：再浓下去，一张亮照片配浅色主题就开始吃字了。下限 0.1
/// 是「几乎看不见但确实有」，再淡不如直接去掉图。
const double kCoverOpacityMin = 0.1;
const double kCoverOpacityMax = 0.6;
const double kCoverOpacityDefault = 0.25;

/// 封面图的放大倍数范围。1.0 是刚好填满方块，再小会露出空边。
const double kCoverScaleMin = 1;
const double kCoverScaleMax = 3;

/// 看板列表页要显示的一行。
@immutable
class BoardSummary {
  final BoardRow board;
  final int cardCount;

  /// 板内卡片最近一次修改的时间，没有卡片时为 null。
  final int? lastUpdated;

  const BoardSummary({
    required this.board,
    required this.cardCount,
    required this.lastUpdated,
  });
}

/// 一个已经导入本地缓存、等着挂上去的文件。
///
/// 「导入」和「挂上去」是两步：导入算哈希、拷进缓存、生成缩略图，纯本地；
/// 挂上去才产生 op。评论里发图需要把这两步拆开——图要先能预览，等用户
/// 点了「发表」才和评论一起落库。
@immutable
class ImportedFile {
  final String hash;
  final String filename;
  final int size;
  final String mime;
  final String? thumbHash;

  const ImportedFile({
    required this.hash,
    required this.filename,
    required this.size,
    required this.mime,
    required this.thumbHash,
  });
}

/// 一张排过期的卡片，只带判断超时要用的那几列。
@immutable
class DueCard {
  final String cardId;
  final String boardId;
  final int due;
  final bool done;

  const DueCard({
    required this.cardId,
    required this.boardId,
    required this.due,
    required this.done,
  });
}

/// 卡片上的一次改动。
@immutable
class CardChange {
  final String opId;

  /// 改的哪个字段（[CardF] 里的常量）。
  final String field;

  /// 改成了什么。类型随字段而定，可能是 null（表示置空）。
  final Object? value;

  final String deviceId;

  /// 产生这条改动的设备的本地时间。**只用于显示**——设备时钟不可靠，
  /// 定序一律靠 [seq]。
  final int wallTs;

  /// 服务端分配的序号。还没同步出去的改动为 null。
  final int? seq;

  /// 是不是这个字段当前生效的那一条。
  final bool current;

  const CardChange({
    required this.opId,
    required this.field,
    required this.value,
    required this.deviceId,
    required this.wallTs,
    required this.seq,
    required this.current,
  });
}


/// 一条搜索结果：命中的卡片，以及它所属看板的名字和颜色。
///
/// 只带名字和颜色而不是整行看板数据——搜索结果要显示的就这两样。
@immutable
class SearchHit {
  final CardRow card;
  final String boardName;
  final String? boardColor;

  const SearchHit({
    required this.card,
    required this.boardName,
    required this.boardColor,
  });
}

/// 领域操作层。
///
/// UI 只跟这一层打交道，不直接碰 op。每个方法负责把一次用户动作翻译成
/// 一批 op，并保证它们在同一个事务里落地。
class Repository {
  final AppDatabase db;

  Repository(this.db);

  // -------------------------------------------------------------------------
  // 看板
  // -------------------------------------------------------------------------

  Stream<List<BoardSummary>> watchBoardSummaries() => _boardSummaries(
    deleted: false,
  );

  /// 删掉的看板。
  ///
  /// 删除走的是墓碑：板上只多了一条「deleted = true」，板里的卡片、标签、
  /// 附件一个都没动。所以「恢复」就是把那个字段改回去，内容原样回来。
  ///
  /// 之所以要有这个入口：没有它，墓碑删除的好处就用不上——数据留着，
  /// 却没有门能进去拿。
  Stream<List<BoardSummary>> watchDeletedBoards() => _boardSummaries(
    deleted: true,
  );

  Stream<List<BoardSummary>> _boardSummaries({required bool deleted}) {
    // 卡片数只算画布上的：归档进干草仓库的和已删除的都不计入。
    final cardCount = db.cards.id.count(
      filter: db.cards.deleted.equals(false) & db.cards.archived.equals(false),
    );
    final lastUpdated = db.cards.updatedAt.max();

    final query =
        db.select(db.boards).join([
            leftOuterJoin(db.cards, db.cards.boardId.equalsExp(db.boards.id)),
          ])
          ..addColumns([cardCount, lastUpdated])
          ..where(db.boards.deleted.equals(deleted))
          ..groupBy([db.boards.id])
          ..orderBy([OrderingTerm.asc(db.boards.sortOrder)]);

    return query.watch().map(
      (rows) => rows
          .map(
            (r) => BoardSummary(
              board: r.readTable(db.boards),
              cardCount: r.read(cardCount) ?? 0,
              lastUpdated: r.read(lastUpdated),
            ),
          )
          .toList(),
    );
  }

  Stream<BoardRow?> watchBoard(String id) =>
      (db.select(db.boards)..where((b) => b.id.equals(id))).watchSingleOrNull();

  Future<String> createBoard({String name = '新看板'}) async {
    final id = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    final order = fractionalIndex(before: await _maxBoardOrder());
    // 随机给个封面色，省得新建出来一片全是灰的。
    final color = kSwatchKeys[_random.nextInt(kSwatchKeys.length)];

    await db.transaction(() async {
      for (final change in [
        (BoardF.name, name),
        (BoardF.color, color),
        (BoardF.sortOrder, order),
        (BoardF.createdAt, now),
      ]) {
        await db.emit(
          boardId: id,
          entity: Entity.board,
          entityId: id,
          field: change.$1,
          value: change.$2,
        );
      }
    });
    return id;
  }

  Future<void> renameBoard(String id, String name) => db.emit(
    boardId: id,
    entity: Entity.board,
    entityId: id,
    field: BoardF.name,
    value: name,
  );

  /// 看板封面色。[colorKey] 为 null 表示无色。
  Future<void> setBoardColor(String id, String? colorKey) => db.emit(
    boardId: id,
    entity: Entity.board,
    entityId: id,
    field: BoardF.color,
    value: colorKey,
  );

  /// 看板封面图。[hash] 为 null 表示去掉图，顺手把位置参数也恢复成默认。
  ///
  /// 六个字段一次写完，不拆成「先换图、再调位置」两次——拆开的话，图换了
  /// 位置还没写的那一瞬间会同步出去，别的设备上会闪一下旧焦点配新图。
  ///
  /// 数值都在这里夹紧，不信任调用方：这些值会同步到别的设备，一个越界的
  /// 倍数能把那台机器上的方块撑成一片糊。
  Future<void> setBoardCover(
    String id, {
    required String? hash,
    String? thumbHash,
    double opacity = kCoverOpacityDefault,
    double focalX = 0,
    double focalY = 0,
    double scale = 1,
  }) async {
    final cleared = hash == null;
    await db.transaction(() async {
      for (final change in <(String, Object?)>[
        (BoardF.coverHash, hash),
        (BoardF.coverThumbHash, cleared ? null : thumbHash),
        (
          BoardF.coverOpacity,
          cleared
              ? kCoverOpacityDefault
              : opacity.clamp(kCoverOpacityMin, kCoverOpacityMax),
        ),
        (BoardF.coverFocalX, cleared ? 0.0 : focalX.clamp(-1.0, 1.0)),
        (BoardF.coverFocalY, cleared ? 0.0 : focalY.clamp(-1.0, 1.0)),
        (
          BoardF.coverScale,
          cleared ? 1.0 : scale.clamp(kCoverScaleMin, kCoverScaleMax),
        ),
      ]) {
        await db.emit(
          boardId: id,
          entity: Entity.board,
          entityId: id,
          field: change.$1,
          value: change.$2,
        );
      }
    });
  }

  /// 删除看板。走墓碑，不做物理删除。
  ///
  /// 板内的卡片和标签不单独打删除标记——它们随看板一起从所有视图里消失，
  /// 但数据一条都没动。所以 [restoreBoard] 能把整块内容原样带回来。
  ///
  /// **这条改动会同步出去。** 离线删掉的板，一联网就在所有设备上消失，
  /// 而且删除不会被「别人正在往板里加东西」拦下来——删除和编辑写的是
  /// 不同字段，各自生效，最终那些新加的东西跟着板一起看不见。
  ///
  /// 服务端那边 `compact()` 目前**从来没有被调用**，所以 op 日志里的
  /// 东西不会被物理清掉。（早先这里写的是「交给 90 天墓碑回收」，
  /// 那是错的，机制留了但没接上。）
  Future<void> deleteBoard(String id) => db.emit(
    boardId: id,
    entity: Entity.board,
    entityId: id,
    field: BoardF.deleted,
    value: true,
  );

  /// 把这块看板的全部改动重新推一遍。
  ///
  /// 解决「这块板在我这儿有，服务器和别的设备上死活不出现」：本机的改动
  /// 只有被服务端 ACK 过才会拿到序号，而有了序号就再也不会重发。如果那个
  /// 序号是**另一个服务端**给的（换过数据目录、重装过、重新解压过），
  /// 现在这个服务端压根没见过这些改动，而本机却以为早就发出去了。
  ///
  /// 做法是把这块板名下所有改动的序号清空，让它们重新回到待发队列。
  ///
  /// **安全**：服务端按 opId 去重，已经有的会原样返回它本来的序号，不会
  /// 产生重复；真缺的那些才会被收下。
  ///
  /// 返回有多少条改动被重新排进队列。
  Future<int> repushBoard(String boardId) async {
    final count = await db.customUpdate(
      'UPDATE ops SET seq = NULL WHERE board_id = ?',
      variables: [Variable(boardId)],
      updates: {db.ops},
      updateKind: UpdateKind.update,
    );
    // 必须敲一下，否则这些改动就躺在待发队列里没人发——同步层是靠这个
    // 信号醒的，而裸 SQL 改表不会触发它。第一版就漏了这步，测试抓到了。
    if (count > 0) db.notifyLocalOps();
    return count;
  }

  /// 把删掉的看板捞回来。
  ///
  /// 只是把墓碑字段改回 false——板里的卡片、标签、评论、附件从来就没被
  /// 标记删除过，所以它们会原样跟着回来，不需要逐个恢复。
  Future<void> restoreBoard(String id) => db.emit(
    boardId: id,
    entity: Entity.board,
    entityId: id,
    field: BoardF.deleted,
    value: false,
  );

  /// 把 [id] 移动到 [before] 和 [after] 之间。
  ///
  /// 用小数序，一次拖动只改这一张卡自己的一个字段，不需要重排整列。
  Future<void> reorderBoard(String id, {double? before, double? after}) => db.emit(
    boardId: id,
    entity: Entity.board,
    entityId: id,
    field: BoardF.sortOrder,
    value: fractionalIndex(before: before, after: after),
  );

  Future<double?> _maxBoardOrder() async {
    final maxOrder = db.boards.sortOrder.max();
    final row = await (db.selectOnly(db.boards)
          ..addColumns([maxOrder])
          ..where(db.boards.deleted.equals(false)))
        .getSingle();
    return row.read(maxOrder);
  }

  // -------------------------------------------------------------------------
  // 卡片
  // -------------------------------------------------------------------------

  /// 画布上的卡片：没删、没归档。按 z 排，后面的画在上面。
  Stream<List<CardRow>> watchCanvasCards(String boardId) =>
      (db.select(db.cards)
            ..where(
              (c) =>
                  c.boardId.equals(boardId) &
                  c.deleted.equals(false) &
                  c.archived.equals(false),
            )
            ..orderBy([(c) => OrderingTerm.asc(c.z)]))
          .watch();

  Stream<CardRow?> watchCard(String cardId) =>
      (db.select(db.cards)..where((c) => c.id.equals(cardId)))
          .watchSingleOrNull();

  /// 干草仓库里的卡片，按归档时间倒序（用 updatedAt 近似）。
  Stream<List<CardRow>> watchArchivedCards(String boardId) =>
      (db.select(db.cards)
            ..where(
              (c) =>
                  c.boardId.equals(boardId) &
                  c.deleted.equals(false) &
                  c.archived.equals(true),
            )
            ..orderBy([(c) => OrderingTerm.desc(c.updatedAt)]))
          .watch();

  Future<String> createCard({
    required String boardId,
    required double x,
    required double y,
    String title = '',
    String? colorKey,
  }) async {
    final id = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    final z = fractionalIndex(before: await _maxCardZ(boardId));

    await db.transaction(() async {
      for (final change in <(String, Object?)>[
        (CardF.title, title),
        (CardF.x, x),
        (CardF.y, y),
        (CardF.z, z),
        (CardF.color, colorKey),
        (CardF.createdAt, now),
        (CardF.updatedAt, now),
      ]) {
        await db.emit(
          boardId: boardId,
          entity: Entity.card,
          entityId: id,
          field: change.$1,
          value: change.$2,
        );
      }
    });
    return id;
  }

  /// 在画布现有卡片的下方新建一张，可选地直接打上一个标签。
  ///
  /// 供分组视图的列顶「+」用：那里没有画布上的位置感，但卡片终究要有个
  /// 坐标，所以放在所有卡片下面——不会盖住任何已有的卡。
  Future<String> createCardBelowAll({
    required String boardId,
    String? tagId,
    String title = '',
  }) async {
    final cards = await (db.select(db.cards)..where(
          (c) =>
              c.boardId.equals(boardId) &
              c.deleted.equals(false) &
              c.archived.equals(false),
        ))
        .get();

    final y = cards.isEmpty
        ? 40.0
        : cards.map((c) => c.y).reduce((a, b) => a > b ? a : b) + 170;

    final id = await createCard(boardId: boardId, x: 40, y: y, title: title);
    if (tagId != null) {
      await setCardTag(boardId, id, tagId, on: true);
    }
    return id;
  }

  /// 改卡片的一个字段，并顺手把 updatedAt 推到现在。
  ///
  /// [touch] 为 false 时不动 updatedAt——纯粹挪位置、调宽度、改层级这类
  /// 操作不该让卡片在「最近修改」里往上跳。
  Future<void> setCardField(
    String boardId,
    String cardId,
    String field,
    Object? value, {
    bool touch = true,
  }) {
    return db.transaction(() async {
      await db.emit(
        boardId: boardId,
        entity: Entity.card,
        entityId: cardId,
        field: field,
        value: value,
      );
      if (touch) {
        await db.emit(
          boardId: boardId,
          entity: Entity.card,
          entityId: cardId,
          field: CardF.updatedAt,
          value: DateTime.now().millisecondsSinceEpoch,
        );
      }
    });
  }

  /// 拖动落位。
  ///
  /// 只在**松手时**调用一次——拖动过程中每帧都写库的话，本地是几百次
  /// 无谓的事务，到 P2 更会把局域网刷爆。
  Future<void> moveCard(String boardId, String cardId, double x, double y) {
    return db.transaction(() async {
      await db.emit(
        boardId: boardId,
        entity: Entity.card,
        entityId: cardId,
        field: CardF.x,
        value: x,
      );
      await db.emit(
        boardId: boardId,
        entity: Entity.card,
        entityId: cardId,
        field: CardF.y,
        value: y,
      );
    });
  }

  /// 把卡片提到最前。改的是它自己的一个字段，不动其他卡片。
  Future<void> bringToFront(String boardId, String cardId) async {
    final z = fractionalIndex(before: await _maxCardZ(boardId));
    await db.emit(
      boardId: boardId,
      entity: Entity.card,
      entityId: cardId,
      field: CardF.z,
      value: z,
    );
  }

  Future<void> archiveCard(String boardId, String cardId, {bool archived = true}) =>
      setCardField(boardId, cardId, CardF.archived, archived);

  Future<void> deleteCard(String boardId, String cardId) =>
      setCardField(boardId, cardId, CardF.deleted, true, touch: false);

  /// 清空干草仓库。
  ///
  /// 可能涉及几百张卡片，所以整批放进一个事务；到 P2 也要打包成一条
  /// 同步消息，不能一张一张发。
  Future<int> emptyHaystack(String boardId) async {
    final archived = await (db.select(db.cards)..where(
          (c) =>
              c.boardId.equals(boardId) &
              c.deleted.equals(false) &
              c.archived.equals(true),
        ))
        .get();

    await db.transaction(() async {
      for (final card in archived) {
        await db.emit(
          boardId: boardId,
          entity: Entity.card,
          entityId: card.id,
          field: CardF.deleted,
          value: true,
        );
      }
    });
    return archived.length;
  }

  /// 一键整理：把画布上散乱的卡片排成网格。
  ///
  /// 保持原有的相对顺序（先按 y 再按 x），这样整理完还认得出哪张是哪张。
  /// 整批放进一个事务——几十张卡片各改两个字段，不能拆成几十次提交。
  /// 把散乱的卡片排成整齐的几列。
  ///
  /// [heights] 是每张卡片**实际渲染出来的高度**，由画布量好传进来；
  /// 量不到的卡片退回 [fallbackHeight]。
  ///
  /// 为什么要外面传高度：卡片高度是内容撑出来的（标题几行、正文多长、
  /// 有没有封面图），只有布局跑完才知道，数据层量不到。原来这里写死
  /// 150，加了封面图之后一张带图的卡片轻松超过 300，整理完直接盖住
  /// 下一行——这正是这个方法要修的问题。
  ///
  /// 排布用的是「哪列短就往哪列放」而不是严格的一行一行填。高度参差很大
  /// 时，按行填会因为要迁就本行最高的那张而留下大片空白；而「整理」这个
  /// 动作的意义就是把东西码整齐，紧凑比保持严格的左右顺序更重要。
  Future<void> tidyCards(
    String boardId, {
    int columns = 4,
    Map<String, double> heights = const {},
    double fallbackHeight = 150,
  }) async {
    final cards = await (db.select(db.cards)
          ..where(
            (c) =>
                c.boardId.equals(boardId) &
                c.deleted.equals(false) &
                c.archived.equals(false),
          ))
        .get();
    if (cards.isEmpty) return;

    final sorted = [...cards]..sort((a, b) {
      final dy = a.y.compareTo(b.y);
      return dy != 0 ? dy : a.x.compareTo(b.x);
    });

    const gapX = 24.0;
    const gapY = 24.0;
    final colWidth =
        sorted.map((c) => c.width).reduce((a, b) => a > b ? a : b) + gapX;

    // 每列当前堆到哪个 y。
    final columnBottom = List<double>.filled(columns, gapY);

    await db.transaction(() async {
      for (final card in sorted) {
        // 挑最短的一列。并列时取最左边那个，结果才是确定的——
        // 同样一批卡片整理两次必须得到同样的结果。
        var target = 0;
        for (var i = 1; i < columns; i++) {
          if (columnBottom[i] < columnBottom[target]) target = i;
        }

        final x = target * colWidth + gapX;
        final y = columnBottom[target];

        await db.emit(
          boardId: boardId,
          entity: Entity.card,
          entityId: card.id,
          field: CardF.x,
          value: x,
        );
        await db.emit(
          boardId: boardId,
          entity: Entity.card,
          entityId: card.id,
          field: CardF.y,
          value: y,
        );

        columnBottom[target] = y + (heights[card.id] ?? fallbackHeight) + gapY;
      }
    });
  }

  Future<double?> _maxCardZ(String boardId) async {
    final maxZ = db.cards.z.max();
    final row = await (db.selectOnly(db.cards)
          ..addColumns([maxZ])
          ..where(db.cards.boardId.equals(boardId) & db.cards.deleted.equals(false)))
        .getSingle();
    return row.read(maxZ);
  }

  // -------------------------------------------------------------------------
  // 标签
  // -------------------------------------------------------------------------

  /// 板内标签，按 sortOrder 排——这个顺序就是分组视图里列的顺序。
  Stream<List<TagRow>> watchTags(String boardId) =>
      (db.select(db.tags)
            ..where((t) => t.boardId.equals(boardId) & t.deleted.equals(false))
            ..orderBy([(t) => OrderingTerm.asc(t.sortOrder)]))
          .watch();

  /// 板内所有生效的卡片-标签关系。
  Stream<List<CardTagRow>> watchCardTags(String boardId) {
    final query = db.select(db.cardTags).join([
      innerJoin(db.cards, db.cards.id.equalsExp(db.cardTags.cardId)),
    ])..where(db.cards.boardId.equals(boardId) & db.cardTags.deleted.equals(false));

    return query.watch().map(
      (rows) => rows.map((r) => r.readTable(db.cardTags)).toList(),
    );
  }

  Future<String> createTag({
    required String boardId,
    required String name,
    String colorKey = kDefaultTagSwatch,
  }) async {
    final id = _uuid.v4();
    final order = fractionalIndex(before: await _maxTagOrder(boardId));

    await db.transaction(() async {
      for (final change in <(String, Object?)>[
        (TagF.name, name),
        (TagF.color, colorKey),
        (TagF.sortOrder, order),
      ]) {
        await db.emit(
          boardId: boardId,
          entity: Entity.tag,
          entityId: id,
          field: change.$1,
          value: change.$2,
        );
      }
    });
    return id;
  }

  Future<void> renameTag(String boardId, String tagId, String name) => db.emit(
    boardId: boardId,
    entity: Entity.tag,
    entityId: tagId,
    field: TagF.name,
    value: name,
  );

  Future<void> setTagColor(String boardId, String tagId, String colorKey) => db.emit(
    boardId: boardId,
    entity: Entity.tag,
    entityId: tagId,
    field: TagF.color,
    value: colorKey,
  );

  /// 删除标签。
  ///
  /// **只删标签本身，卡片一张不动**——失去这个标签的卡片变成「未分类」。
  /// 标签是分类手段，不是卡片的容器，删分类不该连内容一起带走。
  Future<void> deleteTag(String boardId, String tagId) => db.emit(
    boardId: boardId,
    entity: Entity.tag,
    entityId: tagId,
    field: TagF.deleted,
    value: true,
  );

  Future<void> reorderTag(String boardId, String tagId, {double? before, double? after}) =>
      db.emit(
        boardId: boardId,
        entity: Entity.tag,
        entityId: tagId,
        field: TagF.sortOrder,
        value: fractionalIndex(before: before, after: after),
      );

  /// 给卡片打上或摘掉一个标签。
  ///
  /// 关系 ID 由两端拼出，是确定性的：两台设备各自打同一个标签产生的是
  /// 同一条记录的两个 op，天然幂等，不会变成两条重复关系。
  /// 打勾／取消打勾。
  ///
  /// `touch: false`——打勾不算「内容改动」，不该让卡片在「最近修改」里
  /// 往上跳。和挪位置、折叠是一类操作。
  Future<void> toggleCardDone(String boardId, String cardId, bool done) =>
      setCardField(boardId, cardId, CardF.done, done, touch: false);

  /// 改卡片的开始时间或截止时间。传 null 表示清除。
  ///
  /// [touch] 默认为真：改排期是实打实的内容改动，该让卡片在「最近修改」
  /// 里往上跳——和挪位置那类纯视觉操作不一样。
  Future<void> setCardDate(
    String boardId,
    String cardId,
    String field,
    DateTime? at,
  ) {
    assert(field == CardF.start || field == CardF.due);
    return setCardField(
      boardId,
      cardId,
      field,
      at?.millisecondsSinceEpoch,
    );
  }

  /// 把一张卡片搬到另一块看板，**并清空它身上所有标签**。
  ///
  /// 标签是属于看板的：搬过去之后那些标签在新板上根本不存在，留着只会是
  /// 一堆对不上号的关系。所以一并打上墓碑，到了新板自己重新打。
  ///
  /// 附件和评论挂的是 cardId，跟着卡片自动就过去了，不用管。
  ///
  /// **不是删了重建。** 重建会丢掉整条改动历史，而且卡片换了 id 之后，
  /// 别的设备上还没同步过来的、针对这张卡的改动会落到一个不存在的卡上。
  /// 搬家只改 `board_id` 一个字段，op log 完整保留。
  ///
  /// 返回清掉了几个标签，给界面提示用。
  Future<int> moveCardToBoard({
    required String cardId,
    required String fromBoardId,
    required String toBoardId,
  }) async {
    if (fromBoardId == toBoardId) return 0;

    // 落在目标看板所有卡片的下面，和「在列底新建卡片」同一个规矩。
    // 保留原坐标的话，卡片可能正好压在新板已有的卡片上，也可能落在很远的
    // 空白处——搬过去却找不着，比排队难看更糟。
    final landing = await (db.select(db.cards)..where(
          (c) =>
              c.boardId.equals(toBoardId) &
              c.deleted.equals(false) &
              c.archived.equals(false),
        ))
        .get();
    final y = landing.isEmpty
        ? 40.0
        : landing.map((c) => c.y).reduce((a, b) => a > b ? a : b) + 170;
    final z = landing.isEmpty
        ? 1.0
        : landing.map((c) => c.z).reduce((a, b) => a > b ? a : b) + 1;

    final relations = await (db.select(db.cardTags)..where(
          (r) => r.cardId.equals(cardId) & r.deleted.equals(false),
        ))
        .get();

    await db.transaction(() async {
      // 卡片自己的 op 一律盖**新看板**的戳：op 上的 boardId 决定了一台还
      // 没见过这张卡的设备在建行时把它放进哪块板，写新板才是对的终态。
      for (final change in [
        (CardF.boardId, toBoardId),
        (CardF.x, 40.0),
        (CardF.y, y),
        (CardF.z, z),
        (CardF.updatedAt, DateTime.now().millisecondsSinceEpoch),
        // 标签都摘了，它会落进新看板的「未分类」。旧看板上排的位置在那边
        // 没有意义，清掉，让它和新卡片一样出现在最上面。
        (CardF.untaggedOrder, null),
      ]) {
        await db.emit(
          boardId: toBoardId,
          entity: Entity.card,
          entityId: cardId,
          field: change.$1,
          value: change.$2,
        );
      }

      // 标签关系盖**旧看板**的戳——被摘掉的是旧板上的标签，这条记录讲的
      // 是旧板上发生的事。
      for (final r in relations) {
        await db.emit(
          boardId: fromBoardId,
          entity: Entity.cardTag,
          entityId: r.id,
          field: CardTagF.deleted,
          value: true,
        );
      }
    });

    return relations.length;
  }

  /// 所有设了截止时间的卡片，只取判断超时要用的那几列。
  ///
  /// 看板列表页要在每块板上标出「有几张超时了」。超时与否取决于「现在
  /// 几点」，没法固化进 SQL——一条 `due < 1758...` 的查询在下一分钟就过期了。
  ///
  /// 所以这里只流式取出**排过期的卡片**（通常没几张），让调用方拿当前
  /// 时间在内存里算。每分钟重算一遍一个小列表，比每分钟重建一次数据库
  /// 查询流便宜得多，也不会让界面闪。
  Stream<List<DueCard>> watchDueCards() {
    final query = db.select(db.cards)
      ..where(
        (c) =>
            c.deleted.equals(false) &
            c.archived.equals(false) &
            c.due.isNotNull(),
      );

    return query.watch().map(
      (rows) => [
        for (final r in rows)
          DueCard(
            cardId: r.id,
            boardId: r.boardId,
            due: r.due!,
            done: r.done,
          ),
      ],
    );
  }

  Future<void> setCardTag(
    String boardId,
    String cardId,
    String tagId, {
    required bool on,
  }) => db.transaction(() async {
    await db.emit(
      boardId: boardId,
      entity: Entity.cardTag,
      entityId: cardTagId(cardId, tagId),
      field: CardTagF.deleted,
      value: !on,
    );
    // 新打上的标签，卡片出现在那一列的最上面——和「手动排序下新卡片
    // 放最上面」同一个规矩。关系是按 卡片:标签 拼的固定 id，摘掉再打回来
    // 是同一条记录；不清掉的话，它会带着很久以前的位置悄悄插回中间。
    if (on) {
      await db.emit(
        boardId: boardId,
        entity: Entity.cardTag,
        entityId: cardTagId(cardId, tagId),
        field: CardTagF.sortOrder,
        value: null,
      );
    }
  });

  /// 写入分组视图里的手动顺序，一次一批、在同一个事务里。
  ///
  /// [tagId] 为 null 的是「未分类」列。**不动 updatedAt**：挪一下位置不算
  /// 改了卡片，不然在「最近修改」排序下它会跳到最上面，改动记录里也会
  /// 多出一堆「改过」。
  Future<void> setManualOrders(
    String boardId,
    List<({String cardId, String? tagId, double order})> changes,
  ) async {
    if (changes.isEmpty) return;
    await db.transaction(() async {
      for (final c in changes) {
        final tagId = c.tagId;
        await db.emit(
          boardId: boardId,
          entity: tagId == null ? Entity.card : Entity.cardTag,
          entityId: tagId == null ? c.cardId : cardTagId(c.cardId, tagId),
          field: tagId == null ? CardF.untaggedOrder : CardTagF.sortOrder,
          value: c.order,
        );
      }
    });
  }

  // -------------------------------------------------------------------------
  // 搜索
  // -------------------------------------------------------------------------

  /// 跨看板搜索卡片。
  ///
  /// 用 `instr()` 而不是设计文档里写的 FTS5。理由是算过账：个人看板撑死
  /// 几千张卡片，扫两列文本是亚毫秒级；而 FTS5 要建虚拟表、要在 op 应用
  /// 路径上维护索引、要处理迁移。**为了测不出来的性能差异引入这些复杂度
  /// 不划算。** 真到几万张卡片时再换，届时这个方法的签名不用变。
  ///
  /// 用 instr 而不是 LIKE，是因为 **SQLite 的 LIKE 没有默认转义符**：
  /// 不加 ESCAPE 子句的话，用户搜 `%` 会匹配到所有卡片、搜 `_` 会匹配到
  /// 任意单字。instr 是纯粹的子串查找，没有通配符这回事。
  ///
  /// 子串匹配对中文也天然可用，不需要分词——FTS5 反而要专门配 trigram。
  Stream<List<SearchHit>> searchCards(String query, {String? boardId}) {
    final text = query.trim();
    if (text.isEmpty) return Stream.value(const []);

    return db
        .customSelect(
          'SELECT c.*, b.name AS b_name, b.color AS b_color '
          'FROM cards c JOIN boards b ON b.id = c.board_id '
          'WHERE c.deleted = 0 AND b.deleted = 0 '
          'AND (instr(c.title, ?) > 0 OR instr(c.body, ?) > 0) '
          'AND (? IS NULL OR c.board_id = ?) '
          'ORDER BY c.updated_at DESC LIMIT 200',
          variables: [
            Variable(text),
            Variable(text),
            Variable(boardId),
            Variable(boardId),
          ],
          readsFrom: {db.cards, db.boards},
        )
        .watch()
        .map(
          (rows) => [
            for (final r in rows)
              SearchHit(
                card: db.cards.map(r.data),
                boardName: r.read<String>('b_name'),
                boardColor: r.data['b_color'] as String?,
              ),
          ],
        );
  }


  /// 每张卡片的封面图：它的**第一张**图片附件。
  ///
  /// 「第一张」按添加时间算，和详情里附件的排列顺序一致——用户在详情里
  /// 看到排在最前的那张，就是画布上显示的那张，不会对不上。
  ///
  /// 只挑图片：文档类附件没有可看的缩略图，拿文件名当封面没有意义。
  Stream<Map<String, AttachmentRow>> watchCardCovers(String boardId) {
    final q = db.select(db.attachments).join([
      innerJoin(db.cards, db.cards.id.equalsExp(db.attachments.cardId)),
    ])
      ..where(
        db.cards.boardId.equals(boardId) &
            db.attachments.deleted.equals(false) &
            db.cards.deleted.equals(false) &
            db.attachments.mime.like('image/%') &
            // 评论里发的图不参与封面。少了这一句，封面就变成「这张卡片
            // 下最早的那张图」——发一条带图评论就可能把卡片的脸换掉，
            // 而想换回来只能去删那条评论。
            db.attachments.commentId.isNull(),
      )
      ..orderBy([OrderingTerm.asc(db.attachments.createdAt)]);

    return q.watch().map((rows) {
      final covers = <String, AttachmentRow>{};
      for (final r in rows) {
        final a = r.readTable(db.attachments);
        // 已经有了就不覆盖——排序是升序，先遇到的就是最早那张。
        covers.putIfAbsent(a.cardId, () => a);
      }
      return covers;
    });
  }


  /// 这块看板上检测到过并发改动的卡片。
  ///
  /// 只是个提示用的集合——卡片当前内容照旧由 LWW 决定，这里不影响任何
  /// 取值，只负责让界面能打个记号，提醒用户去看改动记录。
  Stream<Set<String>> watchConflictedCards(String boardId) {
    final q = db.select(db.conflicts)
      ..where((c) => c.boardId.equals(boardId));
    return q.watch().map((rows) => {for (final r in rows) r.entityId});
  }

  /// 这张卡片上哪些字段出过并发。
  Stream<Set<String>> watchCardConflicts(String cardId) {
    final q = db.select(db.conflicts)
      ..where((c) => c.entityId.equals(cardId));
    return q.watch().map((rows) => {for (final r in rows) r.field});
  }

  /// 清掉一张卡片上的并发记号（用户看过了）。
  ///
  /// 只清本机的——冲突记录本来就是本机数据，每台设备各自发现、各自清。
  Future<void> clearCardConflicts(String cardId) =>
      (db.delete(db.conflicts)..where((c) => c.entityId.equals(cardId))).go();

  /// 这张卡片的全部改动记录，最近的在前。
  ///
  /// **数据本来就存着**——底层是只增不删的操作日志，每条都记了哪台设备、
  /// 什么时候、把哪个字段改成了什么。这里只是把它读出来，没有任何新存储。
  ///
  /// 这是多设备离线各自修改后「到底谁的版本被留下了」唯一能查的地方：
  /// 字段级 LWW 只保留一个赢家，输掉的那份不会出现在卡片上，但它一直
  /// 在日志里。
  ///
  /// 只看内容类字段，不看坐标、层级、折叠这些——那些每拖一下就产生一条，
  /// 会把真正有意义的改动淹掉。
  Stream<List<CardChange>> watchCardChanges(String cardId) {
    // 只收「内容性」的改动。挪位置、调宽度、折叠这些不进来——它们量大、
    // 又没人回头想看，混进来会把真正的改动淹掉。
    //
    // 排期和搬家算内容改动：「这事什么时候截止」「它属于哪块板」都是
    // 回头会想查的东西。
    const interesting = {
      CardF.title,
      CardF.body,
      CardF.color,
      CardF.done,
      CardF.archived,
      CardF.start,
      CardF.due,
      CardF.boardId,
      kDeleted,
    };

    final q = db.select(db.ops)
      ..where(
        (o) =>
            o.entity.equals(Entity.card) &
            o.entityId.equals(cardId) &
            o.field.isIn(interesting.toList()),
      );

    return q.watch().map((rows) {
      // 每个字段当前的赢家：定序键最大的那条。和 applyOp 用的是同一把尺子。
      final winners = <String, OpRow>{};
      for (final r in rows) {
        final cur = winners[r.field];
        if (cur == null ||
            compareOpOrder(cur.seq, cur.localSeq, r.seq, r.localSeq) < 0) {
          winners[r.field] = r;
        }
      }

      final list = [
        for (final r in rows)
          CardChange(
            opId: r.opId,
            field: r.field,
            value: jsonDecode(r.valueJson),
            deviceId: r.deviceId,
            wallTs: r.wallTs,
            seq: r.seq,
            current: winners[r.field]?.opId == r.opId,
          ),
      ];

      // 按**定序键**倒序，不按 wallTs。
      //
      // 两个原因：一是设备时钟不可靠，跨设备按 wallTs 排会得出错误的
      // 先后；二是同一毫秒内的多次修改 wallTs 相同，而 Dart 的 sort
      // 不保证稳定，顺序会变——列表每次刷新都可能重排。
      //
      // 定序键是全局唯一且严格递增的，和「谁最终赢了」用的是同一把尺子，
      // 所以列表顺序和卡片上的实际内容永远对得上。wallTs 只用来显示。
      list.sort((a, b) {
        final ra = rows.firstWhere((r) => r.opId == a.opId);
        final rb = rows.firstWhere((r) => r.opId == b.opId);
        return compareOpOrder(rb.seq, rb.localSeq, ra.seq, ra.localSeq);
      });
      return list;
    });
  }

  /// 把某个字段恢复成历史上的某个值。
  ///
  /// 不是「回滚」——它产生一条**新的** op，值等于旧值。这样恢复本身也是
  /// 一次可追溯的改动，会同步给别的设备，也能再被恢复回去。
  Future<void> restoreCardValue(
    String boardId,
    String cardId,
    String field,
    Object? value,
  ) => setCardField(boardId, cardId, field, value);

  // -------------------------------------------------------------------------
  // 附件
  // -------------------------------------------------------------------------

  /// 某张卡片的附件，按添加时间正序。
  /// 卡片自己的附件。**不含评论里发的图**。
  ///
  /// 评论里的图混进来的话，每发一条带图评论附件区就多一个条目，很快就乱；
  /// 而且封面取的是「第一张图片附件」，评论里的图不该抢封面。
  Stream<List<AttachmentRow>> watchAttachments(String cardId) =>
      (db.select(db.attachments)
            ..where(
              (a) =>
                  a.cardId.equals(cardId) &
                  a.deleted.equals(false) &
                  a.commentId.isNull(),
            )
            ..orderBy([(a) => OrderingTerm.asc(a.createdAt)]))
          .watch();

  /// 这张卡片下每条评论各自带的图，按评论 ID 归好组。
  ///
  /// 一次查完再分组，比每条评论各查一次省得多——评论列表是按条渲染的。
  Stream<Map<String, List<AttachmentRow>>> watchCommentAttachments(
    String cardId,
  ) =>
      (db.select(db.attachments)
            ..where(
              (a) =>
                  a.cardId.equals(cardId) &
                  a.deleted.equals(false) &
                  a.commentId.isNotNull(),
            )
            ..orderBy([(a) => OrderingTerm.asc(a.createdAt)]))
          .watch()
          .map((rows) {
            final map = <String, List<AttachmentRow>>{};
            for (final r in rows) {
              map.putIfAbsent(r.commentId!, () => []).add(r);
            }
            return map;
          });

  /// 把一个已经导入本地缓存的文件挂到卡片上。
  ///
  /// 只写 op，**不碰网络**——离线时加附件必须立刻可用，上传是后台的事。
  Future<String> addAttachment({
    required String boardId,
    required String cardId,
    required String hash,
    required String filename,
    required int size,
    required String mime,
    String? thumbHash,
    /// 挂到某条评论上而不是卡片本身。评论里发的图走这里。
    String? commentId,
  }) async {
    final id = _uuid.v4();
    await db.transaction(() async {
      for (final change in <(String, Object?)>[
        (AttachmentF.cardId, cardId),
        (AttachmentF.commentId, commentId),
        (AttachmentF.hash, hash),
        (AttachmentF.thumbHash, thumbHash),
        (AttachmentF.filename, filename),
        (AttachmentF.size, size),
        (AttachmentF.mime, mime),
        (AttachmentF.createdAt, DateTime.now().millisecondsSinceEpoch),
      ]) {
        await db.emit(
          boardId: boardId,
          entity: Entity.attachment,
          entityId: id,
          field: change.$1,
          value: change.$2,
        );
      }
    });
    return id;
  }

  /// 删除附件。走墓碑，**不删磁盘上的文件**——同一份内容可能还挂在别的
  /// 卡片上，而且服务端的回收是延迟 30 天的，这期间还能后悔。
  Future<void> deleteAttachment(String boardId, String attachmentId) => db.emit(
    boardId: boardId,
    entity: Entity.attachment,
    entityId: attachmentId,
    field: AttachmentF.deleted,
    value: true,
  );

  /// 每张卡片的附件数，用于画布上的角标。
  Stream<Map<String, int>> watchAttachmentCounts(String boardId) {
    final count = db.attachments.id.count();
    final query =
        db.selectOnly(db.attachments).join([
            innerJoin(db.cards, db.cards.id.equalsExp(db.attachments.cardId)),
          ])
          ..addColumns([db.attachments.cardId, count])
          ..where(
            db.cards.boardId.equals(boardId) &
                db.attachments.deleted.equals(false) &
                // 回形针角标只数卡片自己的附件。评论里的图已经被评论
                // 角标代表了，再数一遍就是同一件事报两次。
                db.attachments.commentId.isNull(),
          )
          ..groupBy([db.attachments.cardId]);

    return query.watch().map(
      (rows) => {
        for (final r in rows) r.read(db.attachments.cardId)!: r.read(count) ?? 0,
      },
    );
  }

  // -------------------------------------------------------------------------
  // 评论
  // -------------------------------------------------------------------------

  /// 某张卡片的评论，按发表时间正序。
  Stream<List<CommentRow>> watchComments(String cardId) =>
      (db.select(db.comments)
            ..where((c) => c.cardId.equals(cardId) & c.deleted.equals(false))
            ..orderBy([(c) => OrderingTerm.asc(c.createdAt)]))
          .watch();

  /// 发表一条评论，返回它的 ID。
  ///
  /// 评论**只增不改**：发表后不能编辑，想改就删了重发。因此评论天然没有
  /// 冲突，不需要参与 LWW——不存在两端同时修改同一条评论的情况。
  /// 发一条评论。
  ///
  /// [createdAt] 只给导入用：从别处搬进来的评论要保留它原本的时间，
  /// 否则几年的讨论会全部挤成「刚刚」。正常发表时不传。
  Future<String> addComment(
    String boardId,
    String cardId,
    String body, {
    int? createdAt,
    /// 跟着这条评论一起发出去的图，必须是**已经导入本地缓存**的。
    ///
    /// 和评论在同一个事务里落库：评论是只增不改的，图只能在发表那一刻
    /// 带上。拆成两步的话，中间失败就会留下一条没有图的评论，而评论
    /// 又改不了。
    List<ImportedFile> images = const [],
  }) async {
    final id = _uuid.v4();
    final now = createdAt ?? DateTime.now().millisecondsSinceEpoch;

    await db.transaction(() async {
      for (final change in <(String, Object?)>[
        (CommentF.cardId, cardId),
        (CommentF.body, body),
        (CommentF.createdAt, now),
      ]) {
        await db.emit(
          boardId: boardId,
          entity: Entity.comment,
          entityId: id,
          field: change.$1,
          value: change.$2,
        );
      }

      for (final image in images) {
        final attachmentId = _uuid.v4();
        for (final change in <(String, Object?)>[
          (AttachmentF.cardId, cardId),
          (AttachmentF.commentId, id),
          (AttachmentF.hash, image.hash),
          (AttachmentF.thumbHash, image.thumbHash),
          (AttachmentF.filename, image.filename),
          (AttachmentF.size, image.size),
          (AttachmentF.mime, image.mime),
          (AttachmentF.createdAt, now),
        ]) {
          await db.emit(
            boardId: boardId,
            entity: Entity.attachment,
            entityId: attachmentId,
            field: change.$1,
            value: change.$2,
          );
        }
      }
    });
    return id;
  }

  /// 删评论。**连它带的图一起删掉。**
  ///
  /// 走墓碑，磁盘上的文件不动——同一份内容可能还挂在别处，而且服务端的
  /// 回收延迟 30 天，这期间还能后悔。
  Future<void> deleteComment(String boardId, String commentId) async {
    final images = await (db.select(db.attachments)..where(
          (a) => a.commentId.equals(commentId) & a.deleted.equals(false),
        ))
        .get();

    await db.transaction(() async {
      for (final image in images) {
        await db.emit(
          boardId: boardId,
          entity: Entity.attachment,
          entityId: image.id,
          field: AttachmentF.deleted,
          value: true,
        );
      }
      await db.emit(
        boardId: boardId,
        entity: Entity.comment,
        entityId: commentId,
        field: CommentF.deleted,
        value: true,
      );
    });
  }

  /// 每张卡片的评论数，用于画布上的角标。
  Stream<Map<String, int>> watchCommentCounts(String boardId) {
    final count = db.comments.id.count();
    final query =
        db.selectOnly(db.comments).join([
            innerJoin(db.cards, db.cards.id.equalsExp(db.comments.cardId)),
          ])
          ..addColumns([db.comments.cardId, count])
          ..where(
            db.cards.boardId.equals(boardId) & db.comments.deleted.equals(false),
          )
          ..groupBy([db.comments.cardId]);

    return query.watch().map(
      (rows) => {
        for (final r in rows) r.read(db.comments.cardId)!: r.read(count) ?? 0,
      },
    );
  }

  Future<double?> _maxTagOrder(String boardId) async {
    final maxOrder = db.tags.sortOrder.max();
    final row = await (db.selectOnly(db.tags)
          ..addColumns([maxOrder])
          ..where(db.tags.boardId.equals(boardId) & db.tags.deleted.equals(false)))
        .getSingle();
    return row.read(maxOrder);
  }
}
