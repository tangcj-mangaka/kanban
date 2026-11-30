import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'store.dart';

/// 备份里那份数据库的文件名。恢复时把它解压回数据目录、替换掉同名文件就行。
const kBackupDbName = 'kanban-server.sqlite';

/// 留几份备份。
///
/// 用户定的：两份够了——「昨天用完的样子」和「前天用完的样子」。他的
/// 原话是备份资料没那么重要，以前那套（七份、每份连附件一起打包）太占地方。
const kBackupKeep = 2;

/// 打一份备份：**只有看板数据，不带附件**。
///
/// 不带附件的理由：
/// - 附件按内容存，存进去之后**不会被修改**，只会新增
/// - 删掉的卡片，附件在磁盘上还会留 30 天才回收。从一两天前的备份恢复，
///   附件都还在原处
/// - 备份和数据放在同一块硬盘上，再拷一遍附件防不住硬盘坏，只是把
///   同样的东西多放一份
///
/// 代价是：要是有人**亲手删掉了 `files` 文件夹**，备份救不回来。用户接受。
///
/// 体积从每份约 60MB 降到几 MB。
Future<File> createBackup(
  String dataDir,
  Store store, {
  DateTime? now,
}) async {
  final dir = Directory(dataDir);
  if (!dir.existsSync()) {
    throw StateError('数据目录不存在：$dataDir');
  }

  final at = now ?? DateTime.now();
  final seq = store.maxSeq;

  // 快照先落到临时文件。VACUUM INTO 不肯覆盖已存在的文件，
  // 上次半路失败留下的要先清掉。
  final snapshot = File(p.join(dataDir, '.backup-snapshot.tmp'));
  if (snapshot.existsSync()) snapshot.deleteSync();

  final File out;
  try {
    store.snapshotTo(snapshot.path);

    final bytes = snapshot.readAsBytesSync();
    final archive = Archive()
      ..addFile(ArchiveFile(kBackupDbName, bytes.length, bytes));

    out = File(p.join(dataDir, 'backup-${_stamp(at)}.zip'));
    // 先写到旁边再改名：写到一半断电的话，留下的是一个 .part，
    // 而不是一个打不开、却会被当成「最新备份」的 zip。
    final part = File('${out.path}.part');
    await part.writeAsBytes(ZipEncoder().encode(archive), flush: true);
    await part.rename(out.path);
  } finally {
    if (snapshot.existsSync()) snapshot.deleteSync();
  }

  store.lastBackupSeq = seq;
  return out;
}

/// 只留最近 [keep] 份备份，其余删掉。
Future<int> pruneBackups(String dataDir, {int keep = kBackupKeep}) async {
  final dir = Directory(dataDir);
  if (!dir.existsSync()) return 0;

  final backups = dir
      .listSync()
      .whereType<File>()
      .where((f) => _parseStamp(p.basename(f.path)) != null)
      .toList()
    ..sort((a, b) => b.path.compareTo(a.path)); // 文件名带时间戳，逆序即最新在前

  var removed = 0;
  for (final old in backups.skip(keep)) {
    await old.delete();
    removed++;
  }
  return removed;
}

/// 最近一次备份的时间；一次都没备过就是 null。
///
/// 读的是文件名里的时间戳而不是 mtime：拷贝和恢复都会改 mtime，
/// 而文件名是生成时就定死的。
DateTime? lastBackupTime(String dataDir) {
  final dir = Directory(dataDir);
  if (!dir.existsSync()) return null;

  DateTime? newest;
  for (final f in dir.listSync().whereType<File>()) {
    final t = _parseStamp(p.basename(f.path));
    if (t == null) continue;
    if (newest == null || t.isAfter(newest)) newest = t;
  }
  return newest;
}

/// 现在该不该备份。
///
/// 两个条件都满足才备：
/// 1. **今天还没备过**——一天最多一份
/// 2. **上次备份之后用过**——序号变了才算用过
///
/// 第二条是为了让两份备份**一定是两个不同的状态**。没有它的话，笔记本开着
/// 但一整天没碰看板，也会备出一份和昨天一模一样的，白白把更早那份挤掉。
///
/// 升级上来的第一次：旧备份没有记序号（[lastSeq] 为 null），一律当作用过。
/// 这正好——旧备份是不完整的，越早有一份完整的越好。
bool backupDue({
  required DateTime? lastBackup,
  required int? lastSeq,
  required int currentSeq,
  required DateTime now,
}) {
  // 空库没什么可备的。
  if (currentSeq == 0 && lastBackup == null) return false;
  if (lastSeq != null && lastSeq == currentSeq) return false;
  if (lastBackup != null && _sameDay(lastBackup, now)) return false;
  return true;
}

/// 该备就备一份，并把多出来的旧备份删掉；不该备就什么都不做。
///
/// 由「开机时一次 + 之后每小时问一次」驱动。不用「每 24 小时触发」的
/// 定时器：这台服务器是**用户的笔记本**，合盖、关机、重启都会把定时器
/// 清零，一台每天晚上关机的机器可能一次都轮不上。
Future<File?> backupIfDue(
  String dataDir,
  Store store, {
  DateTime? now,
  int keep = kBackupKeep,
}) async {
  final at = now ?? DateTime.now();
  final due = backupDue(
    lastBackup: lastBackupTime(dataDir),
    lastSeq: store.lastBackupSeq,
    currentSeq: store.maxSeq,
    now: at,
  );
  if (!due) return null;

  final file = await createBackup(dataDir, store, now: at);
  await pruneBackups(dataDir, keep: keep);
  return file;
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _stamp(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}'
      '-${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

/// 从 `backup-20260813-091500.zip` 里解出时间。不是备份文件就是 null。
DateTime? _parseStamp(String name) {
  final m = RegExp(r'^backup-(\d{8})-(\d{6})\.zip$').firstMatch(name);
  if (m == null) return null;
  final d = m.group(1)!;
  final t = m.group(2)!;
  return DateTime.tryParse(
    '${d.substring(0, 4)}-${d.substring(4, 6)}-${d.substring(6, 8)} '
    '${t.substring(0, 2)}:${t.substring(2, 4)}:${t.substring(4, 6)}',
  );
}
