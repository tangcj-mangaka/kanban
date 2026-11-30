import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:server/src/backup.dart';
import 'package:server/src/store.dart';
import 'package:shared/shared.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Store store;
  var n = 0;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('kanban-backup-test');
    store = Store.open(p.join(dir.path, kBackupDbName));
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  /// 往服务端写 [count] 条改动。
  void edit([int count = 1]) {
    store.append([
      for (var i = 0; i < count; i++)
        Op(
          opId: 'op-${n++}',
          boardId: 'b1',
          entity: Entity.card,
          entityId: 'c1',
          field: CardF.title,
          value: '第 $n 次改标题',
          deviceId: 'dev',
          wallTs: 0,
        ),
    ]);
  }

  File write(String name, String content) => File(p.join(dir.path, name))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  Archive unzip(File zip) => ZipDecoder().decodeBytes(zip.readAsBytesSync());

  List<String> backupNames() =>
      dir
          .listSync()
          .whereType<File>()
          .map((f) => p.basename(f.path))
          .where((name) => RegExp(r'^backup-\d{8}-\d{6}\.zip$').hasMatch(name))
          .toList()
        ..sort();

  /// 把备份里的数据库解出来打开，数里面有几条改动。
  int opsInBackup(File zip) {
    final entry = unzip(zip).findFile(kBackupDbName)!;
    final restored = File(p.join(dir.path, 'restored.sqlite'))
      ..writeAsBytesSync(entry.content as List<int>);
    final db = sqlite3.open(restored.path);
    try {
      return db.select('SELECT COUNT(*) AS c FROM ops').first['c'] as int;
    } finally {
      db.close();
      restored.deleteSync();
    }
  }

  group('创建备份', () {
    test('还没合并进主文件的改动，也要在备份里', () async {
      // 用户那边实际出过的事：库是 WAL 模式，新改动先写进 -wal，攒够了
      // 才合并回 .sqlite。以前的备份只拷 .sqlite、故意跳过 -wal，结果连着
      // 三份备份一字节不差，最近六天的改动一条都不在里面。
      edit(50);

      // 先确认这个场景真的造出来了：光看主文件，改动确实不在里面。
      // 不先确认这一步的话，这条测试可能在一个根本没有 WAL 积压的环境里
      // 「通过」，什么也证明不了。
      //
      // 实际跑下来比预想的还糟：连 ops **表本身**都还在 -wal 里，光拷主文件
      // 得到的是一个空库。
      final mainOnly = File(p.join(dir.path, 'main-only.sqlite'));
      File(p.join(dir.path, kBackupDbName)).copySync(mainOnly.path);
      final raw = sqlite3.open(mainOnly.path);
      final hasTable = raw
          .select("SELECT 1 FROM sqlite_master WHERE name = 'ops'")
          .isNotEmpty;
      final inMainFile = hasTable
          ? raw.select('SELECT COUNT(*) AS c FROM ops').first['c'] as int
          : 0;
      raw.close();
      mainOnly.deleteSync();
      expect(inMainFile, lessThan(50), reason: '改动应该还压在 -wal 里');

      final zip = await createBackup(dir.path, store);
      expect(opsInBackup(zip), 50);
    });

    test('只存数据库，不带附件', () async {
      // 附件存进去以后不会被改，删掉的也要 30 天后才回收；备份和数据又在
      // 同一块硬盘上，再拷一份附件只是白占地方。
      edit();
      write('files/ab/abcdef', '假装是附件');

      final zip = await createBackup(dir.path, store);

      expect(unzip(zip).files.map((f) => f.name), [kBackupDbName]);
    });

    test('备份文件名带时间戳，放在数据目录下', () async {
      edit();
      final zip = await createBackup(
        dir.path,
        store,
        now: DateTime(2026, 11, 30, 9, 19, 14),
      );

      expect(p.dirname(zip.path), dir.path);
      expect(p.basename(zip.path), 'backup-20261130-091914.zip');
    });

    test('备份完不留临时文件', () async {
      edit();
      await createBackup(dir.path, store);

      final leftovers = dir
          .listSync()
          .map((f) => p.basename(f.path))
          .where((name) => name.endsWith('.tmp') || name.endsWith('.part'));
      expect(leftovers, isEmpty);
    });

    test('上次半路失败留下的临时快照，不挡这一次', () async {
      // VACUUM INTO 不肯覆盖已存在的文件。
      edit();
      write('.backup-snapshot.tmp', '上次没删掉的');

      final zip = await createBackup(dir.path, store);
      expect(opsInBackup(zip), 1);
    });

    test('数据目录不存在时报错，而不是静默成功', () async {
      expect(
        () => createBackup(p.join(dir.path, '不存在'), store),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('清理旧备份', () {
    test('默认只留两份', () async {
      for (final stamp in [
        '20260101-000000',
        '20260102-000000',
        '20260103-000000',
        '20260104-000000',
      ]) {
        write('backup-$stamp.zip', 'x');
      }

      expect(await pruneBackups(dir.path), 2);
      expect(backupNames(), [
        'backup-20260103-000000.zip',
        'backup-20260104-000000.zip',
      ]);
    });

    test('不碰非备份文件', () async {
      write('backup-20260101-000000.zip', 'x');
      write('backup-20260101-000000.zip.part', '写了一半的');

      await pruneBackups(dir.path, keep: 0);

      expect(File(p.join(dir.path, kBackupDbName)).existsSync(), isTrue);
      expect(
        File(p.join(dir.path, 'backup-20260101-000000.zip.part')).existsSync(),
        isTrue,
      );
    });
  });

  group('什么时候该备', () {
    final yesterday = DateTime(2026, 11, 29, 9);
    final today = DateTime(2026, 11, 30, 9);

    test('从没备过、有数据 → 备', () {
      expect(
        backupDue(lastBackup: null, lastSeq: null, currentSeq: 5, now: today),
        isTrue,
      );
    });

    test('空库 → 不备', () {
      expect(
        backupDue(lastBackup: null, lastSeq: null, currentSeq: 0, now: today),
        isFalse,
      );
    });

    test('昨天备过，之后用过 → 备', () {
      expect(
        backupDue(lastBackup: yesterday, lastSeq: 5, currentSeq: 9, now: today),
        isTrue,
      );
    });

    test('昨天备过，之后没用过 → 不备', () {
      // 不然没用的日子也会备出一份和昨天一样的，把更早那份挤掉。
      expect(
        backupDue(lastBackup: yesterday, lastSeq: 9, currentSeq: 9, now: today),
        isFalse,
      );
    });

    test('今天已经备过，又用了 → 今天不再备', () {
      expect(
        backupDue(
          lastBackup: today.subtract(const Duration(hours: 1)),
          lastSeq: 5,
          currentSeq: 9,
          now: today,
        ),
        isFalse,
      );
    });

    test('过了零点就算新的一天，不用等满 24 小时', () {
      // 用户的理解是按天算：「昨天用完的样子」「今天用完的样子」。
      expect(
        backupDue(
          lastBackup: DateTime(2026, 11, 29, 23, 30),
          lastSeq: 5,
          currentSeq: 9,
          now: DateTime(2026, 11, 30, 0, 10),
        ),
        isTrue,
      );
    });

    test('升级上来，有旧备份但没记过序号 → 备', () {
      // 旧备份是不完整的（没带 -wal），越早有一份完整的越好。
      expect(
        backupDue(lastBackup: yesterday, lastSeq: null, currentSeq: 9, now: today),
        isTrue,
      );
    });
  });

  group('自动备份', () {
    test('连着用三天，只剩最近两天的', () async {
      for (final day in [27, 28, 29]) {
        edit();
        final made = await backupIfDue(
          dir.path,
          store,
          now: DateTime(2026, 11, day, 9),
        );
        expect(made, isNotNull, reason: '11 月 $day 日用过，该备');
      }

      expect(backupNames(), [
        'backup-20261128-090000.zip',
        'backup-20261129-090000.zip',
      ]);
    });

    test('中间有一天没用，那天不备，前一份也不会被挤掉', () async {
      edit();
      await backupIfDue(dir.path, store, now: DateTime(2026, 11, 27, 9));
      edit();
      await backupIfDue(dir.path, store, now: DateTime(2026, 11, 28, 9));

      // 29 号开着机，但没碰看板。
      final idle = await backupIfDue(
        dir.path,
        store,
        now: DateTime(2026, 11, 29, 9),
      );
      expect(idle, isNull);

      expect(backupNames(), [
        'backup-20261127-090000.zip',
        'backup-20261128-090000.zip',
      ]);
    });

    test('升级后第一次运行，旧的一堆备份收拾到两份', () async {
      // 用户那边现在有 7 份旧格式的备份，每份 60MB 左右。
      for (var day = 19; day <= 25; day++) {
        write('backup-202611$day-120000.zip', '旧备份');
      }
      edit();

      await backupIfDue(dir.path, store, now: DateTime(2026, 11, 30, 9));

      expect(backupNames(), [
        'backup-20261125-120000.zip',
        'backup-20261130-090000.zip',
      ]);
    });
  });
}
