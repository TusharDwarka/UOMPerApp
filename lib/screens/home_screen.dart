import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/resource_provider.dart';
import '../services/notification_service.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_shell.dart';
import '../widgets/folder_picker.dart';
import '../widgets/ui.dart';
import 'academic_tab.dart';
import 'dashboard_tab.dart';
import 'focus_screen.dart';
import 'grades_screen.dart';
import 'notes_tab.dart';
import 'groups_screen.dart';
import 'resources_tab.dart';
import 'schedule_tab.dart';
import 'settings_tab.dart';
import 'todo_board_tab.dart';

/// Page indices. Mobile shows the user's first [barSlots] pages (see
/// [navOrderFrom]) in the pill bar plus "More".
class AppPage {
  static const home = 0, schedule = 1, hub = 2, board = 3, files = 4, notes = 5, groups = 6, focus = 7, settings = 8;
  static const grades = 9;
  static const count = 10, barSlots = 5;
}

const _navOrderKey = 'nav_order_v2';

/// Pre-3.6 order had Bus at index 4: drop it and shift the pages after it.
List<String>? migrateNavOrderV1(List<String>? old) => old == null
    ? null
    : [
        for (final s in old)
          if (int.tryParse(s) case final i? when i != 4) '${i > 4 ? i - 1 : i}'
      ];

/// Saved page order → full valid order: keeps the user's order, drops
/// unknown/duplicate entries and appends pages added in newer versions.
List<int> navOrderFrom(List<String>? saved) {
  final order = <int>{};
  for (final s in saved ?? const <String>[]) {
    final i = int.tryParse(s);
    if (i != null && i >= 0 && i < AppPage.count) order.add(i);
  }
  return [...order, for (var i = 0; i < AppPage.count; i++) if (!order.contains(i)) i];
}

class NavDest {
  final IconData icon;
  final String label;
  const NavDest(this.icon, this.label);
}

const _destinations = <NavDest>[
  NavDest(Icons.grid_view_rounded, 'Home'),
  NavDest(Icons.view_timeline_rounded, 'Schedule'),
  NavDest(Icons.calendar_month_rounded, 'Hub'),
  NavDest(Icons.view_kanban_rounded, 'Board'),
  NavDest(Icons.folder_rounded, 'Files'),
  NavDest(Icons.sticky_note_2_rounded, 'Notes'),
  NavDest(Icons.groups_rounded, 'Groups'),
  NavDest(Icons.timer_rounded, 'Focus'),
  NavDest(Icons.settings_rounded, 'Settings'),
  NavDest(Icons.workspace_premium_rounded, 'Grades'),
];

/// Lets any screen switch tabs, e.g. the dashboard's quick tiles.
class HomeNavigation extends InheritedWidget {
  final ValueChanged<int> goTo;
  const HomeNavigation({super.key, required this.goTo, required super.child});

  static void of(BuildContext context, int page) =>
      context.getInheritedWidgetOfExactType<HomeNavigation>()?.goTo(page);

  @override
  bool updateShouldNotify(HomeNavigation oldWidget) => false;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;
  List<int> _navOrder = navOrderFrom(null);
  StreamSubscription? _intentDataStreamSubscription;
  StreamSubscription? _homeWidgetSubscription;

  bool get _isMobile => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  late final List<Widget> _pages = [
    DashboardTab(onSeeAllClicked: () => _onItemTapped(AppPage.schedule)),
    const ScheduleTab(),
    const AcademicTab(),
    const TodoBoardTab(),
    const ResourcesTab(),
    const NotesScreen(),
    const GroupsScreen(),
    const FocusScreen(),
    const SettingsTab(),
    const GradesScreen(),
  ];

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      final saved = prefs.getStringList(_navOrderKey) ?? migrateNavOrderV1(prefs.getStringList('nav_order'));
      if (mounted) setState(() => _navOrder = navOrderFrom(saved));
    });
    NotificationService().askPermissionIfNeeded();
    if (_isMobile) {
      _intentDataStreamSubscription = ReceiveSharingIntent.instance.getMediaStream().listen((value) {
        if (value.isNotEmpty) _handleSharedFiles(value);
      }, onError: (err) => debugPrint("getIntentDataStream error: $err"));

      ReceiveSharingIntent.instance.getInitialMedia().then((value) {
        if (value.isNotEmpty) {
          _handleSharedFiles(value);
          ReceiveSharingIntent.instance.reset();
        }
      });

      HomeWidget.initiallyLaunchedFromHomeWidget().then(_loadFromWidget);
      _homeWidgetSubscription = HomeWidget.widgetClicked.listen(_loadFromWidget);
    }
  }

  void _loadFromWidget(Uri? uri) {
    if (uri == null || uri.scheme != 'uomper' || !mounted) return;
    switch (uri.host) {
      case 'schedule':
        setState(() => _selectedIndex = AppPage.schedule);
      case 'tasks':
        setState(() => _selectedIndex = AppPage.board);
    }
  }

  @override
  void dispose() {
    _intentDataStreamSubscription?.cancel();
    _homeWidgetSubscription?.cancel();
    super.dispose();
  }

  void _handleSharedFiles(List<SharedMediaFile> files) {
    if (!mounted) return;
    // Text or a link can be shared too, but there is no file to keep then.
    final paths = [for (final f in files) if (File(f.path).existsSync()) f.path];
    if (paths.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Only files can be saved to UOMPer')));
      return;
    }
    setState(() => _selectedIndex = AppPage.files);
    _showSortDialog(paths);
  }

  String _fileName(String path) => path.split(RegExp(r'[\\/]')).last;

  /// Files shared into the app (e.g. from WhatsApp): pick folder + section.
  Future<void> _showSortDialog(List<String> paths) async {
    final resourceProv = context.read<ResourceProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final picked = await pickFolderAndSection(
      context,
      title: paths.length == 1 ? 'Save shared file' : 'Save ${paths.length} shared files',
      fileName: paths.map(_fileName).join(', '),
      allowUnsorted: true,
    );
    if (picked == null) return;
    final (folder, section) = picked;
    var failed = 0;
    for (final path in paths) {
      try {
        await resourceProv.addResource(
          sourceFilePath: path,
          fileName: _fileName(path),
          moduleName: folder,
          category: section,
          sourceApp: 'whatsapp',
        );
      } catch (e) {
        debugPrint('Could not save a shared file: $e');
        failed++;
      }
    }
    final where = folder == unsortedFolder ? 'Inbox' : '$folder / $section';
    messenger.showSnackBar(SnackBar(
        content: Text(failed == 0 ? 'Saved to $where' : '$failed of ${paths.length} files could not be saved. Is the storage full?')));
  }

  void _onItemTapped(int index) => setState(() => _selectedIndex = index);

  List<int> get _barPages => _navOrder.take(AppPage.barSlots).toList();

  void _showMoreSheet() {
    final p = Palette.of(context);
    showAppSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SheetScaffold(
        title: 'More',
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _editBar();
            },
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: const Text('Edit bar'),
          ),
        ],
        child: GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.9,
          children: [
            for (final i in _navOrder.skip(AppPage.barSlots))
              SoftCard(
                color: i == _selectedIndex ? p.ink : p.surfaceAlt,
                padding: const EdgeInsets.all(16),
                onTap: () {
                  Navigator.pop(ctx);
                  _onItemTapped(i);
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Icon(_destinations[i].icon, color: i == _selectedIndex ? p.onInk : p.textPrimary),
                    Text(_destinations[i].label,
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 16, color: i == _selectedIndex ? p.onInk : p.textPrimary)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Drag pages into the top five to put them in the bar; the rest live
  /// under More.
  void _editBar() {
    showAppSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final p = Palette.of(ctx);
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: SheetScaffold(
            title: 'Edit bar',
            actions: [
              TextButton(
                onPressed: () => setSheet(() => _setNavOrder(navOrderFrom(null))),
                child: const Text('Reset'),
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Drag ☰ to reorder. The top ${AppPage.barSlots} sit in the bar, the rest under More.',
                    style: TextStyle(color: p.textSecondary)),
                const SizedBox(height: 10),
                Flexible(
                  child: ReorderableListView(
                    shrinkWrap: true,
                    buildDefaultDragHandles: false,
                    onReorder: (from, to) => setSheet(() {
                      final list = [..._navOrder];
                      final item = list.removeAt(from);
                      list.insert(to > from ? to - 1 : to, item);
                      _setNavOrder(list);
                    }),
                    children: [
                      for (var i = 0; i < _navOrder.length; i++)
                        Padding(
                          key: ValueKey(_navOrder[i]),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Material(
                            color: i < AppPage.barSlots ? p.accentSoft : p.surfaceAlt,
                            borderRadius: BorderRadius.circular(22),
                            // Long-press anywhere, or drag the handle straight away.
                            child: ReorderableDelayedDragStartListener(
                              index: i,
                              child: Row(
                                children: [
                                  const SizedBox(width: 16),
                                  Icon(_destinations[_navOrder[i]].icon, color: p.textPrimary),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Text(_destinations[_navOrder[i]].label,
                                        style: TextStyle(fontWeight: FontWeight.w600, color: p.textPrimary)),
                                  ),
                                  Text(i < AppPage.barSlots ? 'Bar' : 'More',
                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.textSecondary)),
                                  ReorderableDragStartListener(
                                    index: i,
                                    child: Padding(
                                      padding: const EdgeInsets.all(14),
                                      child: Icon(Icons.drag_handle_rounded, color: p.textSecondary),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  void _setNavOrder(List<int> order) {
    setState(() => _navOrder = order);
    SharedPreferences.getInstance().then((prefs) => prefs.setStringList(_navOrderKey, [for (final i in order) '$i']));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final wide = MediaQuery.of(context).size.width > 800;
    final bar = _barPages;
    final slot = bar.indexOf(_selectedIndex);

    final body = IndexedStack(index: _selectedIndex, children: _pages);

    // PC (Windows/macOS/Linux) gets the sidebar layout. Android/iOS never
    // reach this branch, so the phone UI below is unchanged.
    if (isDesktopPlatform && MediaQuery.of(context).size.width >= 720) {
      return HomeNavigation(
        goTo: _onItemTapped,
        child: Scaffold(
          backgroundColor: p.canvas,
          resizeToAvoidBottomInset: false,
          body: DesktopShell(selected: _selectedIndex, onSelect: _onItemTapped, body: body),
        ),
      );
    }

    return HomeNavigation(
      goTo: _onItemTapped,
      child: Scaffold(
        backgroundColor: p.canvas,
        // Each tab has its own Scaffold that already makes room for the
        // keyboard; resizing here too made screens jump and left fields
        // hidden behind the keyboard.
        resizeToAvoidBottomInset: false,
        body: wide
            ? Row(
                children: [
                  // A rotated phone is "wide" but only ~360px tall: 10 rail
                  // items don't fit, so the rail scrolls instead of overflowing.
                  LayoutBuilder(
                    builder: (context, c) => SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: c.maxHeight),
                        child: IntrinsicHeight(
                          child: NavigationRail(
                            selectedIndex: _selectedIndex,
                            onDestinationSelected: _onItemTapped,
                            // Compact rail with labels under the icons: an
                            // extended 256px rail ate a quarter of a tablet.
                            labelType: NavigationRailLabelType.all,
                            minWidth: 84,
                            groupAlignment: -0.6,
                            backgroundColor: p.surface,
                            indicatorColor: p.ink,
                            selectedIconTheme: IconThemeData(color: p.onInk),
                            unselectedIconTheme: IconThemeData(color: p.textSecondary),
                            selectedLabelTextStyle: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w700),
                            unselectedLabelTextStyle: TextStyle(color: p.textSecondary),
                            leading: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: CircleAvatar(backgroundColor: p.ink, child: Icon(Icons.school_rounded, color: p.onInk)),
                            ),
                            destinations: [
                              for (final d in _destinations) NavigationRailDestination(icon: Icon(d.icon), label: Text(d.label)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Container(width: 1, color: p.border),
                  Expanded(child: body),
                ],
              )
            : body,
        // Hide the nav while typing so it doesn't sit on top of the keyboard.
        bottomNavigationBar: wide || MediaQuery.of(context).viewInsets.bottom > 0
            ? null
            : SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                  child: PillNavBar(
                    items: [
                      for (final i in bar) _destinations[i],
                      slot == -1 ? _destinations[_selectedIndex] : const NavDest(Icons.more_horiz_rounded, 'More'),
                    ],
                    selected: slot == -1 ? bar.length : slot,
                    onTap: (s) => s == bar.length ? _showMoreSheet() : _onItemTapped(bar[s]),
                  ),
                ),
              ),
      ),
    );
  }
}

/// The design's floating nav: a tray of round icon buttons where the active
/// one expands into a black pill with its label. Sizes adapt to the width so
/// it never overflows on narrow phones.
class PillNavBar extends StatelessWidget {
  final List<NavDest> items;
  final int selected;
  final ValueChanged<int> onTap;
  const PillNavBar({super.key, required this.items, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return LayoutBuilder(builder: (context, c) {
      const pad = 5.0, gap = 5.0;
      final n = items.length;
      final inner = c.maxWidth - pad * 2 - gap * (n - 1);
      final circle = ((inner - 104) / (n - 1)).clamp(34.0, 50.0);
      final active = (inner - circle * (n - 1)).clamp(circle, 132.0);
      final showLabel = active >= circle + 44;

      return Container(
        padding: const EdgeInsets.all(pad),
        decoration: BoxDecoration(
          color: p.isDark ? const Color(0xFF2A2A2A) : const Color(0xFFE7E8EC),
          borderRadius: BorderRadius.circular(60),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (var i = 0; i < n; i++)
              Semantics(
                button: true,
                selected: i == selected,
                label: items[i].label,
                child: GestureDetector(
                  onTap: () => onTap(i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    width: i == selected ? active : circle,
                    height: circle,
                    decoration: BoxDecoration(
                      color: i == selected ? p.ink : p.surface,
                      borderRadius: BorderRadius.circular(circle),
                    ),
                    child: ClipRect(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(items[i].icon, size: circle * 0.44, color: i == selected ? p.onInk : p.textPrimary),
                          if (i == selected && showLabel) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(items[i].label,
                                  maxLines: 1,
                                  overflow: TextOverflow.clip,
                                  softWrap: false,
                                  style: TextStyle(color: p.onInk, fontWeight: FontWeight.w700, fontSize: 13)),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    });
  }
}
