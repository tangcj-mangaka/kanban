import 'package:shared/shared.dart';

import '../../data/database.dart';

/// 分组视图「手动」排序的规则。纯函数，不碰数据库，方便单独测。
///
/// 每张卡在每一列里有一个序号，越小越靠上；null 表示**没手动排过**。
///
/// 没排过的一律在最上面，按创建时间新的在前。这一条同时管了两件事：
/// - 用户要的「新加的卡片放最上面」——新卡片还没有序号，自然在顶上
/// - 新打上某个标签的卡片，在那一列里也出现在最上面
///
/// 序号只在真的挪动时才写，而且尽量只写被挪的那一张（插到两个邻居中间）。

/// 一列卡片在「手动」排序下的显示顺序。
List<CardRow> sortManually(
  Iterable<CardRow> cards,
  double? Function(CardRow card) orderOf,
) {
  final list = cards.toList();
  list.sort((a, b) {
    final oa = orderOf(a);
    final ob = orderOf(b);
    if (oa == null && ob == null) return b.createdAt.compareTo(a.createdAt);
    if (oa == null) return -1;
    if (ob == null) return 1;
    final byOrder = oa.compareTo(ob);
    // 序号一样（两台设备碰巧插进了同一个缝）时也得有个确定的先后，
    // 不然两台设备上同一列的顺序会不一样。
    return byOrder != 0 ? byOrder : a.id.compareTo(b.id);
  });
  return list;
}

/// 刚切到「手动」时，这一列的起点。
///
/// 用户说的「以当时看到的顺序为起点」：[displayed] 就是切换前的那个排序
/// 排出来的整列。只给**从来没手动排过**的列定起点——排过的列，说明用户
/// 以前在这里排过，切回来应该看到他当初排的样子，不能拿别的排序盖掉。
///
/// 返回 null 表示这一列不用动。
Map<String, double>? seedColumn(
  List<CardRow> displayed,
  double? Function(CardRow card) orderOf,
) {
  if (displayed.isEmpty) return null;
  if (displayed.any((c) => orderOf(c) != null)) return null;
  return {
    for (var i = 0; i < displayed.length; i++) displayed[i].id: i.toDouble(),
  };
}

/// 把 [cardId] 往上（[up]）或往下挪一格，要写哪些序号。key 是卡片 ID。
///
/// [column] 是**整列**（没经过搜索、完成状态过滤）按手动顺序排好的结果；
/// [isVisible] 是用户眼下看得见哪些。「一格」指的是越过**看得见的**下一张：
/// 筛选着「未完成」时往上挪，应该越过上面那张看得见的卡，而不是越过一张
/// 被藏起来的、用户根本不知道在那儿的卡。
///
/// 已经在顶（底）、或者上（下）面没有看得见的卡时，返回空。
Map<String, double> moveOneStep({
  required List<CardRow> column,
  required double? Function(CardRow card) orderOf,
  required String cardId,
  required bool up,
  bool Function(CardRow card)? isVisible,
}) {
  final visible = isVisible ?? (_) => true;
  final from = column.indexWhere((c) => c.id == cardId);
  if (from < 0) return const {};

  // 越过的那张卡。
  var target = -1;
  if (up) {
    for (var i = from - 1; i >= 0; i--) {
      if (visible(column[i])) {
        target = i;
        break;
      }
    }
  } else {
    for (var i = from + 1; i < column.length; i++) {
      if (visible(column[i])) {
        target = i;
        break;
      }
    }
  }
  if (target < 0) return const {};

  // 挪完之后的整列。往上：插到越过的那张前面；往下：插到它后面。
  //
  // 两种情况的插入下标都正好是 target：往上时被越过的那张在前面，摘掉
  // 自己不影响它的下标，插在它的位置就是在它前面；往下时摘掉自己，它前移
  // 到 target-1，插在 target 就是在它后面。
  final moved = column[from];
  final after = [...column]..removeAt(from);
  final to = target;
  after.insert(to, moved);

  final orders = [for (final c in after) orderOf(c)];

  // 整列都排过、而且挪去的那个缝还插得进，就只写这一张。
  //
  // 看的是**插进去以后**两边的缝，不是插之前的缝：缝本身够宽、但劈成
  // 两半以后不够的情况，也要整列重排。只看插之前的话，缝会被劈到比
  // 安全线还窄，留给下一次去收拾。
  if (orders.every((o) => o != null)) {
    final above = to > 0 ? orders[to - 1] : null;
    final below = to < after.length - 1 ? orders[to + 1] : null;
    final order = fractionalIndex(before: above, after: below);
    final tooTight =
        (above != null && needsRebalance(above, order)) ||
        (below != null && needsRebalance(order, below));
    if (!tooTight) return {moved.id: order};
  }

  // 有没排过的（新卡片、新打的标签），或者缝已经窄到插不进：整列按挪完
  // 之后的样子重新编号。没排过的卡本来就显示在顶上，编号照着眼下的顺序
  // 来，用户看到的位置一点不变。
  return {for (var i = 0; i < after.length; i++) after[i].id: i.toDouble()};
}
