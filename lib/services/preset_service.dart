import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../models/class_session.dart';
import '../utils/ids.dart';

/// A ready-made timetable published by the app admin. Anyone signed in
/// (guests too) can pick one; when the admin updates it, everyone who
/// picked it gets the change (see TimetableProvider.applyPreset).
///
/// Cloud layout (see `firestore.rules`; the admin writes all, course reps
/// listed in `presetEditors/{uid}` write only their own):
///   presets/{id}  {ownerUid, name, programme, year, semester, sessions:[…], updatedAt}
/// Each session carries a stable `key` (the admin's own syncId), so a user's
/// copy keeps the same identity across updates.
class TimetablePreset {
  final String id;
  final String name;
  final String programme;
  final int year;
  final int semester;
  final List<Map<String, dynamic>> sessions;
  final DateTime updatedAt;

  /// Who published it. Null on presets made before course reps existed
  /// (those were the admin's).
  final String? ownerUid;

  const TimetablePreset({
    required this.id,
    required this.name,
    this.ownerUid,
    this.programme = '',
    this.year = 1,
    this.semester = 1,
    this.sessions = const [],
    required this.updatedAt,
  });

  factory TimetablePreset.fromMap(String id, Map<String, dynamic> m) => TimetablePreset(
        id: id,
        name: (m['name'] ?? '').toString(),
        ownerUid: m['ownerUid']?.toString(),
        programme: (m['programme'] ?? '').toString(),
        year: (m['year'] as num?)?.toInt() ?? 1,
        semester: (m['semester'] as num?)?.toInt() ?? 1,
        sessions: [for (final s in m['sessions'] is List ? m['sessions'] as List : const []) if (s is Map) Map<String, dynamic>.from(s)],
        updatedAt: DateTime.tryParse(m['updatedAt']?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
      );
}

class PresetService {
  /// The only account allowed to publish presets (must match firestore.rules).
  static const adminUid = 'JEijP9lVNNPAnnVzwRKIO6USl2S2';

  static bool get isAdmin => FirebaseAuth.instance.currentUser?.uid == adminUid;

  static String? _checkedUid;
  static Future<bool>? _canPublish;

  /// True for the admin and for course reps: accounts that have a
  /// `presetEditors/{uid}` doc, which the admin adds in the Firebase console.
  /// Cached per account; a failed check (offline) is retried next time.
  static Future<bool> canPublish() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return Future.value(false);
    if (uid == adminUid) return Future.value(true);
    if (_checkedUid != uid || _canPublish == null) {
      _checkedUid = uid;
      _canPublish = FirebaseFirestore.instance.collection('presetEditors').doc(uid).get().then((d) => d.exists).catchError((_) {
        _canPublish = null;
        return false;
      });
    }
    return _canPublish!;
  }

  /// Whether the signed-in account may edit [p]: the admin edits all,
  /// a course rep only their own.
  static bool canEdit(TimetablePreset p) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid != null && (uid == adminUid || p.ownerUid == uid);
  }

  static CollectionReference<Map<String, dynamic>> get _col => FirebaseFirestore.instance.collection('presets');

  static Stream<List<TimetablePreset>> watchAll() => _col.snapshots().map((s) => [
        for (final d in s.docs) TimetablePreset.fromMap(d.id, d.data()),
      ]..sort((a, b) => '${a.programme} ${a.name}'.toLowerCase().compareTo('${b.programme} ${b.name}'.toLowerCase())));

  static Stream<TimetablePreset?> watch(String id) =>
      _col.doc(id).snapshots().map((d) => d.data() == null ? null : TimetablePreset.fromMap(d.id, d.data()!));

  /// Creates a preset ([id] null) or overwrites one from [sessions].
  /// [ownerUid] keeps the original publisher when the admin updates a rep's
  /// preset; a new preset belongs to whoever publishes it.
  static Future<void> publish({
    String? id,
    String? ownerUid,
    required String name,
    required String programme,
    required int year,
    required int semester,
    required List<ClassSession> sessions,
  }) {
    final ref = id == null ? _col.doc() : _col.doc(id);
    return ref.set({
      'ownerUid': ownerUid ?? FirebaseAuth.instance.currentUser?.uid,
      'name': name,
      'programme': programme,
      'year': year,
      'semester': semester,
      'sessions': [
        for (final s in sessions)
          {
            ...s.toSyncJson(),
            'key': keyOf(s),
            // Per-user state never goes into a preset.
            'syncId': null,
            'cancelledDates': null,
            'updatedAt': null,
          },
      ],
      'updatedAt': DateTime.now().toIso8601String(),
    });
  }

  static Future<void> delete(String id) => _col.doc(id).delete();

  static final _presetPrefix = RegExp(r'^preset_[A-Za-z0-9]+_');

  /// syncId prefix of the classes that came from preset [id].
  static String prefixFor(String id) => 'preset_${id}_';

  /// Stable key of a class inside a preset. Strips an earlier preset prefix,
  /// so the admin can publish a timetable that itself came from a preset.
  static String keyOf(ClassSession s) => (s.syncId ?? newSyncId()).replaceFirst(_presetPrefix, '');

  /// The user's copy of [p]: one class per preset entry with a deterministic
  /// syncId, keeping what the user set on their copy (cancelled classes, and
  /// a meeting link when the preset has none).
  static List<ClassSession> materialize(TimetablePreset p, Map<String, ClassSession> existingBySyncId) => [
        for (final j in p.sessions) _copy(p.id, j, existingBySyncId),
      ];

  static ClassSession _copy(String presetId, Map<String, dynamic> j, Map<String, ClassSession> existing) {
    final syncId = '${prefixFor(presetId)}${j['key']}';
    final s = ClassSession.fromSyncJson(j)
      ..syncId = syncId
      ..isUser = true;
    final old = existing[syncId];
    if (old != null) {
      s.cancelledDates = old.cancelledDates;
      s.meetingLink ??= old.meetingLink;
    }
    return s;
  }
}
