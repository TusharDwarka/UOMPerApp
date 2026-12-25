import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/theme_provider.dart';
import '../providers/record_provider.dart';
import '../providers/timetable_provider.dart';
import '../services/account_service.dart';
import '../services/auth_service.dart';
import '../services/group_service.dart';
import '../services/notification_service.dart';
import '../services/sync_service.dart';
import '../theme/app_theme.dart';
import '../utils/app_info.dart';
import '../utils/meeting_links.dart';
import '../widgets/end_semester_dialog.dart';
import '../widgets/ui.dart';
import 'end_semester_celebration_screen.dart';
import 'onboarding_screen.dart';
import 'presets_screen.dart';
import '../services/preset_service.dart';
import 'home_screen.dart';
import 'login_screen.dart';

class SettingsTab extends StatefulWidget {
  const SettingsTab({super.key});

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  bool _remindersEnabled = true;
  bool _weeklySummary = true;
  String? _portalUrl;

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _remindersEnabled = prefs.getBool('class_reminders_enabled') ?? true;
      _portalUrl = prefs.getString('student_portal_url');
      _weeklySummary = prefs.getBool('weekly_summary_enabled') ?? true;
    });
  }

  Future<void> _toggleReminders(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value && NotificationService().isSupported) {
      final granted = await NotificationService().requestPermissions();
      if (!granted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Notification permission denied')));
        }
        return;
      }
    }
    await prefs.setBool('class_reminders_enabled', value);
    if (!mounted) return;
    setState(() => _remindersEnabled = value);
    await context.read<TimetableProvider>().rescheduleReminders();
  }

  Future<void> _editName() async {
    final user = FirebaseAuth.instance.currentUser;
    final name = await showControllerDialog<String>(
      context,
      initial: user?.displayName ?? '', builder: (ctx, controller) => AlertDialog(
        title: const Text('Your name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(helperText: 'Shown to people in your groups'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    await AuthService().updateDisplayName(name);
    if (mounted) await context.read<GroupService>().ensureProfile();
    if (mounted) setState(() {});
  }

  Future<void> _editCourse(TimetableProvider tp) async {
    final name = await showControllerDialog<String>(
      context,
      initial: tp.courseName, builder: (ctx, controller) => AlertDialog(
        title: const Text('Programme / course'),
        content: TextField(controller: controller, autofocus: true, textCapitalization: TextCapitalization.words),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) await tp.setCourseName(name);
  }

  Future<void> _editSemester(TimetableProvider tp, {required bool start}) async {
    final initial = start ? tp.semesterStart : (tp.semesterEnd ?? tp.semesterStart.add(const Duration(days: 105)));
    final picked = await showDatePicker(context: context, initialDate: initial, firstDate: DateTime(2020), lastDate: DateTime(2035));
    if (picked == null) return;
    if (start) {
      await tp.setSemesterDates(picked, tp.semesterEnd);
    } else {
      await tp.setSemesterDates(tp.semesterStart, picked);
    }
    await tp.loadSessions();
  }

  Future<void> _editPortal() async {
    final url = await showControllerDialog<String>(
      context,
      initial: _portalUrl ?? '', builder: (ctx, controller) => AlertDialog(
        title: const Text('Student portal link'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: 'Paste your portal / e-learning URL'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (url == null) return;
    if (url.isNotEmpty && !MeetingLinks.isValid(url)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("That doesn't look like a web address")));
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final normalized = MeetingLinks.normalize(url);
    if (normalized == null) {
      await prefs.remove('student_portal_url');
    } else {
      await prefs.setString('student_portal_url', normalized);
    }
    if (mounted) setState(() => _portalUrl = normalized);
  }

  Future<void> _signOut() async {
    final user = FirebaseAuth.instance.currentUser;
    final guest = user?.isAnonymous ?? false;
    final ok = await confirmDestructive(
      context,
      title: 'Sign out?',
      message: guest
          ? 'You are using a guest account. If you sign out, this guest account and its cloud copy can\'t be recovered. Create an account first to keep your data.'
          : 'Your data stays safe in the cloud. Sign back in on any device to get it.',
      action: 'Sign out',
    );
    if (!ok || !mounted) return;
    context.read<SyncService>().stopRealtime();
    await AuthService().signOut();
  }

  Future<void> _deleteAccount() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final guest = user.isAnonymous;
    final sync = context.read<SyncService>();
    final groups = context.read<GroupService>();
    // Kept: this screen is gone by the time the account is.
    final navigator = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.of(context);

    final List<String> owned;
    try {
      owned = await groups.ownedGroups();
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('Connect to the internet to delete your account')));
      return;
    }
    if (!mounted) return;
    final password = await showControllerDialog<String>(
      context,
      builder: (ctx, controller) => AlertDialog(
        title: const Text('Delete your account?', style: TextStyle(fontWeight: FontWeight.w700)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Your timetable, tasks, notes, grades, files saved in the app and group messages are deleted '
                  'from this device, your other devices and the cloud. This cannot be undone.'),
              if (owned.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('${owned.length == 1 ? 'Your group' : 'Your groups'} ${owned.map((n) => '"$n"').join(', ')} '
                    'will be deleted for everyone.', style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
              if (!guest) ...[
                const SizedBox(height: 16),
                TextField(
                  controller: controller,
                  obscureText: true,
                  autofillHints: const [AutofillHints.password],
                  decoration: const InputDecoration(labelText: 'Your password'),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
    if (password == null || !mounted) return;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [
            SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.6)),
            SizedBox(width: 18),
            Expanded(child: Text('Deleting your account…')),
          ]),
        ),
      ),
    );
    String message;
    try {
      await deleteAccount(sync, groups, password: password);
      message = 'Your account was deleted';
    } on FirebaseAuthException catch (e) {
      message = AuthService.friendlyError(e);
    } catch (e) {
      debugPrint('Deleting the account failed: $e');
      message = "Couldn't finish deleting. Check your internet and try again.";
    }
    navigator.popUntil((r) => r.isFirst);
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _group(Palette p, String title, List<Widget> children, {Color? titleColor}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 22, 6, 10),
          child: Text(title.toUpperCase(),
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11, letterSpacing: 1.3, color: titleColor ?? p.textMuted)),
        ),
        SoftCard(
          radius: 26,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(children: children),
        ),
      ],
    );
  }

  Widget _icon(IconData icon, Color color) => Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle),
        child: Icon(icon, color: color, size: 20),
      );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sync = context.read<SyncService>();

    return Scaffold(
      backgroundColor: p.canvas,
      body: SafeArea(
        child: StreamBuilder<User?>(
          stream: FirebaseAuth.instance.userChanges(),
          builder: (context, snap) {
            final user = snap.data ?? FirebaseAuth.instance.currentUser;
            final guest = user?.isAnonymous ?? true;
            final name = (user?.displayName?.isNotEmpty ?? false) ? user!.displayName! : (guest ? 'Guest' : (user?.email ?? 'Student'));

            final left = <Widget>[
                // ── Profile ──
                SoftCard(
                  radius: 32,
                  color: p.ink,
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 26,
                            backgroundColor: p.accent,
                            child: Text(name.isEmpty ? '?' : name[0].toUpperCase(),
                                style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700)),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: p.onInk, fontSize: 20, fontWeight: FontWeight.w600)),
                                Text(guest ? 'Guest · this device only' : (user?.email ?? ''),
                                    maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: p.onInk.withValues(alpha: 0.7), fontSize: 13)),
                              ],
                            ),
                          ),
                          if (!guest)
                            IconButton(
                              tooltip: 'Edit name',
                              icon: Icon(Icons.edit_rounded, color: p.onInk),
                              onPressed: _editName,
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (guest)
                        InkPillButton(
                          label: 'Create account to sync phone & PC',
                          icon: Icons.cloud_upload_rounded,
                          accent: true,
                          expand: true,
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const LoginScreen(upgradeGuest: true))),
                        )
                      else
                        ValueListenableBuilder<DateTime?>(
                          valueListenable: sync.lastSynced,
                          builder: (context, last, _) => ValueListenableBuilder<bool>(
                            valueListenable: sync.isSyncing,
                            builder: (context, syncing, _) => Row(
                              children: [
                                Icon(syncing ? Icons.sync_rounded : Icons.cloud_done_rounded, color: p.onInk.withValues(alpha: 0.8), size: 18),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    syncing
                                        ? 'Syncing…'
                                        : last == null
                                            ? 'Live sync on'
                                            : 'Synced ${DateFormat('HH:mm').format(last)} · live',
                                    style: TextStyle(color: p.onInk.withValues(alpha: 0.8)),
                                  ),
                                ),
                                TextButton(
                                  onPressed: syncing
                                      ? null
                                      : () async {
                                          await sync.syncAll();
                                          if (context.mounted) await context.read<TimetableProvider>().loadSessions();
                                        },
                                  child: Text('Sync now', style: TextStyle(color: p.isDark ? AppColors.accent : const Color(0xFF8FB0FF))),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),

                _group(p, 'Appearance', [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    child: Consumer<ThemeProvider>(
                      builder: (context, provider, _) => PillSegmented<ThemeMode>(
                        values: const [ThemeMode.light, ThemeMode.system, ThemeMode.dark],
                        selected: provider.themeMode,
                        labelOf: (m) => const {ThemeMode.light: 'Light', ThemeMode.system: 'System', ThemeMode.dark: 'Dark'}[m]!,
                        onChanged: provider.setTheme,
                      ),
                    ),
                  ),
                ]),

                Consumer<TimetableProvider>(
                  builder: (context, tp, _) => _group(p, 'Class reminders', [
                    SwitchListTile(
                      secondary: _icon(Icons.notifications_active_rounded, Colors.orange),
                      title: const Text('Remind me before class', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(NotificationService().isSupported ? 'On this device' : 'Available on the phone app',
                          style: const TextStyle(fontSize: 12)),
                      value: _remindersEnabled,
                      onChanged: NotificationService().isSupported ? _toggleReminders : null,
                    ),
                    SwitchListTile(
                      secondary: _icon(Icons.calendar_view_week_rounded, Colors.orange),
                      title: const Text('Sunday summary', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text("Sunday 6pm: next week's deadlines & exams", style: TextStyle(fontSize: 12)),
                      value: _weeklySummary,
                      onChanged: NotificationService().isSupported
                          ? (v) async {
                              await NotificationService().setWeeklySummaryEnabled(v);
                              if (!context.mounted) return;
                              setState(() => _weeklySummary = v);
                              if (v) await context.read<TimetableProvider>().loadSessions();
                            }
                          : null,
                    ),
                    ListTile(
                      leading: _icon(Icons.timer_outlined, Colors.orange),
                      title: const Text('How early', style: TextStyle(fontWeight: FontWeight.w600)),
                      trailing: ChoicePill<int>(
                        title: 'Remind me before class',
                        value: const [5, 10, 15, 20, 30, 45, 60].contains(tp.reminderMinutes) ? tp.reminderMinutes : 15,
                        options: const [5, 10, 15, 20, 30, 45, 60],
                        labelOf: (m) => '$m min',
                        onChanged: tp.setReminderMinutes,
                      ),
                    ),
                  ]),
                ),
            ];
            final right = <Widget>[
                Consumer<TimetableProvider>(
                  builder: (context, tp, _) => _group(p, 'Academic', [
                    ListTile(
                      leading: _icon(Icons.stairs_rounded, AppColors.accent),
                      title: const Text('Year & semester', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Used to suggest your cohort groups'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ChoicePill<int>(
                            title: 'Year of study',
                            value: tp.studyYear,
                            options: const [1, 2, 3, 4, 5],
                            labelOf: (y) => 'Y$y',
                            onChanged: (y) => tp.setStudyPeriod(year: y),
                          ),
                          const SizedBox(width: 6),
                          ChoicePill<int>(
                            title: 'Semester',
                            value: tp.semester,
                            options: const [1, 2],
                            labelOf: (s) => 'S$s',
                            onChanged: (s) => tp.setStudyPeriod(semester: s),
                          ),
                        ],
                      ),
                    ),
                    ListTile(
                      leading: _icon(Icons.workspace_premium_rounded, AppColors.accent),
                      title: const Text('Grades & modules', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Marks, CPA calculator, end a module, resits'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => HomeNavigation.of(context, AppPage.grades),
                    ),
                    ListTile(
                      leading: _icon(Icons.auto_delete_outlined, AppColors.accent),
                      title: const Text('Clear finished tasks', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Removes items from Done automatically'),
                      trailing: ChoicePill<int>(
                        title: 'Clear finished tasks after',
                        value: const [0, 7, 14, 30].contains(tp.clearDoneAfterDays) ? tp.clearDoneAfterDays : 14,
                        options: const [7, 14, 30, 0],
                        labelOf: (d) => d == 0 ? 'Never' : '$d days',
                        onChanged: tp.setClearDoneAfterDays,
                      ),
                    ),
                    ListTile(
                      leading: _icon(Icons.school_rounded, AppColors.accent),
                      title: const Text('Programme', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(tp.courseName.isNotEmpty ? tp.courseName : 'Not set'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _editCourse(tp),
                    ),
                    ListTile(
                      leading: _icon(Icons.first_page_rounded, AppColors.accent),
                      title: const Text('Semester starts', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(DateFormat('EEE d MMM yyyy').format(tp.semesterStart)),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _editSemester(tp, start: true),
                    ),
                    ListTile(
                      leading: _icon(Icons.last_page_rounded, AppColors.accent),
                      title: const Text('Semester ends', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(tp.semesterEnd == null ? 'Not set (15 weeks assumed)' : DateFormat('EEE d MMM yyyy').format(tp.semesterEnd!)),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _editSemester(tp, start: false),
                    ),
                    ListTile(
                      leading: _icon(Icons.upload_file_rounded, Colors.teal),
                      title: Text(tp.userSessions.isEmpty ? 'Add timetable' : 'Replace timetable',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Scan, build or pick a ready-made one'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () async {
                        if (tp.userSessions.isNotEmpty) {
                          final ok = await confirmDestructive(context,
                              title: 'Replace timetable?',
                              message: 'Your current classes will be replaced. Tasks, notes and grades stay as they are.',
                              action: 'Continue');
                          if (!ok || !context.mounted) return;
                        }
                        await OnboardingScreen.addTimetable(context);
                      },
                    ),
                    if (tp.presetId != null)
                      ListTile(
                        leading: _icon(Icons.event_note_rounded, Colors.indigo),
                        title: Text('Ready-made: ${tp.presetName}', style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Changes to it reach you automatically'),
                        trailing: TextButton(
                          onPressed: () async {
                            final ok = await confirmDestructive(context,
                                title: 'Stop following it?',
                                message: "Your classes stay as they are, but future changes to '${tp.presetName}' won't reach you.",
                                action: 'Unlink');
                            if (ok) await tp.unlinkPreset();
                          },
                          child: const Text('Unlink'),
                        ),
                      ),
                    // Admin, or a course rep listed in presetEditors (cached check).
                    FutureBuilder<bool>(
                      future: PresetService.canPublish(),
                      builder: (context, snap) => snap.data != true
                          ? const SizedBox.shrink()
                          : ListTile(
                              leading: _icon(Icons.admin_panel_settings_rounded, Colors.deepPurple),
                              title: const Text('Manage ready-made timetables', style: TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text(PresetService.isAdmin
                                  ? 'Admin: publish or update presets'
                                  : "Course rep: publish your course's timetable"),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PresetAdminScreen())),
                            ),
                    ),
                  ]),
                ),

                _group(p, 'University', [
                  ListTile(
                    leading: _icon(Icons.language_rounded, Colors.blue),
                    title: const Text('University website', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text('uom.ac.mu'),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                    onTap: () => MeetingLinks.open(context, 'https://www.uom.ac.mu'),
                  ),
                  ListTile(
                    leading: _icon(Icons.badge_rounded, Colors.teal),
                    title: const Text('Student portal', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(_portalUrl ?? 'Tap to add your portal link'),
                    trailing: _portalUrl == null
                        ? const Icon(Icons.add_link_rounded)
                        : IconButton(tooltip: 'Edit link', icon: const Icon(Icons.edit_outlined, size: 18), onPressed: _editPortal),
                    onTap: _portalUrl == null
                        ? _editPortal
                        : () => MeetingLinks.open(context, _portalUrl!),
                  ),
                ]),

                _group(p, 'Account', [
                  ListTile(
                    leading: _icon(Icons.shield_outlined, Colors.green),
                    title: const Text('Privacy', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text('Your timetable, tasks and notes are private to your account. Only what you post in a group is shared with that group.',
                        style: TextStyle(fontSize: 12)),
                  ),
                  ListTile(
                    leading: _icon(Icons.policy_outlined, Colors.green),
                    title: const Text('Privacy policy', style: TextStyle(fontWeight: FontWeight.w600)),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                    onTap: () => MeetingLinks.open(context, privacyUrl),
                  ),
                  ListTile(
                    leading: _icon(Icons.description_outlined, Colors.green),
                    title: const Text('Terms of use', style: TextStyle(fontWeight: FontWeight.w600)),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                    onTap: () => MeetingLinks.open(context, termsUrl),
                  ),
                  if (user != null)
                    ListTile(
                      leading: _icon(Icons.fingerprint_rounded, Colors.blueGrey),
                      title: const Text('Your user ID', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Send it to the admin to become a course rep', style: TextStyle(fontSize: 12)),
                      trailing: const Icon(Icons.copy_rounded, size: 18),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: user.uid));
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('User ID copied')));
                      },
                    ),
                  ListTile(
                    leading: _icon(Icons.logout_rounded, Colors.red),
                    title: const Text('Sign out', style: TextStyle(fontWeight: FontWeight.w600)),
                    onTap: _signOut,
                  ),
                  ListTile(
                    leading: _icon(Icons.person_remove_rounded, Colors.red),
                    title: const Text('Delete account', style: TextStyle(fontWeight: FontWeight.w600, color: Colors.redAccent)),
                    subtitle: const Text('Removes your data everywhere, for good', style: TextStyle(fontSize: 12)),
                    onTap: _deleteAccount,
                  ),
                ]),

                if (context.watch<RecordProvider>().holidayMode)
                  _group(p, 'Semester', [
                    ListTile(
                      leading: _icon(Icons.beach_access_rounded, Colors.teal),
                      title: const Text('Holiday mode is on', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Classes are paused; everything else works as usual'),
                    ),
                    ListTile(
                      leading: _icon(Icons.school_rounded, AppColors.accent),
                      title: const Text('Start next semester', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Set up your new timetable'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => startNextSemester(context),
                    ),
                  ])
                else
                  _group(p, 'Danger zone', titleColor: Colors.redAccent, [
                    ListTile(
                      leading: _icon(Icons.warning_rounded, Colors.red),
                      title: const Text('End semester', style: TextStyle(fontWeight: FontWeight.w600, color: Colors.redAccent)),
                      subtitle: const Text('Save modules to Grades and switch to holiday mode'),
                      onTap: () => showDialog(context: context, builder: (_) => const EndSemesterDialog()),
                    ),
                  ]),
            ];
            const header = ScreenHeader(title: 'Settings', eyebrow: 'UOMPer v$appVersion', padding: EdgeInsets.fromLTRB(0, 12, 0, 8));
            return LayoutBuilder(builder: (context, c) {
              // PC: two columns of settings instead of one long scroll.
              if (wideDesktop(c)) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(children: [
                    header,
                    Expanded(
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(child: ListView(padding: const EdgeInsets.only(bottom: 24), children: left)),
                        const SizedBox(width: 20),
                        Expanded(child: ListView(padding: const EdgeInsets.only(bottom: 24), children: right)),
                      ]),
                    ),
                  ]),
                );
              }
              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
                children: [header, ...left, ...right],
              );
            });
          },
        ),
      ),
    );
  }
}
