import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../board/board_search.dart';
import '../board/done_filter.dart';
import '../board/done_filter_button.dart';
import '../../data/database.dart';
import '../../providers.dart';
import '../card/card_detail_dialog.dart';
import '../card/due_badge.dart';
import '../card/move_card_dialog.dart';
import '../tags/card_tag_picker.dart';
import '../responsive.dart';
import '../attachment_image.dart';
import '../done_box.dart';
import '../theme/app_theme.dart';
import 'group_sort.dart';
import 'manual_order.dart';

export 'group_sort.dart' show GroupSort;

/// 分组视图 —— 按标签自动分列的**透视图**。
///
/// 看板里有多少个标签就有多少列，不需要挑；末尾固定一列「未分类」。
///
/// **卡片在这里不能拖。** 这不是阉割，是分工：画布是唯一的编辑主场，
/// 这里是俯瞰的地方。少了拖拽，也就不需要「拖到别的列 = 改标签」那套
/// 语义，以及列内的手动排序字段。
///
/// 但不能拖 ≠ 只读——点开能编辑、能改标签、能在列顶新建卡片。
class GroupedView extends ConsumerStatefulWidget {
  final String boardId;

  /// 板内搜索。这里是**过滤**而不是像画布那样淡化：
  /// 列表里位置不承载信息，留一堆灰条只会让人多滑几屏。
  final BoardSearch search;

  /// 按完成状态筛选。同样是过滤。
  final DoneFilter doneFilter;
  final VoidCallback onCycleDoneFilter;

  const GroupedView({
    super.key,
    required this.boardId,
    this.search = BoardSearch.none,
    this.doneFilter = DoneFilter.all,
    required this.onCycleDoneFilter,
  });

  @override
  ConsumerState<GroupedView> createState() => _GroupedViewState();
}

class _GroupedViewState extends ConsumerState<GroupedView> {
  bool _showEmpty = false;

  /// 刚写出去、数据库还没回过来的手动顺序。
  ///
  /// 写库到界面收到新数据之间隔着一两帧。切到「手动」那一下尤其要命：
  /// 排序方式已经变了、起点顺序还没到，这一两帧里整列会按「没排过」的
  /// 规矩乱排一下再跳回来——就是闪。所以写的同时先在这里记一份，界面
  /// 优先用它；对应的数据流一回来（数据就是我们刚写的那些）就清掉。
  ///
  /// 分成两份，因为它们从两条不同的数据流回来：有标签的列走卡片—标签
  /// 关系，「未分类」走卡片本身。
  final Map<String, double> _pendingTagOrders = {};
  final Map<String, double> _pendingUntagged = {};
  Map<String, double>? _tagOrdersSeen;
  List<CardRow>? _cardsSeen;

  final _pageController = PageController();
  int _page = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final k = theme.kanban;

    final cards =
        ref.watch(canvasCardsProvider(widget.boardId)).value ?? const [];
    final tags = ref.watch(boardTagsProvider(widget.boardId)).value ?? const [];
    final cardTags =
        ref.watch(cardTagMapProvider(widget.boardId)).value ??
        const <String, List<String>>{};
    final tagOrders =
        ref.watch(cardTagOrdersProvider(widget.boardId)).value ??
        const <String, double>{};
    final commentCounts =
        ref.watch(commentCountsProvider(widget.boardId)).value ?? const {};
    final covers =
        ref.watch(cardCoversProvider(widget.boardId)).value ??
        const <String, AttachmentRow>{};
    final sort =
        ref.watch(groupSortsProvider)[widget.boardId] ?? GroupSort.updated;

    // 数据流回来了，说明刚写的已经落库，临时记的那份可以扔了。
    if (!identical(tagOrders, _tagOrdersSeen)) {
      _tagOrdersSeen = tagOrders;
      _pendingTagOrders.clear();
    }
    if (!identical(cards, _cardsSeen)) {
      _cardsSeen = cards;
      _pendingUntagged.clear();
    }

    final compact = isCompact(context);
    bool isVisible(CardRow c) =>
        widget.search.matches(c) &&
        widget.doneFilter.accepts(cardIsDone: c.done);
    final columns = _buildColumns(
      cards,
      tags,
      cardTags,
      sort: sort,
      tagOrders: tagOrders,
      isVisible: isVisible,
    );
    final visible = _showEmpty
        ? columns
        : columns.where((c) => c.cards.isNotEmpty).toList();

    void move(_ColumnData column, CardRow card, {required bool up}) => _move(
      columns,
      column,
      card,
      up: up,
      sort: sort,
      tagOrders: tagOrders,
      isVisible: isVisible,
    );

    return Column(
      children: [
        _toolbar(
          theme,
          k,
          hiddenCount: columns.length - visible.length,
          sort: sort,
          onSort: (s) => _setSort(s, from: sort, columns: columns),
        ),
        if (compact && tags.isNotEmpty && visible.isNotEmpty)
          _ColumnTabs(
            columns: visible,
            current: _page.clamp(0, visible.length - 1),
            onTap: (i) => _pageController.animateToPage(
              i,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
            ),
          ),
        // 没有标签时给一条细提示，但**不挡住卡片**。
        //
        // 原来这里是整屏的提示，把「未分类」那一列连同里面所有卡片一起
        // 顶掉了——用户看到的是「分组视图里我的卡片全没了」。分组视图的
        // 本职是展示卡片，没有标签只是「只有一列」，不是「没有内容」。
        if (tags.isEmpty) _NoTagsHint(boardId: widget.boardId),
        Expanded(
          child: compact
              // 手机上整屏一列、左右滑动切换。横向滚一条窄柱在小屏上
              // 又难看又难点。
              ? PageView.builder(
                  controller: _pageController,
                  onPageChanged: (i) => setState(() => _page = i),
                  itemCount: visible.length,
                  itemBuilder: (context, i) => Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
                    child: _Column(
                      boardId: widget.boardId,
                      column: visible[i],
                      cardTags: cardTags,
                      tagById: {for (final t in tags) t.id: t},
                      commentCounts: commentCounts,
                      covers: covers,
                      onMove: move,
                      showHeader: false,
                      fullWidth: true,
                    ),
                  ),
                )
              : ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
                  itemCount: visible.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 14),
                  itemBuilder: (context, i) => _Column(
                    boardId: widget.boardId,
                    column: visible[i],
                    cardTags: cardTags,
                    tagById: {for (final t in tags) t.id: t},
                    commentCounts: commentCounts,
                    covers: covers,
                    onMove: move,
                  ),
                ),
        ),
      ],
    );
  }

  Widget _toolbar(
    ThemeData theme,
    KanbanColors k, {
    required int hiddenCount,
    required GroupSort sort,
    required ValueChanged<GroupSort> onSort,
  }) {
    return Container(
      // 三个视图的工具条内边距要一致（16/8）——切换视图时高度一变，
      // 下面整块内容会跟着跳一下。
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: k.hairline)),
      ),
      child: Row(
        children: [
          if (!isCompact(context))
            Text(
              '卡片不能在这里拖动，摆位置去画布',
              style: theme.textTheme.labelSmall?.copyWith(
                color: k.cardBody.withValues(alpha: 0.75),
              ),
            ),
          const Spacer(),
          if (hiddenCount > 0)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                '隐藏了 $hiddenCount 个空列',
                style: theme.textTheme.labelSmall?.copyWith(color: k.cardBody),
              ),
            ),
          TextButton.icon(
            onPressed: () => setState(() => _showEmpty = !_showEmpty),
            icon: Icon(
              _showEmpty
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 15,
            ),
            label: Text(_showEmpty ? '隐藏空列' : '显示空列'),
            style: TextButton.styleFrom(
              foregroundColor: k.cardBody,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
          ),
          const SizedBox(width: 8),
          DoneFilterButton(
            value: widget.doneFilter,
            onTap: widget.onCycleDoneFilter,
          ),
          const SizedBox(width: 4),
          PopupMenuButton<GroupSort>(
            tooltip: '列内排序方式',
            initialValue: sort,
            onSelected: onSort,
            itemBuilder: (_) => [
              for (final s in GroupSort.values)
                PopupMenuItem(value: s, child: Text(s.label)),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.sort, size: 15, color: k.cardBody),
                  const SizedBox(width: 5),
                  Text(
                    sort.label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: k.cardBody,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 把卡片分进各列。
  ///
  /// 一张卡片有多个标签时，会**在每个对应列里各出现一份**——是同一张卡，
  /// 改一处处处变。这样信息不丢，代价是同一张卡会看到多次，所以卡片上
  /// 会标出它还属于哪些列。
  List<_ColumnData> _buildColumns(
    List<CardRow> cards,
    List<TagRow> tags,
    Map<String, List<String>> cardTags, {
    required GroupSort sort,
    required Map<String, double> tagOrders,
    required bool Function(CardRow) isVisible,
  }) {
    _ColumnData column(TagRow? tag, Iterable<CardRow> members) {
      final orderOf = _orderOf(tag?.id, tagOrders);
      final all = sort == GroupSort.manual
          ? sortManually(members, orderOf)
          : _sorted(members, sort);
      // 挪动作用在哪个顺序上：排过的列就是手动顺序；从没排过的列，
      // 切过去时以眼下看到的顺序为起点（seed），挪动也就照着它算。
      final seeds = sort == GroupSort.manual ? null : seedColumn(all, orderOf);
      return _ColumnData(
        tag: tag,
        cards: all.where(isVisible).toList(),
        all: all,
        manual: seeds != null ? all : sortManually(members, orderOf),
        seeds: seeds,
        isVisible: isVisible,
      );
    }

    return [
      for (final tag in tags)
        column(
          tag,
          cards.where((c) => (cardTags[c.id] ?? const []).contains(tag.id)),
        ),
      column(null, cards.where((c) => (cardTags[c.id] ?? const []).isEmpty)),
    ];
  }

  /// 某一列里，一张卡的手动序号。刚写出去、还没回来的优先。
  double? Function(CardRow) _orderOf(
    String? tagId,
    Map<String, double> tagOrders,
  ) {
    if (tagId == null) {
      return (c) => _pendingUntagged[c.id] ?? c.untaggedOrder;
    }
    return (c) {
      final key = cardTagId(c.id, tagId);
      return _pendingTagOrders[key] ?? tagOrders[key];
    };
  }

  List<CardRow> _sorted(Iterable<CardRow> cards, GroupSort sort) {
    final list = cards.toList();
    list.sort(switch (sort) {
      // 刚动过的排最上面，这是最常用的
      GroupSort.updated => (a, b) => b.updatedAt.compareTo(a.updatedAt),
      GroupSort.created => (a, b) => b.createdAt.compareTo(a.createdAt),
      // 保持和画布上的空间对应感：从上到下、从左到右
      GroupSort.position => (a, b) {
        final dy = a.y.compareTo(b.y);
        return dy != 0 ? dy : a.x.compareTo(b.x);
      },
      GroupSort.title => (a, b) => a.title.compareTo(b.title),
      // 最紧的排最上面；没排期的一律沉底，不然「没截止」会被当成
      // 「截止在 1970 年」排到最前面去。
      GroupSort.due => (a, b) => switch ((a.due, b.due)) {
        (null, null) => 0,
        (null, _) => 1,
        (_, null) => -1,
        (final x?, final y?) => x.compareTo(y),
      },
      // 手动排序不走这里，见 _buildColumns。
      GroupSort.manual => (a, b) => 0,
    });
    return list;
  }

  /// 换排序方式。切到「手动」时，先给从没排过的列定下起点。
  Future<void> _setSort(
    GroupSort to, {
    required GroupSort from,
    required List<_ColumnData> columns,
  }) async {
    if (to == from) return;
    if (to == GroupSort.manual) {
      await _write([
        for (final column in columns)
          for (final e in (column.seeds ?? const <String, double>{}).entries)
            (cardId: e.key, tagId: column.tag?.id, order: e.value),
      ]);
    }
    ref.read(groupSortsProvider.notifier).set(widget.boardId, to);
  }

  /// 上移 / 下移一格。
  ///
  /// 不在「手动」排序时，顺带切过去：先把所有从没排过的列按眼下看到的
  /// 顺序定下来，再挪这一张。这样切换前后，除了被挪的这张，什么都不动。
  Future<void> _move(
    List<_ColumnData> columns,
    _ColumnData column,
    CardRow card, {
    required bool up,
    required GroupSort sort,
    required Map<String, double> tagOrders,
    required bool Function(CardRow) isVisible,
  }) async {
    final switching = sort != GroupSort.manual;
    final tagId = column.tag?.id;
    final base = _orderOf(tagId, tagOrders);
    final seeds = column.seeds;
    final updates = moveOneStep(
      column: column.manual,
      orderOf: seeds == null ? base : (c) => seeds[c.id] ?? base(c),
      cardId: card.id,
      up: up,
      isVisible: isVisible,
    );
    if (updates.isEmpty) return;

    await _write([
      if (switching)
        for (final other in columns)
          if (!identical(other, column))
            for (final e in (other.seeds ?? const <String, double>{}).entries)
              (cardId: e.key, tagId: other.tag?.id, order: e.value),
      // 这一列：起点（如果有）叠上这次挪动。
      for (final e in {...?seeds, ...updates}.entries)
        (cardId: e.key, tagId: tagId, order: e.value),
    ]);

    if (!switching) return;
    ref.read(groupSortsProvider.notifier).set(widget.boardId, GroupSort.manual);
    if (!mounted) return;
    // 排序方式在工具条上悄悄变了，说一句，免得用户以为自己点错了什么。
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('已切换到「手动」排序，以后这块看板都按你排的顺序显示'),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 3),
      ),
    );
  }

  /// 写顺序：先记在本地让界面立刻按新顺序画，再落库。
  Future<void> _write(
    List<({String cardId, String? tagId, double order})> changes,
  ) async {
    if (changes.isEmpty) return;
    setState(() {
      for (final c in changes) {
        if (c.tagId == null) {
          _pendingUntagged[c.cardId] = c.order;
        } else {
          _pendingTagOrders[cardTagId(c.cardId, c.tagId!)] = c.order;
        }
      }
    });
    await ref.read(repositoryProvider).setManualOrders(widget.boardId, changes);
  }
}

class _ColumnData {
  /// null 表示「未分类」列。
  final TagRow? tag;

  /// 显示出来的卡片（按当前排序，并经过搜索、完成状态过滤）。
  final List<CardRow> cards;

  /// 整列，按当前排序，没过滤。
  final List<CardRow> all;

  /// 「上移」「下移」作用在这个顺序上：排过的列是手动顺序，从没排过的列
  /// 是眼下看到的顺序（切过去时它就是起点）。
  final List<CardRow> manual;

  /// 切到「手动」时要给这一列写的起点序号；null 表示不用写（已经排过，
  /// 或者本来就在手动排序下）。
  final Map<String, double>? seeds;

  final bool Function(CardRow) isVisible;

  const _ColumnData({
    required this.tag,
    required this.cards,
    required this.all,
    required this.manual,
    required this.seeds,
    required this.isVisible,
  });

  /// 在用户看得见的范围里，这张卡上面 / 下面还有没有卡可以越过。
  bool canMove(CardRow card, {required bool up}) {
    final i = manual.indexWhere((c) => c.id == card.id);
    if (i < 0) return false;
    if (up) {
      for (var j = i - 1; j >= 0; j--) {
        if (isVisible(manual[j])) return true;
      }
    } else {
      for (var j = i + 1; j < manual.length; j++) {
        if (isVisible(manual[j])) return true;
      }
    }
    return false;
  }
}

class _Column extends ConsumerWidget {
  final String boardId;
  final _ColumnData column;
  final Map<String, List<String>> cardTags;
  final Map<String, TagRow> tagById;
  final Map<String, int> commentCounts;
  final Map<String, AttachmentRow> covers;

  /// 卡片菜单里的「上移」「下移」。
  final void Function(_ColumnData column, CardRow card, {required bool up})
  onMove;

  /// 手机上列名显示在顶部的标签条里，列自己就不用再画一遍标题。
  final bool showHeader;

  /// 整屏宽度（手机的翻页模式）而不是固定 286。
  final bool fullWidth;

  const _Column({
    required this.boardId,
    required this.column,
    required this.cardTags,
    required this.tagById,
    required this.commentCounts,
    required this.covers,
    required this.onMove,
    this.showHeader = true,
    this.fullWidth = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final k = theme.kanban;
    final tag = column.tag;
    final accent = tag == null ? k.cardBody : k.accent(tag.color);

    return SizedBox(
      width: fullWidth ? double.infinity : 286,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showHeader)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 0, 10),
              child: Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      tag?.name ?? '未分类',
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tag == null ? k.cardBody : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${column.cards.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: k.cardBody,
                    ),
                  ),
                  const Spacer(),
                  Tooltip(
                    message: tag == null
                        ? '新建一张不带标签的卡片'
                        : '新建卡片并打上「${tag.name}」',
                    child: InkWell(
                      onTap: () => _createCard(context, ref),
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.add, size: 17, color: k.cardBody),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: column.cards.isEmpty
                ? _EmptyColumn(accent: accent)
                : ListView.separated(
                    padding: EdgeInsets.zero,
                    itemCount: column.cards.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 9),
                    itemBuilder: (context, i) {
                      final card = column.cards[i];
                      // 这张卡还挂在哪些别的列上——同一张卡会在多列出现，
                      // 不标出来会让人以为是重复的卡片。
                      final others = [
                        for (final id in cardTags[card.id] ?? const <String>[])
                          if (id != tag?.id && tagById[id] != null)
                            tagById[id]!,
                      ];
                      return _GroupedCardTile(
                        boardId: boardId,
                        card: card,
                        otherTags: others,
                        commentCount: commentCounts[card.id] ?? 0,
                        cover: covers[card.id],
                        onMoveUp: column.canMove(card, up: true)
                            ? () => onMove(column, card, up: true)
                            : null,
                        onMoveDown: column.canMove(card, up: false)
                            ? () => onMove(column, card, up: false)
                            : null,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _createCard(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(repositoryProvider);
    final id = await repo.createCardBelowAll(
      boardId: boardId,
      tagId: column.tag?.id,
    );
    if (!context.mounted) return;
    // 新建后直接开详情：这里没有画布上那种"原地改标题"的位置感，
    // 弹窗才是自然的落点。
    await showCardDetail(context, boardId, id);
  }
}

class _EmptyColumn extends StatelessWidget {
  final Color accent;

  const _EmptyColumn({required this.accent});

  @override
  Widget build(BuildContext context) {
    final k = Theme.of(context).kanban;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: k.hairline),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Center(
        child: Text(
          '这一列还是空的',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: k.cardBody.withValues(alpha: 0.6),
          ),
        ),
      ),
    );
  }
}

class _GroupedCardTile extends ConsumerWidget {
  final String boardId;
  final CardRow card;
  final List<TagRow> otherTags;
  final int commentCount;

  /// 封面图（第一张图片附件）。
  final AttachmentRow? cover;

  /// 在这一列里上移 / 下移一格。null 表示已经到顶 / 到底，菜单项置灰。
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;

  const _GroupedCardTile({
    required this.boardId,
    required this.card,
    required this.otherTags,
    required this.commentCount,
    required this.cover,
    required this.onMoveUp,
    required this.onMoveDown,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final k = theme.kanban;
    // 分组视图里的卡片没有折叠状态，有图就显示。
    final coverHash = cover?.thumbHash ?? cover?.hash;

    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final stripe = card.done
        ? k.doneStripe
        : dueStripeColor(k, cardDeadlineStatus(card, now));

    return Material(
      // 和画布上一样：完成的卡片一律淡红色，盖掉本来的颜色。
      color: card.done ? k.doneSurface : k.cardSurface(card.color),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: () => showCardDetail(context, boardId, card.id),
        borderRadius: BorderRadius.circular(9),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: card.done ? k.doneBorder : k.cardBorder),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Stack(
              children: [
                // 和画布上一样的色条——同一张卡片在两个视图里必须长一个样。
                if (stripe != null)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    child: Container(width: 4, color: stripe),
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    stripe != null ? 13 : 11,
                    9,
                    7,
                    9,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DoneBox(
                            done: card.done,
                            onTap: () => ref
                                .read(repositoryProvider)
                                .toggleCardDone(boardId, card.id, !card.done),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              card.title.isEmpty ? '未命名' : card.title,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: card.title.isEmpty
                                    ? k.cardBody.withValues(alpha: 0.6)
                                    : k.cardTitle,
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                                height: 1.35,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 22,
                            height: 20,
                            child: PopupMenuButton<String>(
                              tooltip: '',
                              padding: EdgeInsets.zero,
                              iconSize: 15,
                              icon: Icon(
                                Icons.more_horiz,
                                color: k.cardBody.withValues(alpha: 0.7),
                              ),
                              itemBuilder: (_) => [
                                const PopupMenuItem(
                                  value: 'detail',
                                  child: Text('打开详情'),
                                ),
                                const PopupMenuItem(
                                  value: 'tags',
                                  child: Text('改标签'),
                                ),
                                // 只在这一列里挪。同一张卡在别的列里的位置不受影响。
                                PopupMenuItem(
                                  value: 'up',
                                  enabled: onMoveUp != null,
                                  child: const Text('上移'),
                                ),
                                PopupMenuItem(
                                  value: 'down',
                                  enabled: onMoveDown != null,
                                  child: const Text('下移'),
                                ),
                                const PopupMenuItem(
                                  value: 'move',
                                  child: Text('搬到别的看板…'),
                                ),
                                const PopupMenuDivider(),
                                const PopupMenuItem(
                                  value: 'archive',
                                  child: Text('收进干草仓库'),
                                ),
                              ],
                              onSelected: (a) => _onMenu(context, ref, a),
                            ),
                          ),
                        ],
                      ),
                      if (coverHash != null) ...[
                        const SizedBox(height: 7),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: AttachmentImage(
                            hash: coverHash,
                            fit: BoxFit.fitWidth,
                            placeholderHeight: 84,
                          ),
                        ),
                      ],
                      if (card.body.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Text(
                            card.body,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: k.cardBody,
                              fontSize: 12,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                      if (otherTags.isNotEmpty ||
                          commentCount > 0 ||
                          card.due != null) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 4,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (card.due != null) DueBadge(card: card),
                                  for (final t in otherTags)
                                    Tooltip(
                                      message: '这张卡片也在「${t.name}」列里',
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: k
                                              .accent(t.color)
                                              .withValues(
                                                alpha: k.isDark ? 0.22 : 0.16,
                                              ),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          t.name,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: k.accent(t.color),
                                                fontWeight: FontWeight.w600,
                                                fontSize: 10,
                                              ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (commentCount > 0) ...[
                              Icon(
                                Icons.mode_comment_outlined,
                                size: 12,
                                color: k.cardBody.withValues(alpha: 0.75),
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '$commentCount',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: k.cardBody.withValues(alpha: 0.75),
                                  fontSize: 10.5,
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _onMenu(
    BuildContext context,
    WidgetRef ref,
    String action,
  ) async {
    switch (action) {
      case 'detail':
        await showCardDetail(context, boardId, card.id);
      case 'tags':
        await showCardTagPicker(context, ref, boardId, card.id);
      case 'up':
        onMoveUp?.call();
      case 'down':
        onMoveDown?.call();
      case 'move':
        await moveCardFrom(context, ref, cardId: card.id, boardId: boardId);
      case 'archive':
        await ref.read(repositoryProvider).archiveCard(boardId, card.id);
    }
  }
}

class _NoTagsHint extends ConsumerWidget {
  final String boardId;

  const _NoTagsHint({required this.boardId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final k = theme.kanban;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
      decoration: BoxDecoration(
        color: k.hairline.withValues(alpha: 0.3),
        border: Border(bottom: BorderSide(color: k.hairline)),
      ),
      child: Row(
        children: [
          Icon(Icons.label_outline, size: 15, color: k.cardBody),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '这个看板还没有标签，所以只有「未分类」一列。'
              '分组视图按标签分列，有多少标签就有多少列。',
              style: theme.textTheme.bodySmall?.copyWith(color: k.cardBody),
            ),
          ),
          Builder(
            builder: (context) => TextButton.icon(
              onPressed: () => Scaffold.of(context).openEndDrawer(),
              icon: const Icon(Icons.label_outline, size: 15),
              label: const Text('管理标签'),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
          ),
        ],
      ),
    );
  }
}

/// 手机上的列名标签条。
///
/// 翻页模式下每屏只看得见一列，没有这条就不知道自己在哪一列、
/// 也不知道总共有几列。
class _ColumnTabs extends StatelessWidget {
  final List<_ColumnData> columns;
  final int current;
  final ValueChanged<int> onTap;

  const _ColumnTabs({
    required this.columns,
    required this.current,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final k = theme.kanban;

    return Container(
      height: 42,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: k.hairline)),
      ),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        itemCount: columns.length,
        itemBuilder: (context, i) {
          final column = columns[i];
          final selected = i == current;
          final accent = column.tag == null
              ? k.cardBody
              : k.accent(column.tag!.color);

          return InkWell(
            onTap: () => onTap(i),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: selected ? accent : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    column.tag?.name ?? '未分类',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: selected ? null : k.cardBody,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${column.cards.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: k.cardBody,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
