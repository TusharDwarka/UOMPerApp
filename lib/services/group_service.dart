import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/group_models.dart';
import '../utils/ids.dart';
import '../utils/time_utils.dart';
import 'notification_service.dart';

/// Firestore-backed study groups ("cohorts").
///
///   groups/{gid}                     StudyGroup
///   groups/{gid}/members/{uid}       role, displayName, weekly stats
///   groups/{gid}/sessions/{id}       shared weekly timetable
///   groups/{gid}/events/{id}         shared deadlines / exams / events
///   groups/{gid}/messages/{id}       chat + leader announcements
///   joinCodes/{CODE}                 { groupId } for private groups
///   users/{uid}.groupIds             the groups this user belongs to
///
/// Access control lives in `firestore.rules`; this class only issues the
/// writes the rules allow (e.g. only leaders edit the shared timetable).
class GroupService {
  FirebaseFirestore get _db => FirebaseFirestore.instance;
  User? get _user => FirebaseAuth.instance.currentUser;
  String? get uid => _user?.uid;

  bool get canUseGroups => _user != null && !_user!.isAnonymous;

  String get displayName {
    final u = _user;
    if (u == null) return 'Student';
    // Never the email address: group members see this name.
    final n = u.displayName?.trim() ?? '';
    return n.isEmpty ? 'Student' : (n.length > 60 ? n.substring(0, 60) : n);
  }

  static String weekKey([DateTime? d]) {
    final date = d ?? DateTime.now();
    final monday = DateTime(date.year, date.month, date.day - (date.weekday - 1));
    return DateFormat('yyyy-MM-dd').format(monday);
  }

  DocumentReference<Map<String, dynamic>> _group(String gid) => _db.collection('groups').doc(gid);
  DocumentReference<Map<String, dynamic>>? get _userDoc => uid == null ? null : _db.collection('users').doc(uid);

  /// Creates/updates users/{uid} with the display name.
  Future<void> ensureProfile() async {
    final ref = _userDoc;
    if (ref == null || !canUseGroups) return;
    try {
      await ref.set({
        'displayName': displayName,
        'email': FieldValue.delete(), // stored by v3.8 and older, never used
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('ensureProfile failed: $e');
    }
  }

  // ───────────── Listing ─────────────

  Stream<List<StudyGroup>> myGroups() {
    final ref = _userDoc;
    if (ref == null) return Stream.value(const []);
    return ref.snapshots().asyncMap((snap) async {
      final ids = List<String>.from(snap.data()?['groupIds'] ?? const []);
      final groups = <StudyGroup>[];
      for (final id in ids) {
        try {
          final g = await _group(id).get();
          if (g.exists) groups.add(StudyGroup.fromDoc(g));
        } catch (e) {
          debugPrint('Could not load group $id: $e');
        }
      }
      return groups;
    });
  }

  /// Public groups, optionally filtered by programme/year on the client.
  Stream<List<StudyGroup>> discover() {
    return _db
        .collection('groups')
        .where('isPublic', isEqualTo: true)
        .limit(100)
        .snapshots()
        .map((s) => s.docs.map(StudyGroup.fromDoc).toList());
  }

  Stream<StudyGroup?> watchGroup(String gid) =>
      _group(gid).snapshots().map((d) => d.exists ? StudyGroup.fromDoc(d) : null);

  // ───────────── Create / join / leave ─────────────

  Future<(StudyGroup, String)> createGroup({
    required String name,
    String description = '',
    String programme = '',
    int year = 1,
    int semester = 1,
    bool isPublic = true,
    bool membersCanPost = false,
    int? colorValue,
  }) async {
    final me = uid;
    if (me == null) throw StateError('Sign in first');
    final ref = _db.collection('groups').doc();
    final code = newJoinCode();
    final group = StudyGroup(
      id: ref.id,
      name: name.trim(),
      description: description.trim(),
      programme: programme.trim(),
      year: year,
      semester: semester,
      isPublic: isPublic,
      ownerId: me,
      membersCanPost: membersCanPost,
      colorValue: colorValue,
    );

    // Sequential (not a batch): the member/joinCode rules read the group doc.
    await ref.set({...group.toMap(), 'joinCode': code, 'createdAt': FieldValue.serverTimestamp()});
    await ref.collection('members').doc(me).set({
      'displayName': displayName,
      'role': 'leader',
      'joinedAt': FieldValue.serverTimestamp(),
    });
    await _db.collection('joinCodes').doc(code).set({'groupId': ref.id, 'ownerId': me});
    await _userDoc!.set({'groupIds': FieldValue.arrayUnion([ref.id])}, SetOptions(merge: true));
    return (group, code);
  }

  /// Returns the join code. Anyone who can read the group can share it.
  Future<String?> joinCodeFor(String gid) async {
    final d = await _group(gid).get();
    return d.data()?['joinCode'] as String?;
  }

  Future<StudyGroup> joinByCode(String rawCode) async {
    final code = rawCode.trim().toUpperCase();
    final codeDoc = await _db.collection('joinCodes').doc(code).get();
    final gid = codeDoc.data()?['groupId'] as String?;
    if (gid == null) throw StateError('No group found for code $code');
    await _join(gid, code: code);
    final g = await _group(gid).get();
    return StudyGroup.fromDoc(g);
  }

  Future<void> joinPublic(StudyGroup g) => _join(g.id);

  Future<void> _join(String gid, {String? code}) async {
    final me = uid;
    if (me == null) throw StateError('Sign in first');
    final ref = _group(gid).collection('members').doc(me);
    // Already in (Discover lists those too): joining again would reset the role.
    if (!(await ref.get()).exists) {
      await ref.set({
        'displayName': displayName,
        'role': 'member',
        'joinedAt': FieldValue.serverTimestamp(),
        if (code != null) 'code': code,
      });
    }
    await _userDoc!.set({'groupIds': FieldValue.arrayUnion([gid])}, SetOptions(merge: true));
  }

  Future<void> leave(String gid) async {
    final me = uid;
    if (me == null) return;
    await _group(gid).collection('members').doc(me).delete();
    await _userDoc!.set({'groupIds': FieldValue.arrayRemove([gid])}, SetOptions(merge: true));
    await cancelGroupReminders(gid);
  }

  Future<void> updateGroup(StudyGroup g) => _group(g.id).update(g.toMap());

  /// Owner only. Removes the group with everything in it (Firestore keeps
  /// sub-collections when their parent goes); members' groupIds entries are
  /// dropped lazily (missing groups are skipped when listing).
  Future<void> deleteGroup(String gid) async {
    final me = uid;
    if (me == null) return;
    final ref = _group(gid);
    final code = await joinCodeFor(gid);
    for (final e in (await ref.collection('events').get()).docs) {
      await _deleteAll(e.reference.collection('done'));
    }
    for (final col in const ['events', 'sessions', 'messages']) {
      await _deleteAll(ref.collection(col));
    }
    await _deleteAll(ref.collection('members'), except: me);
    // Together: the rules only let the owner's membership go with the group.
    final last = _db.batch();
    if (code != null) last.delete(_db.collection('joinCodes').doc(code));
    last
      ..delete(ref.collection('members').doc(me))
      ..delete(ref);
    await last.commit();
    await _userDoc?.set({'groupIds': FieldValue.arrayRemove([gid])}, SetOptions(merge: true));
    await cancelGroupReminders(gid);
  }

  Future<void> _deleteAll(Query<Map<String, dynamic>> query, {String? except}) async {
    final docs = (await query.get(const GetOptions(source: Source.server))).docs.where((d) => d.id != except).toList();
    for (var i = 0; i < docs.length; i += 400) {
      final batch = _db.batch();
      for (final d in docs.skip(i).take(400)) {
        batch.delete(d.reference);
      }
      await batch.commit();
    }
  }

  // ───────────── Deleting the account ─────────────

  Future<List<String>> _groupIds() async {
    final snap = await _userDoc!.get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 12));
    final ids = snap.data()?['groupIds'];
    return [if (ids is List) ...ids.whereType<String>()];
  }

  /// Names of the groups this user owns: they go when the account goes.
  Future<List<String>> ownedGroups() async {
    if (!canUseGroups) return const [];
    return [
      for (final gid in await _groupIds())
        if (await _groupOrNull(gid) case final g? when g.ownerId == uid) g.name,
    ];
  }

  /// Null when it was deleted, or when this user was removed from it.
  Future<StudyGroup?> _groupOrNull(String gid) async {
    try {
      final d = await _group(gid).get(const GetOptions(source: Source.server));
      return d.exists ? StudyGroup.fromDoc(d) : null;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') return null;
      rethrow;
    }
  }

  /// Deletes the groups this user owns, and leaves the others taking along
  /// their messages, ticked-off events and name.
  Future<void> leaveAll() async {
    final me = uid;
    if (me == null || !canUseGroups) return;
    for (final gid in await _groupIds()) {
      final g = await _groupOrNull(gid);
      if (g == null) continue;
      if (g.ownerId == me) {
        await deleteGroup(gid);
        continue;
      }
      final ref = _group(gid);
      await _deleteAll(ref.collection('messages').where('senderId', isEqualTo: me));
      for (final col in const ['sessions', 'events']) {
        for (final d in (await ref.collection(col).get()).docs) {
          if (col == 'events') await d.reference.collection('done').doc(me).delete();
          if (d.data()['createdBy'] != me) continue;
          try {
            await d.reference.update({'createdByName': null});
          } on FirebaseException catch (e) {
            // Members may no longer be allowed to edit; it's only a name.
            debugPrint('Could not remove the name from $col/${d.id}: $e');
          }
        }
      }
      await leave(gid);
    }
  }

  // ───────────── Reporting and blocking ─────────────

  /// People whose messages this user doesn't want to see (uid → name). Kept
  /// in their own user document, so it follows them to every device.
  final ValueNotifier<Map<String, String>> blocked = ValueNotifier(const {});

  Future<void> setBlocked(String memberUid, String name, bool block) => _userDoc!.set({
        'blocked': {memberUid: block ? name : FieldValue.delete()},
      }, SetOptions(merge: true));

  /// Sends a report to the app's admin (they read `reports` in the Firebase
  /// console). [kind]: 'message', 'member' or 'group'.
  Future<void> report(String gid,
          {required String kind, required String reason, String? targetUid, String? messageId, String text = ''}) =>
      _db.collection('reports').add({
        'groupId': gid,
        'kind': kind,
        'reason': reason,
        'targetUid': targetUid,
        'messageId': messageId,
        'text': text.length > 2000 ? text.substring(0, 2000) : text,
        'reporterId': uid,
        'createdAt': FieldValue.serverTimestamp(),
      });

  // ───────────── Members ─────────────

  Stream<List<GroupMember>> members(String gid) => _group(gid).collection('members').snapshots().map((s) {
        final list = s.docs.map(GroupMember.fromDoc).toList();
        list.sort((a, b) {
          if (a.isLeader != b.isLeader) return a.isLeader ? -1 : 1;
          return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
        });
        return list;
      });

  Future<void> setRole(String gid, String memberUid, String role) =>
      _group(gid).collection('members').doc(memberUid).update({'role': role});

  Future<void> removeMember(String gid, String memberUid) => _group(gid).collection('members').doc(memberUid).delete();

  /// Publishes this user's weekly productivity for the leaderboard (unless
  /// they chose to keep their progress private).
  Future<void> publishStats(String gid,
      {required int focusMinutes, required int tasksDone, required int streak, String visibility = 'full'}) async {
    final me = uid;
    if (me == null) return;
    try {
      await _group(gid).collection('members').doc(me).update({
        'displayName': displayName,
        'stats': visibility == 'full'
            ? {'week': weekKey(), 'focusMinutes': focusMinutes, 'tasksDone': tasksDone, 'streak': streak}
            : FieldValue.delete(),
      });
    } catch (e) {
      debugPrint('publishStats failed: $e');
    }
  }

  /// Ranking privacy: 'full', 'nameOnly' or 'hidden'. Progress is removed
  /// from the member doc when not 'full'.
  Future<void> setRankVisibility(String gid, String visibility) async {
    final me = uid;
    if (me == null) return;
    await _group(gid).collection('members').doc(me).update({
      'rankVisibility': visibility,
      if (visibility != 'full') 'stats': FieldValue.delete(),
    });
  }

  // ───────────── "I'm done" on shared events ─────────────

  /// Who has marked a shared event as done (uid -> display name).
  Stream<Map<String, String>> eventDone(String gid, String eventId) => _group(gid)
      .collection('events')
      .doc(eventId)
      .collection('done')
      .snapshots()
      .map((s) => {for (final d in s.docs) d.id: d.data()['name']?.toString() ?? 'Student'});

  Future<void> setEventDone(String gid, String eventId, bool done) async {
    final me = uid;
    if (me == null) return;
    final ref = _group(gid).collection('events').doc(eventId).collection('done').doc(me);
    if (done) {
      await ref.set({'name': displayName, 'at': FieldValue.serverTimestamp()});
    } else {
      await ref.delete();
    }
  }

  // ───────────── Shared timetable ─────────────

  Stream<List<GroupSession>> sessions(String gid) => _group(gid).collection('sessions').snapshots().map((s) {
        final list = s.docs.map(GroupSession.fromDoc).toList();
        list.sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
        return list;
      });

  Future<void> saveSession(String gid, GroupSession s) {
    final col = _group(gid).collection('sessions');
    final data = {...s.toMap(), 'createdBy': uid, 'createdByName': s.createdByName ?? displayName};
    return s.id.isEmpty ? col.add(data) : col.doc(s.id).set(data);
  }

  Future<void> deleteSession(String gid, String id) => _group(gid).collection('sessions').doc(id).delete();

  // ───────────── Shared events ─────────────

  Stream<List<GroupEvent>> events(String gid) => _group(gid)
      .collection('events')
      .orderBy('start')
      .snapshots()
      .map((s) => s.docs.map(GroupEvent.fromDoc).toList());

  Future<void> saveEvent(String gid, GroupEvent e) {
    final col = _group(gid).collection('events');
    final data = {...e.toMap(), 'createdBy': uid, 'createdByName': e.createdByName ?? displayName};
    return e.id.isEmpty ? col.add(data) : col.doc(e.id).set(data);
  }

  Future<void> deleteEvent(String gid, String id) => _group(gid).collection('events').doc(id).delete();

  // ───────────── Chat ─────────────

  Stream<List<GroupMessage>> messages(String gid, {int limit = 150}) => _group(gid)
      .collection('messages')
      .orderBy('createdAt', descending: true)
      .limit(limit)
      .snapshots()
      .map((s) => s.docs.map(GroupMessage.fromDoc).toList());

  Future<void> sendMessage(String gid, String text, {bool announcement = false}) async {
    final t = text.trim();
    if (t.isEmpty || uid == null) return;
    await _group(gid).collection('messages').add({
      'text': t.length > 2000 ? t.substring(0, 2000) : t,
      'senderId': uid,
      'senderName': displayName,
      'createdAt': FieldValue.serverTimestamp(),
      'kind': announcement ? 'announcement' : 'text',
    });
  }

  Future<void> deleteMessage(String gid, String id) => _group(gid).collection('messages').doc(id).delete();

  // ───────────── Next class & reminders ─────────────

  /// Next occurrence of any shared class from [now] (in progress counts).
  static ({GroupSession session, DateTime start, DateTime end, bool inProgress})? nextSession(
      List<GroupSession> sessions, DateTime now) {
    for (var d = 0; d < 8; d++) {
      final date = DateTime(now.year, now.month, now.day + d);
      final dayName = DateFormat('EEEE').format(date);
      final today = sessions.where((s) => s.day == dayName).toList()
        ..sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
      for (final s in today) {
        final start = date.add(Duration(minutes: s.startMinutes));
        var end = date.add(Duration(minutes: s.endMinutes));
        if (!end.isAfter(start)) end = start.add(const Duration(hours: 1));
        if (end.isAfter(now)) return (session: s, start: start, end: end, inProgress: !start.isAfter(now));
      }
    }
    return null;
  }

  // ───────────── Announcement notifications ─────────────
  // While the app is alive (open or in the background) new leader
  // announcements in any of the user's groups show as local notifications.
  // Notifications while the app is fully closed would need FCM + a Cloud
  // Function (Blaze plan).

  StreamSubscription? _userSub;
  final List<StreamSubscription> _announcementSubs = [];
  final Map<String, Timer> _eventDebounce = {};

  void startAnnouncementWatcher() {
    stopAnnouncementWatcher();
    final ref = _userDoc;
    if (ref == null || !canUseGroups) return;
    _userSub = ref.snapshots().listen((snap) {
      for (final s in _announcementSubs) {
        s.cancel();
      }
      _announcementSubs.clear();
      final names = snap.data()?['blocked'];
      blocked.value = {if (names is Map) for (final e in names.entries) '${e.key}': '${e.value}'};
      final ids = List<String>.from(snap.data()?['groupIds'] ?? const []);
      for (final gid in ids) {
        _announcementSubs.add(_group(gid)
            .collection('messages')
            .orderBy('createdAt', descending: true)
            .limit(5)
            .snapshots()
            .listen((ms) => _onMessages(gid, ms), onError: (_) {}));
        // Shared events: reminders even if the group page is never opened,
        // and a heads-up when someone posts a new one.
        _announcementSubs.add(events(gid).listen((es) {
          _eventDebounce[gid]?.cancel();
          _eventDebounce[gid] = Timer(const Duration(seconds: 3), () => _onEvents(gid, es));
        }, onError: (_) {}));
      }
    }, onError: (_) {});
  }

  void stopAnnouncementWatcher() {
    blocked.value = const {};
    _userSub?.cancel();
    _userSub = null;
    for (final t in _eventDebounce.values) {
      t.cancel();
    }
    _eventDebounce.clear();
    for (final s in _announcementSubs) {
      s.cancel();
    }
    _announcementSubs.clear();
  }

  Future<void> _onEvents(String gid, List<GroupEvent> es) async {
    final me = uid;
    String groupName = 'Your group';
    try {
      groupName = ((await _group(gid).get()).data()?['name'] as String?) ?? groupName;
    } catch (_) {}
    if (uid != me) return; // signed out meanwhile
    await scheduleEventReminders(gid, groupName, es);
    // Class reminders reach 7 days ahead: top them up here too, or they stop
    // for anyone who doesn't open the group page for a week.
    if (await reminderMinutesFor(gid) != null) {
      try {
        final classes = await sessions(gid).first.timeout(const Duration(seconds: 10));
        if (uid != me) return;
        await _scheduleClassReminders(gid, groupName, classes);
      } catch (e) {
        debugPrint('Group class reminders failed: $e');
      }
    }

    final prefs = await SharedPreferences.getInstance();
    final key = 'events_seen_$gid';
    final seen = prefs.getStringList(key);
    await prefs.setStringList(key, es.map((e) => e.id).toList());
    if (seen == null) return; // first run: don't announce old events
    final now = DateTime.now();
    final own = await eventReminders(gid);
    final classMinutes = await reminderMinutesFor(gid);
    for (final e in es.where((e) => !seen.contains(e.id) && (e.end ?? e.start).isAfter(now))) {
      final leads = leadsFor(e, own, classMinutes);
      await NotificationService().showNow(
        key: 'newevent|$gid|${e.id}',
        title: '📅 $groupName: ${e.title}',
        body: '${e.type} • ${DateFormat('EEE d MMM, HH:mm').format(e.start)} — '
            '${leads.isEmpty ? 'open the group to set a reminder' : 'reminder ${leads.map(NotificationService.describeLead).join(' & ')} before'}',
      );
    }
  }

  Future<void> _onMessages(String gid, QuerySnapshot<Map<String, dynamic>> ms) async {
    if (ms.metadata.hasPendingWrites) return;
    final me = uid;
    final prefs = await SharedPreferences.getInstance();
    if (me == null || uid != me) return; // signed out meanwhile
    final key = 'announcement_seen_$gid';
    final seen = prefs.getInt(key);
    final anns = ms.docs
        .map(GroupMessage.fromDoc)
        .where((m) => m.isAnnouncement && m.createdAt != null && m.senderId != uid && !blocked.value.containsKey(m.senderId))
        .toList();
    final newest = anns.isEmpty ? null : anns.map((m) => m.createdAt!.millisecondsSinceEpoch).reduce((a, b) => a > b ? a : b);
    if (seen == null) {
      // First run: don't replay old announcements.
      await prefs.setInt(key, newest ?? DateTime.now().millisecondsSinceEpoch);
      return;
    }
    final fresh = anns.where((m) => m.createdAt!.millisecondsSinceEpoch > seen).toList();
    if (fresh.isEmpty) return;
    await prefs.setInt(key, newest!);
    String groupName = 'Your group';
    try {
      groupName = ((await _group(gid).get()).data()?['name'] as String?) ?? groupName;
    } catch (_) {}
    for (final m in fresh) {
      await NotificationService().showNow(
        key: 'announcement|$gid|${m.id}',
        title: '📣 $groupName',
        body: '${m.senderName}: ${m.text}',
      );
    }
  }

  static String _remindKey(String gid) => 'group_remind_$gid';

  /// Minutes before a group class/event to notify this user (null = off).
  Future<int?> reminderMinutesFor(String gid) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_remindKey(gid));
  }

  Future<void> setReminderMinutes(String gid, int? minutes) async {
    final prefs = await SharedPreferences.getInstance();
    if (minutes == null) {
      await prefs.remove(_remindKey(gid));
      await _cancelKeys('${_remindKey(gid)}_keys');
    } else {
      await prefs.setInt(_remindKey(gid), minutes);
    }
  }

  // ───────────── Per-event reminders (each member chooses) ─────────────

  static String _eventRemindKey(String gid) => 'group_event_remind_$gid';

  /// This member's own reminders per event id (minutes before; empty = off).
  /// Events not in the map use the poster's suggestion.
  Future<Map<String, List<int>>> eventReminders(String gid) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_eventRemindKey(gid));
    if (raw == null) return {};
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return m.map((k, v) => MapEntry(k, [for (final x in v as List) (x as num).toInt()]));
    } catch (_) {
      return {};
    }
  }

  /// [minutes] null = follow the group's suggestion again.
  Future<void> setEventReminder(String gid, String eventId, List<int>? minutes) async {
    final all = await eventReminders(gid);
    minutes == null ? all.remove(eventId) : all[eventId] = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_eventRemindKey(gid), jsonEncode(all));
  }

  /// Lead times for one event: the member's choice, else the poster's
  /// suggestion, else the member's class reminder (the old behaviour).
  static List<int> leadsFor(GroupEvent e, Map<String, List<int>> own, int? classMinutes) =>
      own[e.id] ?? e.remindBefore ?? (classMinutes == null ? const [] : [classMinutes]);

  /// Schedules local notifications for the next 7 days of shared classes and
  /// upcoming shared events. Each member chooses their own lead time.
  Future<void> scheduleGroupReminders(String gid, String groupName, List<GroupSession> sessions, List<GroupEvent> events) async {
    await _scheduleClassReminders(gid, groupName, sessions);
    await scheduleEventReminders(gid, groupName, events);
  }

  Future<void> _scheduleClassReminders(String gid, String groupName, List<GroupSession> sessions) async {
    final minutes = await reminderMinutesFor(gid);
    await _cancelKeys('${_remindKey(gid)}_keys');
    if (minutes == null) return;

    final prefs = await SharedPreferences.getInstance();
    final keys = <String>[];
    final now = DateTime.now();
    for (var d = 0; d < 7; d++) {
      final date = DateTime(now.year, now.month, now.day + d);
      final dayName = DateFormat('EEEE').format(date);
      for (final s in sessions.where((s) => s.day == dayName)) {
        final start = date.add(Duration(minutes: s.startMinutes));
        final key = 'g|$gid|${DateFormat('yyyyMMdd').format(date)}|${s.id}';
        await NotificationService().scheduleOneOff(
          key: key,
          title: '$groupName: ${s.subject}',
          body: 'Starts at ${s.startTime}${s.room.isNotEmpty ? ' • ${s.room}' : ''}',
          at: start.subtract(Duration(minutes: minutes)),
        );
        keys.add(key);
      }
    }
    await prefs.setStringList('${_remindKey(gid)}_keys', keys);
  }

  /// Shared events in the next 60 days, at each member's chosen lead times.
  Future<void> scheduleEventReminders(String gid, String groupName, List<GroupEvent> events) async {
    final classMinutes = await reminderMinutesFor(gid);
    final own = await eventReminders(gid);
    await _cancelKeys('${_remindKey(gid)}_event_keys');

    final prefs = await SharedPreferences.getInstance();
    final keys = <String>[];
    final now = DateTime.now();
    for (final e in events.where((e) => e.start.isAfter(now) && e.start.difference(now).inDays < 60)) {
      for (final m in leadsFor(e, own, classMinutes).toSet()) {
        final at = e.start.subtract(Duration(minutes: m));
        if (at.isBefore(now)) continue;
        final key = 'g|$gid|event|${e.id}|$m';
        await NotificationService().scheduleOneOff(
          key: key,
          title: m == 0 ? '$groupName: ${e.title}' : '$groupName: ${e.title} in ${NotificationService.describeLead(m)}',
          body: '${e.type} • ${DateFormat('EEE d MMM, HH:mm').format(e.start)}${e.room.isNotEmpty ? ' • ${e.room}' : ''}',
          at: at,
        );
        keys.add(key);
      }
    }
    await prefs.setStringList('${_remindKey(gid)}_event_keys', keys);
  }

  Future<void> _cancelKeys(String listKey) async {
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getStringList(listKey) ?? const <String>[]) {
      await NotificationService().cancelOneOff(k);
    }
    await prefs.remove(listKey);
  }

  Future<void> cancelGroupReminders(String gid) async {
    await _cancelKeys('${_remindKey(gid)}_keys');
    await _cancelKeys('${_remindKey(gid)}_event_keys');
  }

  static String describeCountdown(DateTime start, DateTime now) {
    final mins = start.difference(now).inMinutes;
    if (isSameDate(start, now)) return 'in ${formatCountdown(mins)}';
    final days = dateOnly(start).difference(dateOnly(now)).inDays;
    return days == 1 ? 'tomorrow ${DateFormat('HH:mm').format(start)}' : DateFormat('EEE HH:mm').format(start);
  }
}
