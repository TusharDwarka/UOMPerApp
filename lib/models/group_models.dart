import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/time_utils.dart';

DateTime? _ts(dynamic v) {
  if (v is Timestamp) return v.toDate();
  if (v is String) return DateTime.tryParse(v);
  return null;
}

// Other people write these documents, so never trust their types: a cast that
// throws would break the whole list for everyone in the group.
String _s(dynamic v, [String fallback = '']) => v is String ? v : fallback;
int? _i(dynamic v) => v is num && v.isFinite ? v.toInt() : null;

/// A cohort / study group, e.g. "Data Science · Year 2".
class StudyGroup {
  final String id;
  final String name;
  final String description;
  final String programme;
  final int year; // 1..5
  final int semester; // 1..2
  final bool isPublic;
  final String ownerId;
  final bool membersCanPost;
  final int? colorValue;

  const StudyGroup({
    required this.id,
    required this.name,
    this.description = '',
    this.programme = '',
    this.year = 1,
    this.semester = 1,
    this.isPublic = true,
    required this.ownerId,
    this.membersCanPost = false,
    this.colorValue,
  });

  factory StudyGroup.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const {};
    return StudyGroup(
      id: doc.id,
      name: _s(d['name'], 'Group'),
      description: _s(d['description']),
      programme: _s(d['programme']),
      year: _i(d['year']) ?? 1,
      semester: _i(d['semester']) ?? 1,
      isPublic: d['isPublic'] != false,
      ownerId: _s(d['ownerId']),
      membersCanPost: d['membersCanPost'] == true,
      colorValue: _i(d['colorValue']),
    );
  }

  Map<String, dynamic> toMap() => {
        'name': name,
        'nameLower': name.toLowerCase(),
        'description': description,
        'programme': programme,
        'year': year,
        'semester': semester,
        'isPublic': isPublic,
        'ownerId': ownerId,
        'membersCanPost': membersCanPost,
        'colorValue': colorValue,
      };

  String get subtitle => [if (programme.isNotEmpty) programme, 'Y$year S$semester'].join(' · ');
}

class GroupMember {
  final String uid;
  final String displayName;
  final String role; // 'leader' | 'member'
  final DateTime? joinedAt;
  final int weeklyFocusMinutes;
  final String? statsWeek;
  final int tasksDone;
  final int streak;

  /// 'full' (name + progress), 'nameOnly', or 'hidden' from the ranking.
  final String rankVisibility;

  const GroupMember({
    required this.uid,
    required this.displayName,
    this.role = 'member',
    this.joinedAt,
    this.weeklyFocusMinutes = 0,
    this.statsWeek,
    this.tasksDone = 0,
    this.streak = 0,
    this.rankVisibility = 'full',
  });

  bool get isLeader => role == 'leader';

  factory GroupMember.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const {};
    final stats = d['stats'] is Map ? d['stats'] as Map : const {};
    return GroupMember(
      uid: doc.id,
      displayName: _s(d['displayName'], 'Student'),
      role: _s(d['role'], 'member'),
      joinedAt: _ts(d['joinedAt']),
      weeklyFocusMinutes: _i(stats['focusMinutes']) ?? 0,
      statsWeek: stats['week']?.toString(),
      tasksDone: _i(stats['tasksDone']) ?? 0,
      streak: _i(stats['streak']) ?? 0,
      rankVisibility: _s(d['rankVisibility'], 'full'),
    );
  }

  /// Leaderboard score: focus minutes this week + 20 per finished task +
  /// 10 per streak day. Stale stats from a previous week count as zero.
  int scoreFor(String currentWeek) {
    if (statsWeek != currentWeek || rankVisibility != 'full') return 0;
    return weeklyFocusMinutes + tasksDone * 20 + streak * 10;
  }
}

/// A recurring class on the group's shared timetable.
class GroupSession {
  final String id;
  final String subject;
  final String day; // Monday..Sunday
  final String startTime;
  final String endTime;
  final String room;
  final String? meetingLink;
  final String? createdByName;

  const GroupSession({
    required this.id,
    required this.subject,
    required this.day,
    required this.startTime,
    required this.endTime,
    this.room = '',
    this.meetingLink,
    this.createdByName,
  });

  int get startMinutes => parseMinutes(startTime) ?? 0;
  int get endMinutes => parseMinutes(endTime) ?? 0;

  factory GroupSession.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const {};
    return GroupSession(
      id: doc.id,
      subject: _s(d['subject']),
      day: _s(d['day'], 'Monday'),
      startTime: _s(d['startTime'], '09:00'),
      endTime: _s(d['endTime'], '10:00'),
      room: _s(d['room']),
      meetingLink: d['meetingLink']?.toString(),
      createdByName: d['createdByName']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => {
        'subject': subject,
        'day': day,
        'startTime': normalizeTime(startTime),
        'endTime': normalizeTime(endTime),
        'room': room,
        'meetingLink': meetingLink,
        'createdByName': createdByName,
      };
}

/// A dated shared item: deadline, exam, event, meetup.
class GroupEvent {
  final String id;
  final String title;
  final String type;
  final DateTime start;
  final DateTime? end;
  final String room;
  final String? meetingLink;
  final int? colorValue;
  final String? createdByName;
  final String? notes;

  /// Reminder the poster suggests, in minutes before [start] (e.g. 4320 =
  /// 3 days). Each member can still pick their own.
  final List<int>? remindBefore;

  const GroupEvent({
    required this.id,
    required this.title,
    this.type = 'Event',
    required this.start,
    this.end,
    this.room = '',
    this.meetingLink,
    this.colorValue,
    this.createdByName,
    this.notes,
    this.remindBefore,
  });

  factory GroupEvent.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const {};
    return GroupEvent(
      id: doc.id,
      title: _s(d['title']),
      type: _s(d['type'], 'Event'),
      start: _ts(d['start']) ?? DateTime.now(),
      end: _ts(d['end']),
      room: _s(d['room']),
      meetingLink: d['meetingLink']?.toString(),
      colorValue: _i(d['colorValue']),
      createdByName: d['createdByName']?.toString(),
      notes: d['notes']?.toString(),
      remindBefore: d['remindBefore'] is List ? [for (final m in d['remindBefore'] as List) if (m is num) m.toInt()] : null,
    );
  }

  Map<String, dynamic> toMap() => {
        'title': title,
        'type': type,
        'start': Timestamp.fromDate(start),
        'end': end == null ? null : Timestamp.fromDate(end!),
        'room': room,
        'meetingLink': meetingLink,
        'colorValue': colorValue,
        'createdByName': createdByName,
        'notes': notes,
        'remindBefore': remindBefore,
      };
}

class GroupMessage {
  final String id;
  final String text;
  final String senderId;
  final String senderName;
  final DateTime? createdAt;
  final bool isAnnouncement;

  const GroupMessage({
    required this.id,
    required this.text,
    required this.senderId,
    required this.senderName,
    this.createdAt,
    this.isAnnouncement = false,
  });

  factory GroupMessage.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const {};
    return GroupMessage(
      id: doc.id,
      text: _s(d['text']),
      senderId: _s(d['senderId']),
      senderName: _s(d['senderName'], 'Student'),
      createdAt: _ts(d['createdAt']),
      isAnnouncement: d['kind'] == 'announcement',
    );
  }
}
