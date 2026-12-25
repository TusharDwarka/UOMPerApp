import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:isar_community/isar.dart';
import 'package:path_provider/path_provider.dart';
import '../models/class_session.dart';
import '../models/assessment.dart';
import '../models/attendance_record.dart';
import '../models/note.dart';
import '../models/academic_task.dart';
import '../models/module_resource.dart';

/// Where the app keeps its own data. On Windows, Documents is visible to the
/// user and often synced by OneDrive, which forks a database that is open
/// into conflict copies (default-PC.isar). There the data lives in AppData;
/// on Android/iOS the documents directory is already private to the app.
Future<Directory> appDataDir() async =>
    Platform.isWindows ? await getApplicationSupportDirectory() : await getApplicationDocumentsDirectory();

/// Copies a database made by an older Windows build from [from] (Documents)
/// into [to], once. The original stays where it was, untouched, as a backup.
@visibleForTesting
Future<void> migrateDb(Directory from, Directory to) async {
  final sep = Platform.pathSeparator;
  final target = File('${to.path}${sep}default.isar');
  if (await target.exists()) return;
  final old = File('${from.path}${sep}default.isar');
  if (!await old.exists()) return;
  await to.create(recursive: true);
  final tmp = File('${target.path}.tmp');
  try {
    await old.copy(tmp.path);
    await tmp.rename(target.path);
  } catch (e) {
    debugPrint('Copying the database out of Documents failed: $e');
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}

class IsarService {
  late Future<Isar> db;

  IsarService() {
    db = openDB();
  }

  Future<Isar> openDB() async {
    if (Isar.instanceNames.isEmpty) {
      var dir = await appDataDir();
      if (Platform.isWindows) {
        try {
          await migrateDb(await getApplicationDocumentsDirectory(), dir);
        } catch (_) {
          // Never open an empty database over real data: stay in Documents.
          dir = await getApplicationDocumentsDirectory();
        }
      }
      return await Isar.open(
        [
          ClassSessionSchema,
          AssessmentSchema,
          AttendanceRecordSchema,
          NoteSchema,
          AcademicTaskSchema,
          ModuleResourceSchema,
        ],
        directory: dir.path,
        inspector: false, // it would let anything on this computer read the data
      );
    }
    return Future.value(Isar.getInstance());
  }

  // Example generic method to clear everything (useful for testing/resetting)
  Future<void> cleanDb() async {
    final isar = await db;
    await isar.writeTxn(() => isar.clear());
  }
}
