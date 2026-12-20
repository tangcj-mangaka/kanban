import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';

/// 分组视图里，列内卡片怎么排。
enum GroupSort {
  updated('最近修改'),
  created('创建时间'),
  position('画布位置'),
  title('标题'),
  due('截止日期'),

  /// 用户自己用「上移」「下移」排出来的顺序，每列各排各的。
  ///
  /// 其余五种都是规则算出来的，在那些排序下挪卡片没有意义——挪完马上
  /// 又被规则排回去。见 manual_order.dart。
  manual('手动');

  final String label;

  const GroupSort(this.label);
}

/// 每块看板各自用哪种排序。
///
/// 用户的工作看板用「最近修改」，高达看板用「手动」——一个全局设置满足
/// 不了，得每块板各记各的。以前不记，每次打开都回到「最近修改」，手动
/// 排好的顺序每次都看不到。
///
/// 存在本机设置表里，不同步：和「打开看板先看哪个视图」一样，是这台机器
/// 上的习惯。手动排出来的**顺序本身**是同步的，只是用不用它各台设备自己定。
///
/// 读盘是异步的，所以启动时就开始读（见 bootstrap），等用户点进看板时早就
/// 读好了，不会先按「最近修改」排一下再跳成手动顺序。
class GroupSortsNotifier extends Notifier<Map<String, GroupSort>> {
  static const _key = 'group_sorts';

  /// 读盘回来之前用户就改过的看板。读回来的旧值不能盖掉它们。
  final Set<String> _touched = {};

  @override
  Map<String, GroupSort> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    final raw = await ref.read(databaseProvider).getSetting(_key);
    final saved = _decode(raw);
    if (saved.isEmpty) return;
    state = {
      ...saved,
      for (final id in _touched)
        if (state[id] != null) id: state[id]!,
    };
  }

  void set(String boardId, GroupSort sort) {
    _touched.add(boardId);
    if (state[boardId] == sort) return;
    state = {...state, boardId: sort};
    // 存盘失败不该拦着用户换排序，所以不 await。
    ref
        .read(databaseProvider)
        .setSetting(
          _key,
          jsonEncode({for (final e in state.entries) e.key: e.value.name}),
        );
  }

  /// 认不出的条目（以后删掉的排序方式、手改坏的设置）直接跳过。
  static Map<String, GroupSort> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final byName = GroupSort.values.asNameMap();
      return {
        for (final e in decoded.entries)
          if (e.key is String && byName[e.value] != null)
            e.key as String: byName[e.value]!,
      };
    } on FormatException {
      return const {};
    }
  }
}

final groupSortsProvider =
    NotifierProvider<GroupSortsNotifier, Map<String, GroupSort>>(
      GroupSortsNotifier.new,
    );
