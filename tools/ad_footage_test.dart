// Films the real screens (demo data, real database) for the ad videos.
//   OUT=<dir> flutter test tools/ad_footage_test.dart        all clips
//   ... --plain-name home                                    one clip
// Needs ffmpeg on PATH. Output: <dir>/<clip>.mp4, 30 fps, no sound.
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:isar_community/isar.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:uom_per_app/models/academic_task.dart';
import 'package:uom_per_app/models/class_session.dart';
import 'package:uom_per_app/models/group_models.dart';
import 'package:uom_per_app/models/module_record.dart';
import 'package:uom_per_app/models/note.dart';
import 'package:uom_per_app/providers/focus_provider.dart';
import 'package:uom_per_app/providers/note_provider.dart';
import 'package:uom_per_app/providers/record_provider.dart';
import 'package:uom_per_app/providers/resource_provider.dart';
import 'package:uom_per_app/providers/theme_provider.dart';
import 'package:uom_per_app/providers/timetable_provider.dart';
import 'package:uom_per_app/screens/dashboard_tab.dart';
import 'package:uom_per_app/screens/focus_screen.dart';
import 'package:uom_per_app/screens/grades_screen.dart';
import 'package:uom_per_app/screens/group_detail_screen.dart';
import 'package:uom_per_app/screens/home_screen.dart';
import 'package:uom_per_app/screens/notes_tab.dart';
import 'package:uom_per_app/screens/schedule_tab.dart';
import 'package:uom_per_app/screens/todo_board_tab.dart';
import 'package:uom_per_app/services/activity_log.dart';
import 'package:uom_per_app/services/group_service.dart';
import 'package:uom_per_app/services/isar_service.dart';
import 'package:uom_per_app/services/sync_service.dart';
import 'package:uom_per_app/theme/app_theme.dart';
import 'package:uom_per_app/widgets/desktop_shell.dart';

import '../test/screens_overflow_test.dart' show FakeGroupService;

// ───────────────────────── Setup ─────────────────────────

late Directory _dir;
late IsarService _isar;
final _out = Platform.environment['OUT'] ?? '${Directory.systemTemp.path}/ad_footage';

Future<void> _setUpAll() async {
  Future<ByteData> read(String path) => File(path).readAsBytes().then((b) => ByteData.view(b.buffer));
  final material = '${Platform.environment['FLUTTER_ROOT'] ?? 'C:/flutter'}/bin/cache/artifacts/material_fonts';
  Future<void> font(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(read(f));
    }
    await loader.load();
  }

  const win = 'C:/Windows/Fonts';
  await font('Roboto', [for (final w in ['light', 'regular', 'medium', 'bold', 'black']) '$material/roboto-$w.ttf']);
  await font('MaterialIcons', ['$material/materialicons-regular.otf']);
  await font('Segoe UI', [for (final f in ['segoeui', 'seguisb', 'segoeuib', 'segoeuil']) '$win/$f.ttf']);
  await font('Georgia', ['$win/georgia.ttf']);
  await font('Emoji', ['$win/seguiemj.ttf']);

  final config = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync()) as Map;
  final libs = (config['packages'] as List).firstWhere((p) => p['name'] == 'isar_community_flutter_libs');
  await Isar.initializeIsarCore(
      libraries: {Abi.current(): Uri.parse('${libs['rootUri']}/').resolve('windows/libisar.dll').toFilePath()});
  _dir = await Directory.systemTemp.createTemp('uomper_footage');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => _dir.path);
  _isar = IsarService();
  await _isar.db;
  await Directory(_out).create(recursive: true);
}

/// Text whose style names no font is drawn as boxes in tests.
ThemeData _theme(ThemeData t, String family) {
  final button = WidgetStatePropertyAll(TextStyle(fontFamily: family, fontWeight: FontWeight.w600));
  return t.copyWith(
    textTheme: t.textTheme.apply(fontFamily: family, fontFamilyFallback: const ['Emoji']),
    primaryTextTheme: t.primaryTextTheme.apply(fontFamily: family),
    textButtonTheme: TextButtonThemeData(style: t.textButtonTheme.style?.copyWith(textStyle: button)),
    filledButtonTheme: FilledButtonThemeData(style: t.filledButtonTheme.style?.copyWith(textStyle: button)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: t.outlinedButtonTheme.style?.copyWith(textStyle: button)),
  );
}

// ───────────────────────── Demo data ─────────────────────────

final _now = DateTime.now();
final _monday = DateTime(_now.year, _now.month, _now.day - (_now.weekday - 1));
String _day(int i) => DateFormat('EEEE').format(_monday.add(Duration(days: i)));
String _hm(int minutes) => '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

/// Today's classes sit around the time of filming, so Home shows a next class.
List<ClassSession> _sessions() {
  final next = min(((_now.hour * 60 + _now.minute + 20) / 30).ceil() * 30, 20 * 60);
  ClassSession c(String subject, String code, String d, String start, String end, String room, {String? link}) =>
      ClassSession(subject: subject, moduleCode: code, day: d, startTime: start, endTime: end, room: room, meetingLink: link);
  final today = _now.weekday - 1;
  final week = <int, List<ClassSession>>{
    0: [c('Data Structures', 'CS2001', _day(0), '09:00', '11:00', 'LT 2'), c('Databases', 'CS2010', _day(0), '13:00', '14:30', 'Lab 3')],
    1: [
      c('Mobile Computing', 'CS2040', _day(1), '10:00', '12:00', 'Online', link: 'https://meet.google.com/abc-defg-hij'),
      c('Statistics', 'MA2002', _day(1), '14:00', '16:00', 'ENG 1'),
    ],
    2: [c('Data Structures', 'CS2001', _day(2), '09:00', '11:00', 'LT 2'), c('Databases', 'CS2010', _day(2), '13:00', '14:30', 'Lab 3')],
    3: [
      c('Mobile Computing', 'CS2040', _day(3), '10:00', '12:00', 'Online', link: 'https://meet.google.com/abc-defg-hij'),
      c('Statistics', 'MA2002', _day(3), '15:00', '16:30', 'ENG 1'),
    ],
    4: [c('Software Engineering', 'CS2030', _day(4), '09:00', '12:00', 'NAC 2.12')],
  };
  week[today] = [
    c('Software Engineering', 'CS2030', _day(today), '09:00', '11:00', 'NAC 2.12'),
    c('Databases', 'CS2010', _day(today), _hm(next), _hm(next + 90), 'Lab 3'),
    c('Data Structures', 'CS2001', _day(today), _hm(next + 120), _hm(next + 180), 'LT 2'),
  ];
  return [for (final d in week.values) ...d];
}

List<AcademicTask> _tasks() {
  AcademicTask t(String title, String subject, String type, int days, {String status = TaskStatus.todo, int? priority}) {
    final task = AcademicTask(
        title: title, subject: subject, type: type, dueDate: _now.add(Duration(days: days)), status: status, isCompleted: status == TaskStatus.done);
    if (priority != null) task.priority = priority;
    SyncService.stamp(task);
    return task;
  }

  return [
    t('Linked list assignment', 'Data Structures', 'Assignment', 2, priority: 2),
    t('Quiz 2', 'Software Engineering', 'Test', 3),
    t('Midterm', 'Statistics', 'Exam', 6),
    t('ER diagram', 'Databases', 'Homework', 1, status: TaskStatus.doing),
    t('App prototype', 'Mobile Computing', 'Project', 10, status: TaskStatus.doing),
    t('Lab report 1', 'Databases', 'Homework', 0, status: TaskStatus.done),
  ];
}

List<ModuleRecord> _records() => [
      ModuleRecord(name: 'Data Structures', code: 'CS2001', credits: 4, year: 2, semester: 1, parts: [
        AssessmentPart(name: 'Test 1', weight: 20, score: 16, outOf: 20),
        AssessmentPart(name: 'Test 2', weight: 20, score: 14, outOf: 20),
        AssessmentPart(name: 'Assignment', weight: 10, score: 78),
        AssessmentPart(name: 'Final exam', weight: 50),
      ]),
      ModuleRecord(name: 'Databases', code: 'CS2010', credits: 3, year: 2, semester: 1, parts: [
        AssessmentPart(name: 'Lab reports', weight: 30, score: 72),
        AssessmentPart(name: 'Final exam', weight: 70),
      ]),
      ModuleRecord(name: 'Web Development', code: 'CS2015', credits: 3, year: 2, semester: 1, status: ModuleStatus.ended, mark: 74),
      ModuleRecord(name: 'Mobile Computing', code: 'CS2040', credits: 3, year: 2, semester: 1, parts: [
        AssessmentPart(name: 'Coursework', weight: 40, score: 68),
        AssessmentPart(name: 'Final exam', weight: 60),
      ]),
      ModuleRecord(name: 'Statistics', code: 'MA2002', credits: 3, year: 2, semester: 1),
      ModuleRecord(name: 'Programming II', credits: 3, year: 1, semester: 2, status: ModuleStatus.ended, mark: 66),
      ModuleRecord(name: 'Discrete Maths', credits: 3, year: 1, semester: 2, status: ModuleStatus.ended, mark: 58),
      ModuleRecord(name: 'Programming I', credits: 3, year: 1, semester: 1, status: ModuleStatus.ended, mark: 71),
      ModuleRecord(name: 'Maths for Computing', credits: 3, year: 1, semester: 1, status: ModuleStatus.ended, mark: 55),
    ];

List<Note> _notes() => [
      Note(
          title: 'Trees and graphs',
          content: '# Before the test\n☑ Binary search trees\n☐ AVL rotations\n☐ Dijkstra by hand\n**Ask** about red-black trees',
          subject: 'Data Structures',
          colorIndex: 1,
          timestamp: _now),
      Note(title: 'Normal forms', content: '• 1NF: atomic values\n• 2NF: whole key\n• 3NF: nothing but the key', subject: 'Databases', colorIndex: 3, timestamp: _now),
      Note(title: 'Project ideas', content: '• Bus tracker\n• Canteen queue\n• Study buddy', subject: 'Mobile Computing', colorIndex: 0, timestamp: _now),
    ];

String _activity() {
  final rnd = Random(7);
  return jsonEncode({
    for (var d = 0; d < 180; d++)
      if (rnd.nextDouble() < 0.62)
        DateFormat('yyyy-MM-dd').format(_now.subtract(Duration(days: d))): {'tasks': rnd.nextInt(5), 'notes': rnd.nextInt(3)},
  });
}

class _DemoGroups extends FakeGroupService {
  _DemoGroups() : super([for (final s in _sessions()) GroupSession(id: '${s.day}${s.startTime}', subject: s.subject, day: s.day, startTime: s.startTime, endTime: s.endTime, room: s.room)]);

  final _chat = StreamController<List<GroupMessage>>.broadcast();
  final list = <GroupMessage>[
    GroupMessage(id: '1', text: 'Databases moves to Lab 5 next week', senderId: 'a', senderName: 'Aisha', createdAt: _now.subtract(const Duration(minutes: 42)), isAnnouncement: true),
    GroupMessage(id: '2', text: 'Anyone started the linked list one?', senderId: 'b', senderName: 'Kevin', createdAt: _now.subtract(const Duration(minutes: 9))),
    GroupMessage(id: '3', text: 'Yes, question 3 is the hard part', senderId: 'c', senderName: 'Priya', createdAt: _now.subtract(const Duration(minutes: 6))),
  ];

  void say(String who, String text) {
    list.add(GroupMessage(id: '${list.length + 1}', text: text, senderId: who, senderName: who == 'me' ? 'Me' : who, createdAt: DateTime.now()));
    _chat.add([...list.reversed]);
  }

  @override
  String get displayName => 'Me';
  @override
  Stream<StudyGroup?> watchGroup(String gid) => Stream.value(const StudyGroup(id: 'g', name: 'Computer Science Y2', ownerId: 'a', programme: 'BSc Computing', year: 2, semester: 1));
  @override
  Stream<List<GroupMember>> members(String gid) => Stream.value([
        GroupMember(uid: 'a', displayName: 'Aisha', role: 'leader', weeklyFocusMinutes: 410, statsWeek: GroupService.weekKey(_now), tasksDone: 9, streak: 6),
        GroupMember(uid: 'me', displayName: 'Me', role: 'member', weeklyFocusMinutes: 450, statsWeek: GroupService.weekKey(_now), tasksDone: 11, streak: 7),
        GroupMember(uid: 'b', displayName: 'Kevin', role: 'member', weeklyFocusMinutes: 265, statsWeek: GroupService.weekKey(_now), tasksDone: 5, streak: 2),
        GroupMember(uid: 'c', displayName: 'Priya', role: 'member', weeklyFocusMinutes: 330, statsWeek: GroupService.weekKey(_now), tasksDone: 7, streak: 4),
      ]);
  @override
  Stream<List<GroupEvent>> events(String gid) => Stream.value([
        GroupEvent(id: 'e2', title: 'Group revision', type: 'Meeting', start: DateTime(_now.year, _now.month, _now.day + 3, 14), room: 'Library'),
        GroupEvent(id: 'e1', title: 'Statistics midterm', type: 'Exam', start: DateTime(_now.year, _now.month, _now.day + 6, 9), room: 'Main Hall'),
      ]);
  @override
  Stream<List<GroupMessage>> messages(String gid, {int limit = 150}) async* {
    yield [...list.reversed];
    yield* _chat.stream;
  }

  @override
  Future<void> sendMessage(String gid, String text, {bool announcement = false}) async => say('me', text);
}

// ───────────────────────── Camera ─────────────────────────

class _Film {
  final WidgetTester t;
  final double scale;
  final GlobalKey _lens = GlobalKey();
  final _finger = ValueNotifier<(Offset, bool)?>(null);
  late Process _ffmpeg;
  late Size _size;
  late String _name;
  var _frames = 0;
  final _taps = <double>[];
  final bool mouse;
  _Film(this.t, this.scale, {required this.mouse});

  ui.PointerDeviceKind get _kind => mouse ? ui.PointerDeviceKind.mouse : ui.PointerDeviceKind.touch;

  Widget wrap(Widget app) => RepaintBoundary(
        key: _lens,
        child: Directionality(
          textDirection: ui.TextDirection.ltr,
          child: Stack(children: [
            app,
            IgnorePointer(
              child: ValueListenableBuilder(
                valueListenable: _finger,
                builder: (_, f, child) => f == null
                    ? const SizedBox.expand()
                    : CustomPaint(size: Size.infinite, painter: _Touch(f.$1, f.$2, mouse)),
              ),
            ),
          ]),
        ),
      );

  Future<void> roll(String name) async {
    _size = t.view.physicalSize;
    _name = name;
    await t.runAsync(() async {
      _ffmpeg = await Process.start('ffmpeg', [
        '-y', '-v', 'error', '-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', '${_size.width.toInt()}x${_size.height.toInt()}', '-r', '30', '-i', '-',
        '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '14', '-g', '15', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', '$_out/$name.mp4',
      ]);
      unawaited(_ffmpeg.stdout.drain<void>());
      unawaited(_ffmpeg.stderr.transform(utf8.decoder).forEach(debugPrint));
    });
  }

  Future<void> cut() async {
    await t.runAsync(() async {
      await _ffmpeg.stdin.close();
      expect(await _ffmpeg.exitCode, 0);
      await File('$_out/$_name.json').writeAsString(jsonEncode({'seconds': _frames / 30, 'taps': _taps}));
    });
  }

  Future<void> hold(double seconds, [FutureOr<void> Function(double p)? each]) async {
    final n = max(1, (seconds * 30).round());
    for (var i = 1; i <= n; i++) {
      await each?.call(i / n);
      await t.pump(const Duration(microseconds: 33333));
      if (_nameFonts()) await t.pump(Duration.zero);
      await t.runAsync(() async {
        final image = await (_lens.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: scale);
        final data = await image.toByteData();
        image.dispose();
        _ffmpeg.stdin.add(data!.buffer.asUint8List());
        await _ffmpeg.stdin.flush();
      });
      _frames++;
    }
  }

  /// Text whose style names no font would be drawn as boxes here.
  bool _nameFonts() {
    var changed = false;
    for (final r in t.allRenderObjects.whereType<RenderParagraph>()) {
      final span = r.text;
      if (span is! TextSpan || span.style?.fontFamily != null) continue;
      r.text = TextSpan(
          text: span.text, children: span.children,
          style: (span.style ?? const TextStyle()).copyWith(fontFamily: mouse ? 'Segoe UI' : 'Roboto', fontFamilyFallback: const ['Emoji']));
      changed = true;
    }
    return changed;
  }

  /// Lets database work finish off camera: the test harness is far slower than a phone.
  Future<void> settle() async {
    for (var i = 0; i < 60; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
    }
  }

  static double _ease(double x) => Curves.easeInOutCubic.transform(x);

  Offset _at = Offset.zero;
  Future<void> go(Offset to, {double seconds = 0.45}) async {
    final from = _finger.value == null ? to + const Offset(60, 120) : _at;
    await hold(seconds, (p) => _finger.value = (_at = Offset.lerp(from, to, _ease(p))!, false));
  }

  Future<void> tap(Finder f, {double after = 0.9, Offset nudge = Offset.zero}) => tapAt(t.getCenter(f) + nudge, after: after);

  Future<void> tapAt(Offset o, {double after = 0.9}) async {
    await go(o);
    _taps.add(_frames / 30);
    _finger.value = (o, true);
    final g = await t.startGesture(o, kind: _kind);
    await hold(0.12);
    await g.up();
    _finger.value = (o, false);
    await hold(0.2);
    _finger.value = null;
    await hold(after);
  }

  Future<void> swipe(Offset from, double dy, {double seconds = 0.9, double after = 0.6}) async {
    await drag(from, from + Offset(0, dy), seconds: seconds, after: after);
  }

  /// [grab] is how long the finger rests first (a held card can be dragged).
  Future<void> drag(Offset from, Offset to, {double seconds = 0.9, double after = 0.6, double grab = 0, double rest = 0.1}) async {
    if (_finger.value == null) await go(from, seconds: 0.4);
    final g = await t.startGesture(from, kind: _kind);
    if (grab > 0) {
      _taps.add(_frames / 30);
      _finger.value = (from, true);
      await hold(grab);
    }
    await hold(seconds, (p) async {
      final at = Offset.lerp(from, to, _ease(p))!;
      await g.moveTo(at);
      _finger.value = (_at = at, true);
    });
    await hold(rest); // let go standing still: no fling
    await g.up();
    _finger.value = null;
    await hold(after);
  }

  Future<void> type(Finder field, String text, {double after = 0.5}) async {
    await t.showKeyboard(field);
    for (var i = 1; i <= text.length; i++) {
      t.testTextInput.updateEditingValue(TextEditingValue(text: text.substring(0, i), selection: TextSelection.collapsed(offset: i)));
      await hold(0.06);
    }
    await hold(after);
  }
}

class _Touch extends CustomPainter {
  final Offset at;
  final bool down, mouse;
  _Touch(this.at, this.down, this.mouse);
  @override
  void paint(Canvas canvas, Size size) {
    if (mouse) {
      final arrow = Path()
        ..addPolygon([for (final (x, y) in const [(0, 0), (0, 19), (4.6, 14.8), (7.6, 21.6), (10.8, 20.2), (7.9, 13.6), (14, 13.4)]) at + Offset(x.toDouble(), y.toDouble())], true);
      canvas.drawPath(arrow, Paint()..color = const Color(0xFFFFFFFF));
      canvas.drawPath(arrow, Paint()..color = const Color(0xFF101014)..style = PaintingStyle.stroke..strokeWidth = 1.3);
      return;
    }
    final r = down ? 17.0 : 21.0;
    canvas.drawCircle(at, r, Paint()..color = Color.fromRGBO(41, 98, 255, down ? 0.45 : 0.24));
    canvas.drawCircle(at, r, Paint()..color = const Color(0xCCFFFFFF)..style = PaintingStyle.stroke..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_Touch old) => old.at != at || old.down != down;
}

// ───────────────────────── App ─────────────────────────

const _dests = [
  NavDest(Icons.grid_view_rounded, 'Home'), NavDest(Icons.view_timeline_rounded, 'Schedule'), NavDest(Icons.calendar_month_rounded, 'Hub'),
  NavDest(Icons.view_kanban_rounded, 'Board'), NavDest(Icons.folder_rounded, 'Files'),
];
const _more = {7: NavDest(Icons.timer_rounded, 'Focus'), 5: NavDest(Icons.sticky_note_2_rounded, 'Notes'), 9: NavDest(Icons.workspace_premium_rounded, 'Grades')};

/// The phone's or the PC's shell with its real bar, without the pages that need Firebase.
class _Shell extends StatefulWidget {
  final int start;
  final bool desktop;
  const _Shell({required this.start, required this.desktop});
  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  late int _i = widget.start;
  Widget get _page => switch (_i) {
        AppPage.schedule => const ScheduleTab(),
        AppPage.board => const TodoBoardTab(),
        AppPage.focus => const FocusScreen(),
        AppPage.grades => const GradesScreen(),
        AppPage.notes => const NotesScreen(),
        _ => const DashboardTab(),
      };

  @override
  Widget build(BuildContext context) {
    void go(int i) => setState(() => _i = i);
    if (widget.desktop) {
      return HomeNavigation(goTo: go, child: Scaffold(body: DesktopShell(selected: _i, onSelect: go, body: _page)));
    }
    final inBar = _i < _dests.length;
    return HomeNavigation(
      goTo: go,
      child: Scaffold(
        backgroundColor: Palette.of(context).canvas,
        resizeToAvoidBottomInset: false,
        body: _page,
        bottomNavigationBar: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: PillNavBar(
              items: [..._dests, inBar ? const NavDest(Icons.more_horiz_rounded, 'More') : _more[_i]!],
              selected: inBar ? _i : _dests.length,
              onTap: go,
            ),
          ),
        ),
      ),
    );
  }
}

typedef _Scene = Future<void> Function(_Film film, WidgetTester t, TimetableProvider timetable);

void _clip(String name, _Scene scene, {int page = AppPage.home, bool desktop = false, bool dark = false, bool emptyTimetable = false, _DemoGroups? group}) {
  testWidgets(name, (t) async {
    SharedPreferences.setMockInitialValues({ActivityLog.prefsKey: _activity(), 'hasCompletedSetup': true, 'courseName': 'BSc Computing'});
    await ActivityLog.instance.load();
    t.view.physicalSize = desktop ? const Size(1920, 1200) : const Size(780, 1688);
    t.view.devicePixelRatio = desktop ? 4 / 3 : 2;
    if (!desktop) t.view.padding = const FakeViewPadding(top: 48, bottom: 32);
    addTearDown(t.view.reset);

    final sync = SyncService(_isar);
    final timetable = TimetableProvider(_isar, sync);
    final notes = NoteProvider(_isar, sync);
    final focus = FocusProvider();
    await t.runAsync(() async {
      final db = await _isar.db;
      await db.writeTxn(() async {
        await db.clear();
        if (!emptyTimetable) await db.classSessions.putAll(_sessions());
        await db.academicTasks.putAll(_tasks());
        await db.notes.putAll(_notes());
      });
      final data = (await db.classSessions.where().findAll(), await db.academicTasks.where().findAll());
      timetable.debugSetData(
          sessions: data.$1, tasks: data.$2, courseName: 'BSc Computing', studyYear: 2, semester: 1,
          semesterStart: _monday.subtract(const Duration(days: 35)));
      await notes.loadNotes();
      await focus.load();
    });
    for (var d = 0; d < 7; d++) {
      focus.addMinutes([50, 95, 30, 120, 75, 20, 60][d], day: _now.subtract(Duration(days: d)));
    }

    debugDisableShadows = false; // tests draw them as hard blocks
    final film = _Film(t, t.view.devicePixelRatio, mouse: desktop);
    final family = desktop ? 'Segoe UI' : 'Roboto';
    final home = group == null ? _Shell(start: page, desktop: desktop) : const GroupDetailScreen(groupId: 'g');
    await t.pumpWidget(MultiProvider(
      providers: [
        Provider<SyncService>.value(value: sync),
        Provider<GroupService>.value(value: group ?? _DemoGroups()),
        ChangeNotifierProvider.value(value: timetable),
        ChangeNotifierProvider.value(value: notes),
        ChangeNotifierProvider(create: (_) => ResourceProvider(_isar, sync)),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider.value(value: focus),
        ChangeNotifierProvider<ActivityLog>.value(value: ActivityLog.instance),
        ChangeNotifierProvider(create: (ctx) => RecordProvider(null, ctx.read<TimetableProvider>().setEndedModules)..debugSetData(records: _records())),
      ],
      child: film.wrap(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(dark ? AppTheme.dark() : AppTheme.light(), family),
        home: DefaultTextStyle.merge(style: TextStyle(fontFamily: family), child: home),
      )),
    ));
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 150));
    }
    await film.roll(name);
    addTearDown(film._ffmpeg.kill); // or a failed take keeps the run alive
    await scene(film, t, timetable);
    await film.cut();
    await t.pumpWidget(const SizedBox());
    focus.dispose();
    debugDisableShadows = true;
  }, variant: TargetPlatformVariant.only(desktop ? TargetPlatform.windows : TargetPlatform.android), timeout: const Timeout(Duration(minutes: 5)));
}

void main() {
  setUpAll(_setUpAll);
  tearDownAll(() async {
    await (await _isar.db).close();
    await _dir.delete(recursive: true);
  });

  _clip('home', (f, t, _) async {
    await f.hold(1.6);
    await f.swipe(const Offset(195, 640), -340, seconds: 1.3, after: 1.6);
  });

  _clip('schedule', page: AppPage.schedule, (f, t, _) async {
    await f.hold(1.2);
    await f.tap(find.text('Week'), after: 1.6);
    await f.tap(find.text('Month'), after: 1.8);
  });

  _clip('cancel', page: AppPage.schedule, (f, t, _) async {
    await f.hold(0.5);
    await f.tap(find.text('Databases').first, after: 0.9);
    await f.tap(find.textContaining('Lecturer cancelled'), after: 2.2);
  });

  _clip('board', page: AppPage.board, (f, t, _) async {
    await f.hold(0.6);
    await f.drag(t.getCenter(find.text('Quiz 2')), t.getCenter(find.text('Done')), grab: 0.7, seconds: 1.0, rest: 0.4, after: 2.4);
  });

  _clip('add', page: AppPage.board, (f, t, _) async {
    await f.hold(0.5);
    await f.tap(find.byTooltip('Add'), after: 0.5);
    await f.type(find.byType(TextField).first, 'Lab report 2', after: 0.3);
    await f.tap(find.widgetWithText(ChoiceChip, 'Homework'), after: 0.2);
    await f.tap(find.widgetWithText(ChoiceChip, 'Databases'), after: 0.3);
    await f.swipe(const Offset(195, 720), -600, seconds: 0.6, after: 0);
    await f.swipe(const Offset(195, 720), -600, seconds: 0.6, after: 0.2);
    await f.tap(find.text('Add').last, after: 0);
    await f.settle();
    await f.hold(2.0);
  });

  _clip('grades', page: AppPage.grades, (f, t, _) async {
    await f.hold(1.4);
    await f.tap(find.text('Data Structures').first, after: 1.2);
    await f.swipe(const Offset(195, 700), -560, seconds: 1.2, after: 2.6);
  });

  _clip('cpa', page: AppPage.grades, (f, t, _) async {
    await f.hold(0.5);
    await f.tap(find.text('CPA calculator'), after: 1.0);
    final s = t.getRect(find.byType(Slider));
    // 60 to 70 on a 40-85 scale, inside the slider's 24 px margins.
    Offset at(double v) => Offset(s.left + 24 + (s.width - 48) * (v - 40) / 45, s.center.dy);
    await f.drag(at(60), at(70), seconds: 1.4, after: 2.4);
  });

  _clip('focus', page: AppPage.focus, (f, t, _) async {
    await f.hold(0.5);
    await f.tap(find.textContaining('Start 25 min'), after: 2.5);
  });

  _clip('notes', page: AppPage.notes, (f, t, _) async => f.hold(2.0));

  _clip('group_copy', group: _DemoGroups(), emptyTimetable: true, (f, t, _) async {
    await f.hold(1.4);
    await f.tap(find.text('Copy to my schedule'), after: 0.1);
    await f.settle();
    await f.hold(2.4);
  });

  final chat = _DemoGroups();
  _clip('group_chat', group: chat, (f, t, _) async {
    await f.hold(0.3);
    await f.tap(find.text('Chat'), after: 0.8);
    await f.type(find.byType(TextField), 'Library at 2?', after: 0.2);
    await f.tap(find.byIcon(Icons.send_rounded), after: 0.9);
    chat.say('Kevin', "I'm in");
    await f.hold(0.8);
    chat.say('Priya', 'Same, saving you a seat');
    await f.hold(1.6);
  });

  _clip('group_events', group: _DemoGroups(), (f, t, _) async {
    await f.hold(0.4);
    await f.tap(find.text('Events'), after: 1.6);
  });

  _clip('group_rank', group: _DemoGroups(), (f, t, _) async {
    await f.hold(0.2);
    await t.ensureVisible(find.text('Ranking'));
    await f.hold(0.4);
    await f.tap(find.text('Ranking'), after: 2.0);
  });

  // ── Windows ──

  _clip('pc_board', page: AppPage.board, desktop: true, dark: true, (f, t, timetable) async {
    await f.hold(1.2);
    // What sync does when another device adds a task.
    unawaited(timetable.addTask('Lab report 2', 'Databases', 'Homework', DateTime(_now.year, _now.month, _now.day, 23, 59)));
    await f.hold(3.4);
  });

  _clip('pc_tour', desktop: true, dark: true, (f, t, _) async {
    await f.hold(1.2);
    await f.tap(find.text('Jump to…').first, after: 0.5);
    await f.type(find.byType(TextField).last, 'grades', after: 0.4);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await f.hold(2.4);
  });

  _clip('pc_week', page: AppPage.schedule, desktop: true, dark: true, (f, t, _) async {
    await f.hold(0.6);
    await f.tap(find.text('Week').first, after: 2.0);
  });
}
