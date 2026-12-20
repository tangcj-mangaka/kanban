import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/database.dart';
import 'data/repository.dart';
import 'dart:io';

import 'sync/attachment_store.dart';
import 'sync/attachment_syncer.dart';
import 'sync/discovery_listener.dart';
import 'sync/sync_client.dart';

/// 数据库单例。整个进程只开一个连接。
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final repositoryProvider = Provider<Repository>(
  (ref) => Repository(ref.watch(databaseProvider)),
);

/// 同步客户端。进程内单例，随应用启动。
final syncClientProvider = Provider<SyncClient>((ref) {
  final client = SyncClient(
    ref.watch(databaseProvider),
    // 同步的问题几乎都是时序问题，靠事后推理很难对上，得看事情实际
    // 发生的顺序。只在调试构建里打，不打扰正式版。
    onLog: kDebugMode ? (m) => debugPrint('[同步] $m') : null,
  );
  ref.onDispose(client.dispose);
  // 不 await：同步永远不该挡住界面启动。连不上就安静排队。
  unawaited(client.start());
  return client;
});

final syncStateProvider = StreamProvider<SyncState>(
  (ref) => ref.watch(syncClientProvider).stateStream,
);

/// 局域网里发现的服务端。
///
/// 只在设置页打开时才监听——常驻监听一个 UDP 端口没必要，
/// 而且在有些系统上会触发防火墙询问。
final discoveredServersProvider =
    StreamProvider.autoDispose<List<DiscoveredServer>>((ref) {
      final listener = DiscoveryListener();
      ref.onDispose(listener.dispose);
      unawaited(listener.start());
      return listener.stream;
    });

/// 附件缓存目录。在 main() 里解析好后覆盖进来——路径要异步取，
/// 而 provider 得同步给出结果。
final attachmentCacheDirProvider = Provider<Directory>(
  (_) => throw UnimplementedError('要在 ProviderScope 里覆盖'),
);

final attachmentStoreProvider = Provider<AttachmentStore>(
  (ref) => AttachmentStore(
    ref.watch(databaseProvider),
    ref.watch(attachmentCacheDirProvider),
  ),
);

/// 附件的上传下载。
///
/// 走独立的 HTTP 通道，但用同一台服务器、同一个令牌。
final attachmentSyncerProvider = Provider<AttachmentSyncer>((ref) {
  final client = ref.watch(syncClientProvider);
  final syncer = AttachmentSyncer(
    store: ref.watch(attachmentStoreProvider),
    endpoint: () {
      final e = client.serverEndpoint;
      if (e == null) return null;
      return ServerEndpoint(host: e.host, port: e.port, token: e.token);
    },
    onLog: kDebugMode ? (m) => debugPrint('[附件] $m') : null,
  );
  ref.onDispose(syncer.dispose);

  // 一连上就把离线期间攒的附件补传出去。
  ref.listen(syncStateProvider, (previous, next) {
    final status = next.value?.status;
    if (status == SyncStatus.online || status == SyncStatus.syncing) {
      unawaited(syncer.flush());
    }
  }, fireImmediately: true);

  return syncer;
});

/// 看板列表。drift 的响应式查询——底层数据一变，这里自动重新发出。
final boardSummariesProvider = StreamProvider<List<BoardSummary>>(
  (ref) => ref.watch(repositoryProvider).watchBoardSummaries(),
);

/// 每条评论各自带的图，按评论 ID 归组。
final commentAttachmentsProvider =
    StreamProvider.family<Map<String, List<AttachmentRow>>, String>(
  (ref, cardId) =>
      ref.watch(repositoryProvider).watchCommentAttachments(cardId),
);

/// 删掉的看板。只在有东西可捞时，列表页才露出那个入口。
final deletedBoardsProvider = StreamProvider<List<BoardSummary>>(
  (ref) => ref.watch(repositoryProvider).watchDeletedBoards(),
);

/// 每分钟走一次的「现在几点」。
///
/// 「超时变红」依赖当前时间，而时间会自己往前走：一张卡片在你盯着它的
/// 时候到期了，界面不主动重绘就不会变色，得切个视图才看得见。
///
/// 一分钟一次足够——最小的显示单位就是分钟，再密只是白刷。
/// 首帧立刻发一次，否则第一分钟内界面上拿不到时间。
final nowProvider = StreamProvider<DateTime>((ref) async* {
  yield DateTime.now();
  yield* Stream.periodic(
    const Duration(minutes: 1),
    (_) => DateTime.now(),
  );
});

/// 每块看板有几张超时的卡片。
///
/// 在内存里算而不是写进 SQL：`due < 现在` 这个条件下一分钟就过期了，
/// 固化成查询的话得每分钟重建一次数据库流，界面会闪。这里只在
/// [nowProvider] 跳动时把一个小列表重扫一遍。
final overdueCountsProvider = Provider<Map<String, int>>((ref) {
  final cards = ref.watch(dueCardsProvider).value ?? const <DueCard>[];
  final now = ref.watch(nowProvider).value;
  if (now == null) return const {};

  final counts = <String, int>{};
  for (final c in cards) {
    if (c.done) continue;
    if (DateTime.fromMillisecondsSinceEpoch(c.due).isAfter(now)) continue;
    counts.update(c.boardId, (v) => v + 1, ifAbsent: () => 1);
  }
  return counts;
});

/// 所有设了截止时间的卡片。看板列表页的超时角标用。
final dueCardsProvider = StreamProvider<List<DueCard>>(
  (ref) => ref.watch(repositoryProvider).watchDueCards(),
);

/// 某个看板的标签。
///
/// 按板取而不是一次全取：每块看板方块各自订阅自己的那份，
/// 不需要在外面把两条流合起来。
final boardTagsProvider = StreamProvider.family<List<TagRow>, String>(
  (ref, boardId) => ref.watch(repositoryProvider).watchTags(boardId),
);

final boardProvider = StreamProvider.family<BoardRow?, String>(
  (ref, boardId) => ref.watch(repositoryProvider).watchBoard(boardId),
);

/// 画布上的卡片（没删、没归档），按 z 排。
final canvasCardsProvider = StreamProvider.family<List<CardRow>, String>(
  (ref, boardId) => ref.watch(repositoryProvider).watchCanvasCards(boardId),
);

/// 板内所有生效的卡片-标签关系，按卡片 ID 归好组。
///
/// 一次查完再分组，比每张卡片各查一次省得多。
final cardTagMapProvider = StreamProvider.family<Map<String, List<String>>, String>(
  (ref, boardId) => ref.watch(repositoryProvider).watchCardTags(boardId).map((
    rows,
  ) {
    final map = <String, List<String>>{};
    for (final r in rows) {
      map.putIfAbsent(r.cardId, () => []).add(r.tagId);
    }
    return map;
  }),
);

/// 分组视图里，每条卡片—标签关系的手动顺序。只收排过的；key 是 `卡片:标签`。
final cardTagOrdersProvider = StreamProvider.family<Map<String, double>, String>(
  (ref, boardId) => ref.watch(repositoryProvider).watchCardTags(boardId).map(
    (rows) => {
      for (final r in rows)
        if (r.sortOrder != null) r.id: r.sortOrder!,
    },
  ),
);

/// 干草仓库里的卡片。
final archivedCardsProvider = StreamProvider.family<List<CardRow>, String>(
  (ref, boardId) => ref.watch(repositoryProvider).watchArchivedCards(boardId),
);

final cardProvider = StreamProvider.family<CardRow?, String>(
  (ref, cardId) => ref.watch(repositoryProvider).watchCard(cardId),
);

final commentsProvider = StreamProvider.family<List<CommentRow>, String>(
  (ref, cardId) => ref.watch(repositoryProvider).watchComments(cardId),
);

final attachmentsProvider =
    StreamProvider.family<List<AttachmentRow>, String>(
      (ref, cardId) => ref.watch(repositoryProvider).watchAttachments(cardId),
    );

/// 每张卡片的附件数，供画布上的角标用。
final attachmentCountsProvider =
    StreamProvider.family<Map<String, int>, String>(
      (ref, boardId) =>
          ref.watch(repositoryProvider).watchAttachmentCounts(boardId),
    );

/// 每张卡片的评论数，供画布上的角标用。
final commentCountsProvider = StreamProvider.family<Map<String, int>, String>(
  (ref, boardId) => ref.watch(repositoryProvider).watchCommentCounts(boardId),
);

/// 这块看板上检测到过并发改动的卡片。
final conflictedCardsProvider = StreamProvider.family<Set<String>, String>(
  (ref, boardId) =>
      ref.watch(repositoryProvider).watchConflictedCards(boardId),
);

/// 某张卡片上出过并发的字段。
final cardConflictsProvider =
    StreamProvider.autoDispose.family<Set<String>, String>(
      (ref, cardId) => ref.watch(repositoryProvider).watchCardConflicts(cardId),
    );

/// 某张卡片的改动记录。
final cardChangesProvider =
    StreamProvider.autoDispose.family<List<CardChange>, String>(
      (ref, cardId) => ref.watch(repositoryProvider).watchCardChanges(cardId),
    );

/// 设备 ID → 设备名，服务端推来的名单。
///
/// 用来把改动记录里的设备 ID 翻译成人看得懂的名字。名单存在设置表里，
/// 离线时照样能显示。
final deviceNamesProvider = StreamProvider<Map<String, String>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.watchSetting(SyncKeys.deviceNames).map((raw) {
    if (raw == null || raw.isEmpty) return const <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, String>{};
      return {
        for (final e in decoded.entries)
          if (e.key is String && e.value is String)
            e.key as String: e.value as String,
      };
    } on FormatException {
      return const <String, String>{};
    }
  });
});

/// 每张卡片的封面图（第一张图片附件），供画布和分组视图用。
final cardCoversProvider =
    StreamProvider.family<Map<String, AttachmentRow>, String>(
      (ref, boardId) => ref.watch(repositoryProvider).watchCardCovers(boardId),
    );

/// 全局搜索结果，key 是搜索词。
///
/// **必须 autoDispose**：用户每敲一个字就是一个新的 family key，不自动回收
/// 的话，搜一次「水管配件」会留下 4 个订阅着数据库的 provider 永不释放。
final searchProvider = StreamProvider.autoDispose.family<List<SearchHit>, String>(
  (ref, query) => ref.watch(repositoryProvider).searchCards(query),
);

/// 主题模式，存在 settings 表里。
///
/// 不用 shared_preferences：设置表已经在同一个 sqlite 里了，多引一个插件
/// 就多一处各平台文件位置不同的问题。
///
/// **不进 op 日志**，所以不会同步到别的设备——外观是「这台机器」的偏好。
/// 台式机开深色、手机跟随系统，是很正常的用法。
class ThemeModeNotifier extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';

  /// 用户是否已经自己动过。
  ///
  /// 读盘是异步的：如果用户在读完之前就点了切换，读盘结果回来会把
  /// 他刚选的覆盖掉——按钮看着像失灵。有这个标记就让用户说了算。
  bool _touched = false;

  @override
  ThemeMode build() {
    // 读盘是异步的，而 build 必须同步返回。所以先给个跟随系统，
    // 读到了再覆盖——启动瞬间可能闪一下，比阻塞首帧强。
    _load();
    return ThemeMode.system;
  }

  Future<void> _load() async {
    final saved = await ref.read(databaseProvider).getSetting(_key);
    if (_touched) return;
    final mode = _parse(saved);
    if (mode != null) state = mode;
  }

  /// 在「跟随系统 → 浅色 → 深色」之间轮换。
  void cycle() {
    _touched = true;
    state = switch (state) {
      ThemeMode.system => ThemeMode.light,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    // 存盘失败也不该拦着用户换主题，所以不 await。
    ref.read(databaseProvider).setSetting(_key, state.name);
  }

  static ThemeMode? _parse(String? name) => switch (name) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    'system' => ThemeMode.system,
    _ => null,
  };
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);
