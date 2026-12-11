import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:uom_per_app/services/isar_service.dart';

void main() {
  late Directory root, docs, appData;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('migrate');
    docs = Directory('${root.path}/docs')..createSync();
    appData = Directory('${root.path}/appdata');
  });
  tearDown(() => root.delete(recursive: true));

  test('copies the old database once and leaves the original', () async {
    File('${docs.path}/default.isar').writeAsStringSync('old data');
    await migrateDb(docs, appData);
    expect(File('${appData.path}/default.isar').readAsStringSync(), 'old data');
    expect(File('${docs.path}/default.isar').existsSync(), isTrue);
    expect(File('${appData.path}/default.isar.tmp').existsSync(), isFalse);
  });

  test('never overwrites a database already in app data', () async {
    File('${docs.path}/default.isar').writeAsStringSync('stale');
    appData.createSync();
    File('${appData.path}/default.isar').writeAsStringSync('current');
    await migrateDb(docs, appData);
    expect(File('${appData.path}/default.isar').readAsStringSync(), 'current');
  });

  test('fresh install: nothing to copy', () async {
    await migrateDb(docs, appData);
    expect(File('${appData.path}/default.isar').existsSync(), isFalse);
  });
}
