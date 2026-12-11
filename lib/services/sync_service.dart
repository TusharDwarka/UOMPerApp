import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:isar_community/isar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/academic_task.dart';
import '../models/attendance_record.dart';
import '../models/class_session.dart';
import '../models/module_resource.dart';
import '../models/note.dart';
import '../providers/record_provider.dart';
import '../providers/timetable_provider.dart';
import '../utils/ids.dart';
import 'isar_service.dart';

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
///  * local records the cloud has never seen are uploaded, never discarded.
///    (The old implementation cleared the local DB before every pull, which
///    wiped the timetable whenever the cloud was empty.)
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

  DocumentReference<Map<String, dynamic>>? get userDoc {
    final u = uid;
    return u == null ? null : _db.collection('users').doc(u);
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
        await batch.commit();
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
      'updatedAt': DateTime.now().toIso8601String(),
    });
  }

  Future<void> pushDeleteMany(String collection, Iterable<String?> ids) async {
    final now = DateTime.now().toIso8601String();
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

  static const _settingsUpdatedKey = 'settings_updated_at';

  Future<void> pushSettings(Map<String, dynamic> settings) async {
    final now = DateTime.now().toIso8601String();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_settingsUpdatedKey, now);
    final ref = userDoc;
    if (ref == null) return;
    try {
      await ref
          .collection('settings')
          .doc('app_settings')
          .set({...settings, 'updatedAt': now}, SetOptions(merge: true))
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('Sync pushSettings failed: $e');
    }
  }

  /// Cloud settings, but only when they are newer than this device's last
  /// settings change (so an offline edit isn't overwritten on start-up).
  Future<Map<String, dynamic>?> fetchSettingsIfNewer() async {
    final remote = await fetchSettings();
    if (remote == null) return null;
    final prefs = await SharedPreferences.getInstance();
    final local = DateTime.tryParse(prefs.getString(_settingsUpdatedKey) ?? '');
    final cloud = DateTime.tryParse(remote['updatedAt']?.toString() ?? '');
    if (local != null && (cloud == null || !cloud.isAfter(local))) return null;
    if (cloud != null) await prefs.setString(_settingsUpdatedKey, cloud.toIso8601String());
    return remote;
  }

  Future<Map<String, dynamic>?> fetchSettings() async {
    final ref = userDoc;
    if (ref == null) return null;
    try {
      final snap = await ref.collection('settings').doc('app_settings').get().timeout(const Duration(seconds: 8));
      return snap.data();
    } catch (e) {
      debugPrint('Sync fetchSettings failed: $e');
      return null;
    }
  }

  // ───────────────────────── Account switching ─────────────────────────

  static const _ownerKey = 'sync_owner_uid';

  /// Local data belongs to whoever was signed in last. If a *different*
  /// account signs in on this device, clear the previous user's data first
  /// so it is not uploaded into the new account.
  /// Returns true when local data was wiped.
  Future<bool> prepareForUser(String newUid) async {
    final prefs = await SharedPreferences.getInstance();
    final owner = prefs.getString(_ownerKey);
    var wiped = false;
    if (owner != null && owner != newUid) {
      final isar = await _isarService.db;
      // Never lose data silently: keep a full copy of the previous account's
      // local data before clearing it (see [previousAccountBackups]).
      await _backupLocalData(owner);
      // Files and other device-only data never reach the cloud: set them
      // aside for [owner] (restored when they sign in here again) so the next
      // account doesn't see them. If that fails, stop: never wipe unsaved data.
      await _stashLocalOnly(owner);
      await isar.writeTxn(() async {
        await isar.classSessions.clear();
        await isar.academicTasks.clear();
        await isar.notes.clear();
        await isar.attendanceRecords.clear();
        await isar.moduleResources.clear();
      });
      for (final k in [
        'courseName', 'hasCompletedSetup', 'semesterStartMs', 'semesterEndMs',
        'isSwapped', 'resource_sections', 'custom_folders', 'hidden_folders', _settingsUpdatedKey,
        'study_year', 'semester', 'reminder_minutes', 'clear_done_days',
        ...RecordProvider.prefsKeys, ...TimetableProvider.presetPrefsKeys,
        ..._localOnlyKeys(prefs),
      ]) {
        await prefs.remove(k);
      }
      wiped = true;
    }
    if (owner != newUid && await _restoreLocalOnly(newUid)) wiped = true;
    await prefs.setString(_ownerKey, newUid);
    return wiped;
  }

  /// Per-account prefs that stay on the device (not synced).
  static List<String> _localOnlyKeys(SharedPreferences prefs) => [
        for (final k in prefs.getKeys())
          if (const ['focus_log', 'focus_task_minutes', 'student_portal_url', 'no_class_date'].contains(k) || k.startsWith('group_remind_')) k,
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
    await file.writeAsString(jsonEncode({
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
  }

  /// Brings back what [_stashLocalOnly] set aside for [uid]. True if it did.
  Future<bool> _restoreLocalOnly(String uid) async {
    try {
      final file = await _stashFile(uid);
      if (!await file.exists()) return false;
      final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final isar = await _isarService.db;
      await isar.writeTxn(() => isar.moduleResources.putAll([
            for (final m in (data['resources'] as List).cast<Map<String, dynamic>>())
              ModuleResource(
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
  Future<File?> _backupLocalData(String ownerUid) async {
    try {
      final isar = await _isarService.db;
      final prefs = await SharedPreferences.getInstance();
      final data = {
        'ownerUid': ownerUid,
        'createdAt': DateTime.now().toIso8601String(),
        'class_sessions': (await isar.classSessions.where().findAll()).map((s) => s.toSyncJson()).toList(),
        'academic_tasks': (await isar.academicTasks.where().findAll()).map((t) => t.toJson()).toList(),
        'notes': (await isar.notes.where().findAll()).map((n) => n.toJson()).toList(),
        'attendance': (await isar.attendanceRecords.where().findAll()).map((a) => a.toJson()).toList(),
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
      return file;
    } catch (e) {
      debugPrint('Local backup before account switch failed: $e');
      return null;
    }
  }

  // ───────────────────────── Full sync + realtime ─────────────────────────

  /// Pulls everything once (merging, never clearing) and uploads any local
  /// records the cloud doesn't have. Safe to call repeatedly.
  Future<void> syncAll() async {
    final ref = userDoc;
    if (ref == null) return;
    isSyncing.value = true;
    try {
      final changed = <String>{};
      for (final col in const [sessionsCol, tasksCol, notesCol, attendanceCol]) {
        final snap = await ref.collection(col).get().timeout(const Duration(seconds: 12));
        if (await _mergeDocs(col, snap.docs)) changed.add(col);
        await _uploadLocalOnly(col, snap.docs.map((d) => (d.data()['syncId'] as String?) ?? d.id).toSet());
      }
      lastSynced.value = DateTime.now();
      if (changed.isNotEmpty) _changes.add(changed);
    } catch (e) {
      debugPrint('Sync syncAll failed (probably offline): $e');
    } finally {
      isSyncing.value = false;
    }
  }

  /// Live updates: an edit on Windows shows up on the phone within seconds.
  void startRealtime() {
    final ref = userDoc;
    final u = uid;
    if (ref == null || u == null || _listeningUid == u) return;
    stopRealtime();
    _listeningUid = u;

    for (final col in const [sessionsCol, tasksCol, notesCol, attendanceCol]) {
      _subs.add(ref.collection(col).snapshots().listen((snap) async {
        final remoteDocs = snap.docChanges
            .where((c) => c.type != DocumentChangeType.removed && !c.doc.metadata.hasPendingWrites)
            .map((c) => c.doc)
            .toList();
        if (remoteDocs.isEmpty) return;
        if (await _mergeDocs(col, remoteDocs)) _changes.add({col});
        lastSynced.value = DateTime.now();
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

  Future<bool> _mergeDocs(String col, List<DocumentSnapshot<Map<String, dynamic>>> docs) async {
    if (docs.isEmpty) return false;
    final isar = await _isarService.db;
    var changed = false;
    await isar.writeTxn(() async {
      for (final doc in docs) {
        final data = doc.data();
        if (data == null) continue;
        final syncId = (data['syncId'] as String?) ?? doc.id;
        final remoteUpdated = DateTime.tryParse(data['updatedAt']?.toString() ?? '');
        final deleted = data['deleted'] == true;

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
      }
    });
    return changed;
  }

  /// Uploads records that exist only on this device (created offline, or
  /// created before the user ever signed in).
  Future<void> _uploadLocalOnly(String col, Set<String> remoteIds) async {
    final isar = await _isarService.db;
    final toUpload = <Map<String, dynamic>>[];

    Future<void> handle<T extends Object>(List<T> items, Future<void> Function(T) save, Map<String, dynamic> Function(T) json,
        String? Function(T) idOf) async {
      final needsStamp = items.where((i) => idOf(i) == null).toList();
      if (needsStamp.isNotEmpty) {
        await isar.writeTxn(() async {
          for (final i in needsStamp) {
            stamp(i);
            await save(i);
          }
        });
      }
      for (final i in items) {
        if (!remoteIds.contains(idOf(i))) toUpload.add(json(i));
      }
    }

    switch (col) {
      case sessionsCol:
        await handle<ClassSession>(await isar.classSessions.where().findAll(), (s) => isar.classSessions.put(s),
            (s) => s.toSyncJson(), (s) => s.syncId);
      case tasksCol:
        await handle<AcademicTask>(await isar.academicTasks.where().findAll(), (t) => isar.academicTasks.put(t),
            (t) => t.toJson(), (t) => t.syncId);
      case notesCol:
        await handle<Note>(await isar.notes.where().findAll(), (n) => isar.notes.put(n), (n) => n.toJson(), (n) => n.syncId);
      case attendanceCol:
        await handle<AttendanceRecord>(await isar.attendanceRecords.where().findAll(),
            (a) => isar.attendanceRecords.put(a), (a) => a.toJson(), (a) => a.syncId);
    }
    await pushMany(col, toUpload);
  }
}
