import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:isar_community/isar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/academic_task.dart';
import '../models/assessment.dart';
import '../models/attendance_record.dart';
import '../models/class_session.dart';
import '../models/module_resource.dart';
import '../models/note.dart';
import '../providers/record_provider.dart';
import '../providers/timetable_provider.dart';
import '../utils/ids.dart';
import 'activity_log.dart';
import 'isar_service.dart';
import 'notification_service.dart';

/// Keeps the local Isar database and Firestore in sync for the signed-in
/// user, so the phone and the Windows app show the same data.
///
/// Cloud layout (all private to the user, see `firestore.rules`):
///   users/{uid}                       profile (displayName, groupIds)
///   users/{uid}/class_sessions/{id}   one doc per record, id = syncId
///   users/{uid}/academic_tasks/{id}
///   users/{uid}/notes/{id}
///   users/{uid}/attendance/{id}
///   users/{uid}/settings/app_settings course, semester dates, folders
///
/// Rules of the merge:
///  * every record has a random `syncId` and an `updatedAt` stamp;
///  * the newest `updatedAt` wins;
///  * deletes are written as tombstones (`deleted: true`) so other devices
///    delete their copy instead of re-uploading it;
///  * local records the cloud has never seen, or has an older copy of, are
///    uploaded, never discarded.
///    (The old implementation cleared the local DB before every pull, which
///    wiped the timetable whenever the cloud was empty.)
///  * everything checks [_owner] first, so work started for one account can
///    never touch another account's data.
class SyncService {
  final IsarService _isarService;
  SyncService(this._isarService);

  static const sessionsCol = 'class_sessions';
  static const tasksCol = 'academic_tasks';
  static const notesCol = 'notes';
  static const attendanceCol = 'attendance';

  FirebaseFirestore get _db => FirebaseFirestore.instance;
  String? get uid => FirebaseAuth.instance.currentUser?.uid;

  final _changes = StreamController<Set<String>>.broadcast();

  /// Emits the names of collections (or 'settings') changed remotely.
  Stream<Set<String>> get changes => _changes.stream;

  final List<StreamSubscription> _subs = [];
  String? _listeningUid;
  Timer? _retry;

  final ValueNotifier<DateTime?> lastSynced = ValueNotifier(null);
  final ValueNotifier<bool> isSyncing = ValueNotifier(false);

  /// The account the local database belongs to, null while it is changing
  /// hands. A sync still in flight for the previous account sees a different
  /// owner and stops: without this it could finish after the switch, put that
  /// account's classes in the new one's database and upload them.
  String? _owner;

  /// The signed-in user's document. Null (so nothing is pushed or pulled)
  /// until [prepareForUser] has handed the local data over to them.
  DocumentReference<Map<String, dynamic>>? get userDoc {
    final u = _owner;
    return u == null || uid != u ? null : _db.collection('users').doc(u);
  }

  Future<void> _lock = Future.value();

  /// One at a time: account switches and applying cloud settings, so a switch
  /// waits for the settings being applied, and never lands in the middle.
  Future<T> _locked<T>(Future<T> Function() work) {
    final run = _lock.then((_) => work());
    _lock = run.then((_) {}, onError: (_) {});
    return run;
  }

  // ───────────────────────── Stamping ─────────────────────────

  /// Gives a record a syncId (if new) and bumps its updatedAt. Call before
  /// every local write of a synced model.
  static void stamp(Object record) {
    final now = DateTime.now();
    if (record is ClassSession) {
      record.syncId ??= newSyncId();
      record.updatedAt = now;
    } else if (record is AcademicTask) {
      record.syncId ??= newSyncId();
      record.updatedAt = now;
    } else if (record is Note) {
      record.syncId ??= newSyncId();
      record.updatedAt = now;
    } else if (record is AttendanceRecord) {
      record.syncId ??= newSyncId();
      record.updatedAt = now;
    }
  }

  // ───────────────────────── Push (single records) ─────────────────────────

  Future<void> pushSession(ClassSession s) => _pushDoc(sessionsCol, s.syncId, s.toSyncJson());
  Future<void> pushTask(AcademicTask t) => _pushDoc(tasksCol, t.syncId, t.toJson());
  Future<void> pushNote(Note n) => _pushDoc(notesCol, n.syncId, n.toJson());
  Future<void> pushAttendance(AttendanceRecord a) => _pushDoc(attendanceCol, a.syncId, a.toJson());

  Future<void> pushMany(String collection, List<Map<String, dynamic>> docs) async {
    final ref = userDoc;
    if (ref == null || docs.isEmpty) return;
    try {
      for (var i = 0; i < docs.length; i += 400) {
        final batch = _db.batch();
        for (final d in docs.skip(i).take(400)) {
          final id = d['syncId'] as String?;
          if (id == null) continue;
          batch.set(ref.collection(collection).doc(id), d);
        }
        try {
          await batch.commit().timeout(const Duration(seconds: 8));
        } on TimeoutException {
          // Offline: the writes stay queued in Firestore's cache.
        }
      }
    } catch (e) {
      debugPrint('Sync pushMany($collection) failed: $e');
    }
  }

  /// Writes a tombstone so other devices remove their copy too.
  Future<void> pushDelete(String collection, String? syncId) async {
    if (syncId == null) return;
    await _pushDoc(collection, syncId, {
      'syncId': syncId,
      'deleted': true,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> pushDeleteMany(String collection, Iterable<String?> ids) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await pushMany(collection, [
      for (final id in ids)
        if (id != null) {'syncId': id, 'deleted': true, 'updatedAt': now}
    ]);
  }

  Future<void> _pushDoc(String collection, String? syncId, Map<String, dynamic> data) async {
    final ref = userDoc;
    if (ref == null || syncId == null) return;
    try {
      // Not awaited on the server round-trip when offline: Firestore queues
      // the write in its local cache and sends it when back online.
      await ref.collection(collection).doc(syncId).set(data).timeout(const Duration(seconds: 8));
    } on TimeoutException {
      // Offline: the write stays queued in Firestore's cache.
    } catch (e) {
      debugPrint('Sync push($collection) failed: $e');
    }
  }

  // ───────────────────────── Settings ─────────────────────────

  /// All settings live in one cloud document but are merged section by
  /// section, each with its own time: changing a folder on the phone must not
  /// undo a mark entered on the PC.
  static const timetableSection = 'timetable', filesSection = 'files', gradesSection = 'grades';
  static const settingsSections = [timetableSection, filesSection, gradesSection];

  /// Written by v3.8 and older: one time for all settings.
  static const _settingsUpdatedKey = 'settings_updated_at';
  static String _sectionKey(String section) => 'settings_updated_at_$section';

  DocumentReference<Map<String, dynamic>>? get _settingsDoc => userDoc?.collection('settings').doc('app_settings');

  /// Saves one section. [resend]: it was changed earlier (e.g. offline) and
  /// only needs uploading, so it keeps the time of that change.
  Future<void> pushSettings(String section, Map<String, dynamic> data, {bool resend = false}) async {
    final ref = _settingsDoc;
    if (ref == null) return;
    final prefs = await SharedPreferences.getInstance();
    final time = (resend ? _sectionTime(prefs, section) : null) ?? DateTime.now();
    final iso = time.toUtc().toIso8601String();
    await prefs.setString(_sectionKey(section), iso);
    // 'updatedAt' is for devices still on v3.8.
    await _mergeSettings(ref, {...data, 'sectionTimes': {section: iso}, 'updatedAt': iso});
  }

  /// Activity counts merge by "larger wins", so they need no time.
  Future<void> pushActivity(Map<String, Map<String, int>> days) async {
    final ref = _settingsDoc;
    if (ref != null && days.isNotEmpty) await _mergeSettings(ref, {'activityLog': days});
  }

  Future<void> _mergeSettings(DocumentReference<Map<String, dynamic>> ref, Map<String, dynamic> data) async {
    try {
      await ref.set(data, SetOptions(merge: true)).timeout(const Duration(seconds: 8));
    } on TimeoutException {
      // Offline: the write stays queued in Firestore's cache.
    } catch (e) {
      debugPrint('Sync pushSettings failed: $e');
    }
  }

  static DateTime? _sectionTime(SharedPreferences prefs, String section) =>
      DateTime.tryParse(prefs.getString(_sectionKey(section)) ?? prefs.getString(_settingsUpdatedKey) ?? '');

  /// Brings this device's settings and the cloud's together: sections changed
  /// elsewhere are applied here, sections changed here are uploaded. Does
  /// nothing when the cloud can't be reached: guessing offline used to let an
  /// old copy on one device overwrite newer grades from another.
  /// [seed]: also upload sections that were never synced (the first sign-in
  /// from a device that already has a timetable).
  Future<void> syncSettings(Map<String, SettingsPart> parts, {required bool seed}) async {
    final ref = _settingsDoc;
    final user = _owner;
    if (ref == null || user == null) return;
    final Map<String, dynamic>? cloud;
    try {
      cloud = (await ref.get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 8))).data();
    } catch (e) {
      debugPrint('Sync syncSettings failed (probably offline): $e');
      return;
    }
    await _locked(() async {
      if (_owner != user) return; // another account signed in meanwhile
      final prefs = await SharedPreferences.getInstance();
      // Read only now: something may have been changed here meanwhile.
      final mine = {for (final s in parts.keys) s: _sectionTime(prefs, s)};
      final diff = SettingsDiff.of(cloud, mine);
      for (final MapEntry(key: section, value: part) in parts.entries) {
        if (diff.cloudNewer.contains(section)) {
          await part.apply(cloud!);
          final time = diff.times[section];
          if (time != null) await prefs.setString(_sectionKey(section), time.toUtc().toIso8601String());
        } else if (diff.localNewer.contains(section) && (seed || mine[section] != null)) {
          // Not awaited: an account switch shouldn't have to wait for it.
          unawaited(pushSettings(section, part.snapshot(), resend: true));
        }
      }
      final log = ActivityLog.instance;
      if (await log.merge(ActivityLog.decode(cloud?['activityLog']))) unawaited(pushActivity(log.days));
    });
  }

  // ───────────────────────── Account switching ─────────────────────────

  static const _ownerKey = 'sync_owner_uid';

  /// Local data belongs to whoever was signed in last. If a *different*
  /// account signs in on this device, clear the previous user's data first
  /// so it is not uploaded into the new account.
  /// Returns true when local data changed; [reload] then re-reads it into the
  /// app before anything can sync.
  Future<bool> prepareForUser(String newUid, {Future<void> Function()? reload}) => _locked(() async {
        final prefs = await SharedPreferences.getInstance();
        final owner = prefs.getString(_ownerKey);
        var changed = false;
        if (owner != newUid) _owner = null; // stops any sync still running
        if (owner != null && owner != newUid) {
          // Never lose data silently: keep a full copy of the previous
          // account's local data before clearing it, and set their files and
          // other device-only data aside (restored when they sign in here
          // again). If either fails, stop: never wipe unsaved data.
          await _backupLocalData(owner);
          await _stashLocalOnly(owner);
          await _clearLocalData();
          changed = true;
        }
        // Not only after a switch: the app may have been closed halfway through one.
        if (await _restoreLocalOnly(newUid)) changed = true;
        await prefs.setString(_ownerKey, newUid);
        if (changed) await reload?.call();
        _owner = newUid;
        return changed;
      });

  /// Empties the database and every per-account setting on this device.
  Future<void> _clearLocalData() async {
    final isar = await _isarService.db;
    await isar.writeTxn(() => isar.clear());
    final prefs = await SharedPreferences.getInstance();
    for (final k in [
      'courseName', 'hasCompletedSetup', 'semesterStartMs', 'semesterEndMs',
      'isSwapped', 'resource_sections', 'custom_folders', 'hidden_folders', _settingsUpdatedKey,
      'study_year', 'semester', 'reminder_minutes', 'clear_done_days',
      for (final s in settingsSections) _sectionKey(s),
      ...RecordProvider.prefsKeys, ...TimetableProvider.presetPrefsKeys,
      ..._localOnlyKeys(prefs),
    ]) {
      await prefs.remove(k);
    }
    lastSynced.value = null;
    // The previous account's reminders must not ring for the next one.
    await NotificationService().cancelAll();
  }

  /// Removes everything this device holds for [user] (their account was
  /// deleted): database, settings, attached files, and set-aside copies.
  Future<void> forgetUser(String user) => _locked(() async {
        stopRealtime();
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getString(_ownerKey) == user) {
          _owner = null;
          final isar = await _isarService.db;
          await _deleteFiles([for (final r in await isar.moduleResources.where().findAll()) r.filePath]);
          await _clearLocalData();
          await prefs.remove(_ownerKey);
        }
        final root = (await appDataDir()).path;
        for (final name in ['account_data', 'account_backups']) {
          final dir = Directory('$root${Platform.pathSeparator}$name');
          if (!await dir.exists()) continue;
          await _deleteFiles([
            await for (final f in dir.list())
              if (f is File && f.uri.pathSegments.last.startsWith(user)) f.path
          ]);
        }
      });

  /// Deletes all cloud data of [user]. The marker goes first: it tells their
  /// other devices to stop, which would otherwise upload everything again.
  Future<void> deleteCloudData(String user) async {
    stopRealtime();
    if (_owner == user) _owner = null; // nothing is uploaded from here on
    const limit = Duration(seconds: 15);
    final ref = _db.collection('users').doc(user);
    await ref.set({'accountDeleted': true}).timeout(limit);
    // The last two were written by early versions.
    for (final col in const [sessionsCol, tasksCol, notesCol, attendanceCol, 'settings', 'assessments', 'module_resources']) {
      while (true) {
        final docs = (await ref.collection(col).limit(400).get(const GetOptions(source: Source.server)).timeout(limit)).docs;
        if (docs.isEmpty) break;
        final batch = _db.batch();
        for (final d in docs) {
          batch.delete(d.reference);
        }
        await batch.commit().timeout(limit);
      }
    }
  }

  static Future<void> _deleteFiles(List<String> paths) async {
    for (final path in paths) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (e) {
        debugPrint('Could not delete a file: $e');
      }
    }
  }

  /// Per-account prefs that stay on the device (not synced).
  static List<String> _localOnlyKeys(SharedPreferences prefs) => [
        for (final k in prefs.getKeys())
          if (const ['student_portal_url', 'no_class_date'].contains(k) ||
              const ['focus_', 'group_', 'announcement_seen_', 'events_seen_'].any(k.startsWith))
            k,
      ];

  Future<File> _stashFile(String uid) async => File('${(await appDataDir()).path}${Platform.pathSeparator}'
      'account_data${Platform.pathSeparator}$uid.json');

  /// Writes [uid]'s file list (the files themselves stay where they are, in
  /// app storage) and device-only prefs to `account_data/<uid>.json`.
  Future<void> _stashLocalOnly(String uid) async {
    final isar = await _isarService.db;
    final prefs = await SharedPreferences.getInstance();
    final file = await _stashFile(uid);
    await file.parent.create(recursive: true);
    final resources = await isar.moduleResources.where().findAll();
    // Signed in and out more than once: keep what an earlier stash held.
    final earlier = await file.exists() ? jsonDecode(await file.readAsString()) as Map<String, dynamic> : null;
    // Written next to it, then swapped in: never leaves half a file behind.
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'resources': [
        ...?(earlier?['resources'] as List?),
        for (final r in resources)
          {
            'fileName': r.fileName,
            'moduleName': r.moduleName,
            'category': r.category,
            'filePath': r.filePath,
            'addedAt': r.addedAt.toIso8601String(),
            'sourceApp': r.sourceApp,
            'fileSizeBytes': r.fileSizeBytes,
          },
      ],
      'prefs': {...?(earlier?['prefs'] as Map?), for (final k in _localOnlyKeys(prefs)) k: prefs.get(k)},
    }));
    await tmp.rename(file.path);
  }

  /// Brings back what [_stashLocalOnly] set aside for [uid]. True if it did.
  Future<bool> _restoreLocalOnly(String uid) async {
    try {
      final file = await _stashFile(uid);
      if (!await file.exists()) return false;
      final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final isar = await _isarService.db;
      // Already there if the app was closed halfway through a switch.
      final have = {for (final r in await isar.moduleResources.where().findAll()) r.filePath};
      await isar.writeTxn(() => isar.moduleResources.putAll([
            for (final m in (data['resources'] as List).cast<Map<String, dynamic>>())
              if (have.add(m['filePath'] ?? '')) ModuleResource(
                fileName: m['fileName'] ?? '',
                moduleName: m['moduleName'] ?? 'Unsorted',
                category: m['category'] ?? 'General',
                filePath: m['filePath'] ?? '',
                addedAt: DateTime.tryParse(m['addedAt'] ?? '') ?? DateTime.now(),
                sourceApp: m['sourceApp'],
                fileSizeBytes: m['fileSizeBytes'] ?? 0,
              ),
          ]));
      final prefs = await SharedPreferences.getInstance();
      for (final e in (data['prefs'] as Map<String, dynamic>).entries) {
        final v = e.value;
        if (v is String) await prefs.setString(e.key, v);
        if (v is int) await prefs.setInt(e.key, v);
        if (v is bool) await prefs.setBool(e.key, v);
        if (v is List) await prefs.setStringList(e.key, v.cast<String>());
      }
      // Kept, renamed, rather than deleted: a spare copy costs nothing.
      await file.rename('${file.path}.restored_${DateTime.now().millisecondsSinceEpoch}');
      return true;
    } catch (e) {
      debugPrint('Restoring this account\'s files failed: $e');
      return false;
    }
  }

  /// Writes everything stored locally for [ownerUid] to
  /// `<app data>/account_backups/<uid>_<time>.json`.
  Future<void> _backupLocalData(String ownerUid) async {
    final isar = await _isarService.db;
    final prefs = await SharedPreferences.getInstance();
    final data = {
      'ownerUid': ownerUid,
      'createdAt': DateTime.now().toIso8601String(),
      'class_sessions': (await isar.classSessions.where().findAll()).map((s) => s.toSyncJson()).toList(),
      'academic_tasks': (await isar.academicTasks.where().findAll()).map((t) => t.toJson()).toList(),
      'notes': (await isar.notes.where().findAll()).map((n) => n.toJson()).toList(),
      'attendance': (await isar.attendanceRecords.where().findAll()).map((a) => a.toJson()).toList(),
      'assessments': await isar.assessments.where().exportJson(),
      'prefs': {
        for (final k in const [
          'courseName', 'hasCompletedSetup', 'semesterStartMs', 'semesterEndMs', 'resource_sections', 'custom_folders',
          ...RecordProvider.prefsKeys,
        ])
          if (prefs.get(k) != null) k: prefs.get(k),
      },
    };
    final dir = Directory('${(await appDataDir()).path}${Platform.pathSeparator}account_backups');
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}${ownerUid}_${DateTime.now().millisecondsSinceEpoch}.json');
    await file.writeAsString(jsonEncode(data));
  }

  // ───────────────────────── Full sync + realtime ─────────────────────────

  /// Pulls everything once (merging, never clearing) and uploads any local
  /// records the cloud doesn't have. Safe to call repeatedly.
  Future<void> syncAll() async {
    final ref = userDoc;
    final user = _owner;
    if (ref == null || user == null) return;
    isSyncing.value = true;
    try {
      if (_checkDeleted(await ref.get().timeout(const Duration(seconds: 12)))) return;
      final changed = <String>{};
      var online = true;
      for (final col in const [sessionsCol, tasksCol, notesCol, attendanceCol]) {
        final snap = await ref.collection(col).get().timeout(const Duration(seconds: 12));
        if (await mergeDocs(user, col, {for (final d in snap.docs) d.id: d.data()})) changed.add(col);
        // Offline this is only what Firestore has cached: too little to
        // decide what the cloud is missing.
        if (snap.metadata.isFromCache) {
          online = false;
        } else {
          await _uploadNewer(user, col, {
            for (final d in snap.docs) (d.data()['syncId'] as String?) ?? d.id: _time(d.data()['updatedAt']),
          });
        }
      }
      if (_owner != user) return;
      if (online) lastSynced.value = DateTime.now();
      if (changed.isNotEmpty) _changes.add(changed);
    } catch (e) {
      debugPrint('Sync syncAll failed (probably offline): $e');
    } finally {
      isSyncing.value = false;
    }
  }

  /// Emitted on [changes] when the account was deleted on another device.
  static const accountDeleted = 'account_deleted';

  /// A deleted account leaves `{accountDeleted: true}` behind. Without this a
  /// second device that is still signed in would upload everything again.
  bool _checkDeleted(DocumentSnapshot<Map<String, dynamic>> user) {
    if (user.data()?['accountDeleted'] != true || user.id != _owner) return false;
    _owner = null;
    stopRealtime();
    _changes.add({accountDeleted});
    return true;
  }

  /// Live updates: an edit on Windows shows up on the phone within seconds.
  void startRealtime() {
    final ref = userDoc;
    final u = _owner;
    if (ref == null || u == null || _listeningUid == u) return;
    stopRealtime();
    _listeningUid = u;

    _subs.add(ref.snapshots().listen(_checkDeleted, onError: _realtimeFailed));

    for (final col in const [sessionsCol, tasksCol, notesCol, attendanceCol]) {
      _subs.add(ref.collection(col).snapshots().listen((snap) async {
        final remote = {
          for (final c in snap.docChanges)
            if (c.type != DocumentChangeType.removed && !c.doc.metadata.hasPendingWrites) c.doc.id: c.doc.data()!,
        };
        if (remote.isNotEmpty && await mergeDocs(u, col, remote)) _changes.add({col});
        if (!snap.metadata.isFromCache && _owner == u) lastSynced.value = DateTime.now();
      }, onError: _realtimeFailed));
    }
    _subs.add(ref.collection('settings').doc('app_settings').snapshots().listen((snap) {
      if (snap.metadata.hasPendingWrites || snap.data() == null) return;
      _changes.add({'settings'});
    }, onError: _realtimeFailed));
  }

  /// A listener died (network drop, token refresh...): catch up and
  /// reconnect after a short pause instead of staying silently offline.
  void _realtimeFailed(Object e) {
    debugPrint('Realtime sync error, reconnecting: $e');
    if (_retry?.isActive ?? false) return;
    stopRealtime();
    _retry = Timer(const Duration(seconds: 10), () async {
      await syncAll();
      startRealtime();
    });
  }

  /// Full catch-up when the app comes back to the foreground (the live
  /// listeners may have missed changes while the device slept).
  Future<void> resync() async {
    final last = lastSynced.value;
    if (isSyncing.value || (last != null && DateTime.now().difference(last) < const Duration(seconds: 30))) return;
    await syncAll();
    startRealtime();
  }

  void stopRealtime() {
    _retry?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _listeningUid = null;
  }

  // ───────────────────────── Merge internals ─────────────────────────

  /// Last-write-wins rule used by the merge.
  @visibleForTesting
  static bool remoteWins(DateTime? remote, DateTime? local) => _remoteWins(remote, local);

  static bool _remoteWins(DateTime? remote, DateTime? local) {
    if (local == null) return true;
    if (remote == null) return false;
    return remote.isAfter(local);
  }

  static DateTime? _time(Object? iso) => DateTime.tryParse(iso?.toString() ?? '');

  /// Merges cloud documents (id → data) of [user] into the local database.
  /// Returns true when something changed.
  @visibleForTesting
  Future<bool> mergeDocs(String user, String col, Map<String, Map<String, dynamic>> docs) async {
    if (docs.isEmpty) return false;
    final isar = await _isarService.db;
    var changed = false;
    await isar.writeTxn(() async {
      if (_owner != user) return; // another account signed in meanwhile
      for (final MapEntry(key: id, value: data) in docs.entries) {
        final syncId = (data['syncId'] as String?) ?? id;
        final remoteUpdated = _time(data['updatedAt']);
        final deleted = data['deleted'] == true;

        try {
          switch (col) {
            case sessionsCol:
              final local = await isar.classSessions.filter().syncIdEqualTo(syncId).findFirst();
              if (deleted) {
                if (local != null && _remoteWins(remoteUpdated, local.updatedAt)) {
                  await isar.classSessions.delete(local.id);
                  changed = true;
                }
              } else if (local == null || _remoteWins(remoteUpdated, local.updatedAt)) {
                final obj = ClassSession.fromSyncJson(data)..syncId = syncId;
                if (local != null) obj.id = local.id;
                await isar.classSessions.put(obj);
                changed = true;
              }
            case tasksCol:
              final local = await isar.academicTasks.filter().syncIdEqualTo(syncId).findFirst();
              if (deleted) {
                if (local != null && _remoteWins(remoteUpdated, local.updatedAt)) {
                  await isar.academicTasks.delete(local.id);
                  changed = true;
                }
              } else if (local == null || _remoteWins(remoteUpdated, local.updatedAt)) {
                final obj = AcademicTask.fromJson(data)..syncId = syncId;
                if (local != null) obj.id = local.id;
                await isar.academicTasks.put(obj);
                changed = true;
              }
            case notesCol:
              final local = await isar.notes.filter().syncIdEqualTo(syncId).findFirst();
              if (deleted) {
                if (local != null && _remoteWins(remoteUpdated, local.updatedAt)) {
                  await isar.notes.delete(local.id);
                  changed = true;
                }
              } else if (local == null || _remoteWins(remoteUpdated, local.updatedAt)) {
                final obj = Note.fromJson(data)..syncId = syncId;
                if (local != null) obj.id = local.id;
                await isar.notes.put(obj);
                changed = true;
              }
            case attendanceCol:
              final local = await isar.attendanceRecords.filter().syncIdEqualTo(syncId).findFirst();
              if (deleted) {
                if (local != null && _remoteWins(remoteUpdated, local.updatedAt)) {
                  await isar.attendanceRecords.delete(local.id);
                  changed = true;
                }
              } else if (local == null || _remoteWins(remoteUpdated, local.updatedAt)) {
                final obj = AttendanceRecord.fromJson(data)..syncId = syncId;
                if (local != null) obj.id = local.id;
                await isar.attendanceRecords.put(obj);
                changed = true;
              }
          }
        } on TypeError catch (e) {
          debugPrint('Skipped a damaged record ($col/$id): $e');
        } on FormatException catch (e) {
          debugPrint('Skipped a damaged record ($col/$id): $e');
        }
      }
    });
    return changed;
  }

  /// Uploads records the cloud doesn't have (created offline, or before the
  /// user ever signed in) or has an older copy of (an edit that never made it).
  /// [cloud]: what the cloud holds, id → last change.
  Future<void> _uploadNewer(String user, String col, Map<String, DateTime?> cloud) async {
    final isar = await _isarService.db;
    final toUpload = <Map<String, dynamic>>[];

    Future<void> handle<T extends Object>(List<T> items, Future<void> Function(T) save, Map<String, dynamic> Function(T) json,
        (String?, DateTime?) Function(T) stampOf) async {
      final needsStamp = items.where((i) => stampOf(i).$1 == null).toList();
      if (needsStamp.isNotEmpty) {
        await isar.writeTxn(() async {
          for (final i in needsStamp) {
            stamp(i);
            await save(i);
          }
        });
      }
      for (final i in items) {
        final (id, updated) = stampOf(i);
        final there = cloud[id];
        if (!cloud.containsKey(id) || (updated != null && there != null && updated.isAfter(there))) toUpload.add(json(i));
      }
    }

    switch (col) {
      case sessionsCol:
        await handle<ClassSession>(await isar.classSessions.where().findAll(), (s) => isar.classSessions.put(s),
            (s) => s.toSyncJson(), (s) => (s.syncId, s.updatedAt));
      case tasksCol:
        await handle<AcademicTask>(await isar.academicTasks.where().findAll(), (t) => isar.academicTasks.put(t),
            (t) => t.toJson(), (t) => (t.syncId, t.updatedAt));
      case notesCol:
        await handle<Note>(await isar.notes.where().findAll(), (n) => isar.notes.put(n), (n) => n.toJson(), (n) => (n.syncId, n.updatedAt));
      case attendanceCol:
        await handle<AttendanceRecord>(await isar.attendanceRecords.where().findAll(),
            (a) => isar.attendanceRecords.put(a), (a) => a.toJson(), (a) => (a.syncId, a.updatedAt));
    }
    if (_owner == user) await pushMany(col, toUpload);
  }
}

/// How one provider takes settings from the cloud and hands over its own.
typedef SettingsPart = ({Future<void> Function(Map<String, dynamic> cloud) apply, Map<String, dynamic> Function() snapshot});

/// Which settings sections are newer in the cloud, and which on this device.
class SettingsDiff {
  /// When each section last changed in the cloud.
  final Map<String, DateTime?> times;
  final Set<String> cloudNewer;
  final Set<String> localNewer;
  const SettingsDiff._(this.times, this.cloudNewer, this.localNewer);

  factory SettingsDiff.of(Map<String, dynamic>? doc, Map<String, DateTime?> local) {
    DateTime? time(Object? v) => DateTime.tryParse(v?.toString() ?? '');
    final cloud = doc ?? const <String, dynamic>{};
    final raw = cloud['sectionTimes'];
    final sections = {if (raw is Map) for (final e in raw.entries) e.key: time(e.value)};
    final whole = time(cloud['updatedAt']);
    // v3.8 and older only write 'updatedAt', for everything at once.
    final byOldApp = whole != null && !sections.values.any((t) => t != null && !t.isBefore(whole));
    final times = {for (final s in local.keys) s: byOldApp ? whole : (sections[s] ?? whole)};
    final cloudNewer = <String>{}, localNewer = <String>{};
    for (final MapEntry(key: s, value: mine) in local.entries) {
      final theirs = times[s];
      if (theirs == null ? cloud.isNotEmpty && mine == null : (mine == null || theirs.isAfter(mine))) {
        cloudNewer.add(s);
      } else if (theirs == null || mine!.isAfter(theirs)) {
        localNewer.add(s);
      }
    }
    return SettingsDiff._(times, cloudNewer, localNewer);
  }
}
