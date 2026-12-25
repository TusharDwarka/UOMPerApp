import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_community/isar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uom_per_app/models/class_session.dart';
import 'package:uom_per_app/models/module_resource.dart';
import 'package:uom_per_app/providers/focus_provider.dart';
import 'package:uom_per_app/providers/resource_provider.dart';
import 'package:uom_per_app/providers/timetable_provider.dart';
import 'package:uom_per_app/services/isar_service.dart';
import 'package:uom_per_app/services/sync_service.dart';

/// Each account has its own data, on a real database: nothing of one account
/// may show up in, or be written into, another one on the same device.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late IsarService isarService;
  late SyncService sync;

  setUpAll(() async {
    final config = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync()) as Map;
    final libs = (config['packages'] as List).firstWhere((p) => p['name'] == 'isar_community_flutter_libs');
    final root = Uri.parse('${libs['rootUri']}/');
    final lib = Platform.isWindows ? 'windows/libisar.dll' : (Platform.isMacOS ? 'macos/libisar.dylib' : 'linux/libisar.so');
    await Isar.initializeIsarCore(libraries: {Abi.current(): root.resolve(lib).toFilePath()});

    dir = await Directory.systemTemp.createTemp('uomper_sync_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    SharedPreferences.setMockInitialValues({});
    isarService = IsarService();
    sync = SyncService(isarService);
  });

  tearDownAll(() async {
    await (await isarService.db).close();
    await dir.delete(recursive: true);
  });

  Map<String, dynamic> cls(String id, String subject, {String at = '2026-01-01T00:00:00.000Z'}) =>
      {'syncId': id, 'subject': subject, 'day': 'Monday', 'startTime': '09:00', 'endTime': '10:00', 'room': 'R1', 'updatedAt': at};

  Future<List<String>> subjects() async =>
      [for (final s in await (await isarService.db).classSessions.where().findAll()) s.subject];

  test('switching accounts keeps each account apart and gives everything back', () async {
    final isar = await isarService.db;
    final prefs = await SharedPreferences.getInstance();

    // ── Ann ──
    await sync.prepareForUser('ann');
    expect(await sync.mergeDocs('ann', SyncService.sessionsCol, {'a1': cls('a1', "Ann's maths")}), isTrue);
    final file = File('${dir.path}/ann.pdf')..writeAsStringSync('notes');
    await isar.writeTxn(() => isar.moduleResources.put(ModuleResource(
        fileName: 'ann.pdf', moduleName: 'Maths', category: 'General', filePath: file.path, addedAt: DateTime(2026), fileSizeBytes: 5)));
    await prefs.setString('module_records', '[{"name":"Maths"}]');
    await prefs.setString('courseName', 'BSc Ann');
    await prefs.setString('settings_updated_at_grades', '2026-01-01T00:00:00.000Z');
    await prefs.setInt('focus_paused_secs', 600);
    await prefs.setString('focus_phase', 'focus');
    await prefs.setString('focus_task_title', "Ann's secret essay");
    await prefs.setInt('group_remind_g1', 10);
    await prefs.setStringList('events_seen_g1', ['e1']);

    // ── Ben signs in on the same phone ──
    var reloaded = false;
    expect(await sync.prepareForUser('ben', reload: () async {
      reloaded = true;
      expect(sync.userDoc, isNull, reason: 'nothing may sync while the data is changing hands');
    }), isTrue);
    expect(reloaded, isTrue);
    expect(await subjects(), isEmpty);
    expect(await isar.moduleResources.count(), 0);
    expect(prefs.getKeys(), {'sync_owner_uid'}, reason: 'every setting of Ann is gone');
    final focus = FocusProvider();
    await focus.load();
    expect(focus.phase, FocusPhase.idle);
    expect(focus.taskTitle, isNull);

    // Ann's sync was still running when Ben signed in: it must not land.
    expect(await sync.mergeDocs('ann', SyncService.sessionsCol, {'a2': cls('a2', "Ann's physics")}), isFalse);
    expect(await subjects(), isEmpty);

    await sync.mergeDocs('ben', SyncService.sessionsCol, {'b1': cls('b1', "Ben's law")});
    expect(await subjects(), ["Ben's law"]);

    // ── Ann comes back ──
    await sync.prepareForUser('ann');
    expect(await subjects(), isEmpty, reason: "classes come from Ann's cloud copy, never from Ben");
    expect((await isar.moduleResources.where().findAll()).single.fileName, 'ann.pdf');
    expect(file.existsSync(), isTrue);
    expect(prefs.getInt('group_remind_g1'), 10);
    await focus.load();
    expect(focus.isPaused, isTrue, reason: 'a paused timer survives');
    expect(focus.remaining.inMinutes, 10);
    expect(focus.taskTitle, "Ann's secret essay");
    // Ann's data was also backed up before the switch.
    expect(Directory('${dir.path}/account_backups').listSync().where((f) => f.path.contains('ann_')), isNotEmpty);

    // ── Ann deletes the account: nothing of hers is left, Ben's is ──
    await sync.forgetUser('ann');
    expect(file.existsSync(), isFalse);
    expect(await isar.moduleResources.count(), 0);
    expect(prefs.getKeys(), isEmpty);
    final left = [
      for (final d in ['account_backups', 'account_data'])
        for (final f in Directory('${dir.path}/$d').listSync()) f.uri.pathSegments.last,
    ];
    expect(left.where((n) => n.startsWith('ann')), isEmpty);
    expect(left.where((n) => n.startsWith('ben')), isNotEmpty);
  });

  test('a failed backup stops the switch instead of wiping data', () async {
    await sync.prepareForUser('cat');
    await sync.mergeDocs('cat', SyncService.sessionsCol, {'c1': cls('c1', "Cat's only copy")});
    final backups = Directory('${dir.path}/account_backups');
    final aside = await backups.rename('${dir.path}/aside');
    final blocker = File('${dir.path}/account_backups')..writeAsStringSync('in the way');
    await expectLater(sync.prepareForUser('dan'), throwsA(isA<FileSystemException>()));
    expect(await subjects(), ["Cat's only copy"]);
    blocker.deleteSync();
    await aside.rename(backups.path);
    // Trying again works.
    expect(await sync.prepareForUser('dan'), isTrue);
    expect(await subjects(), isEmpty);
  });

  test('merge: newest wins, tombstones delete, damaged records are skipped', () async {
    await sync.prepareForUser('eve');
    Future<void> merge(Map<String, dynamic> d) => sync.mergeDocs('eve', SyncService.sessionsCol, {'x': d});
    await merge(cls('x', 'new', at: '2026-02-02T10:00:00.000Z'));
    await merge(cls('x', 'old', at: '2026-02-01T10:00:00.000Z'));
    expect(await subjects(), ['new']);
    await sync.mergeDocs('eve', SyncService.sessionsCol, {
      'bad': {...cls('bad', 'x'), 'subject': 42, 'weeks': 'nonsense'},
      'y': cls('y', 'fine'),
    });
    expect(await subjects(), containsAll(['new', 'fine']));
    await merge({'syncId': 'x', 'deleted': true, 'updatedAt': '2026-02-03T10:00:00.000Z'});
    expect(await subjects(), isNot(contains('new')));
  });

  group('settings', () {
    const t = SyncService.timetableSection, f = SyncService.filesSection, g = SyncService.gradesSection;
    DateTime at(int h) => DateTime.utc(2026, 3, 1, h);
    String iso(int h) => at(h).toIso8601String();

    test('a folder change on one device does not undo a mark from another', () {
      final d = SettingsDiff.of({
        'updatedAt': iso(12),
        'sectionTimes': {t: iso(8), f: iso(12), g: iso(9)},
      }, {t: at(8), f: at(8), g: at(11)});
      expect(d.cloudNewer, {f});
      expect(d.localNewer, {g});
    });

    test('v3.8 wrote last: its one time counts for everything', () {
      final d = SettingsDiff.of({
        'updatedAt': iso(12),
        'sectionTimes': {t: iso(8), f: iso(8), g: iso(9)},
      }, {t: at(8), f: at(8), g: at(13)});
      expect(d.cloudNewer, {t, f});
      expect(d.localNewer, {g});
      expect(SettingsDiff.of({'updatedAt': iso(5)}, {t: at(5), f: null, g: at(4)}).cloudNewer, {f, g});
    });

    test('new device takes the cloud, new account seeds it', () {
      final fresh = <String, DateTime?>{t: null, f: null, g: null};
      expect(SettingsDiff.of({'courseName': 'BSc'}, fresh).cloudNewer, {t, f, g});
      expect(SettingsDiff.of(null, fresh).localNewer, {t, f, g});
      final same = SettingsDiff.of({'updatedAt': iso(5)}, {t: at(5), f: at(5), g: at(5)});
      expect(same.cloudNewer.isEmpty && same.localNewer.isEmpty, isTrue);
    });
  });

  test('several classes are saved together, each with its own sync id', () async {
    final isar = await isarService.db;
    await isar.writeTxn(() => isar.classSessions.clear());
    final timetable = TimetableProvider(isarService, SyncService(isarService));
    var refreshes = 0;
    timetable.addListener(() => refreshes++);
    await timetable.addSessions([
      for (final day in ['Monday', 'Tuesday', 'Friday'])
        ClassSession(subject: 'Maths', day: day, startTime: '9:00', endTime: '10:00', room: 'R1'),
    ]);
    final saved = await isar.classSessions.where().findAll();
    expect(saved, hasLength(3));
    expect({for (final s in saved) s.syncId}, hasLength(3));
    expect(saved.first.startTime, '09:00');
    expect(refreshes, 1);
  });

  test('files never overwrite each other or leave their folder', () async {
    final d = await Directory('${dir.path}/files').create();
    expect(await ResourceProvider.freeName(d, 'a.pdf'), 'a.pdf');
    File('${d.path}/a.pdf').writeAsStringSync('1');
    expect(await ResourceProvider.freeName(d, 'a.pdf'), 'a_(1).pdf');
    final sneaky = await ResourceProvider.freeName(d, '../../evil.pdf');
    expect(sneaky.contains('/') || sneaky.contains(r'\'), isFalse);
  });
}
