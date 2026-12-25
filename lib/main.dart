import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:provider/provider.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import 'firebase_options.dart';
import 'services/account_service.dart';
import 'services/activity_log.dart';
import 'services/isar_service.dart';
import 'services/sync_service.dart';
import 'services/notification_service.dart';
import 'services/group_service.dart';
import 'services/widget_service.dart';
import 'providers/timetable_provider.dart';
import 'providers/theme_provider.dart';
import 'providers/note_provider.dart';
import 'providers/resource_provider.dart';
import 'providers/focus_provider.dart';
import 'providers/record_provider.dart';
import 'screens/home_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/login_screen.dart';
import 'theme/app_theme.dart';
import 'widgets/ui.dart' show AppScrollBehavior;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  if (!await _useEmulators()) await _activateAppCheck();

  await NotificationService().init();

  final isarService = IsarService();
  final syncService = SyncService(isarService);

  runApp(
    MultiProvider(
      providers: [
        Provider<IsarService>.value(value: isarService),
        Provider<SyncService>.value(value: syncService),
        Provider<GroupService>(create: (_) => GroupService()),
        ChangeNotifierProvider(create: (_) => TimetableProvider(isarService, syncService)..loadSetupState()),
        ChangeNotifierProvider(create: (_) => NoteProvider(isarService, syncService)),
        ChangeNotifierProvider(create: (_) => ResourceProvider(isarService, syncService)),
        ChangeNotifierProvider(create: (_) => FocusProvider()..load()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider<ActivityLog>.value(value: ActivityLog.instance),
        // Not lazy: it tells the timetable which modules have ended.
        ChangeNotifierProvider(
          lazy: false,
          create: (ctx) => RecordProvider(syncService, ctx.read<TimetableProvider>().setEndedModules),
        ),
      ],
      child: const UOMPerApp(),
    ),
  );
}

/// Testing with throwaway accounts, never the live database:
///   firebase emulators:start --only auth,firestore
///   flutter run --dart-define=FIREBASE_EMULATOR=10.0.2.2
Future<bool> _useEmulators() async {
  const host = String.fromEnvironment('FIREBASE_EMULATOR');
  if (!kDebugMode || host.isEmpty) return false;
  FirebaseFirestore.instance.useFirestoreEmulator(host, 8080);
  await FirebaseAuth.instance.useAuthEmulator(host, 9099);
  return true;
}

/// App Check proves requests come from the genuine app. Phone builds only:
/// Windows has no real attestation provider. Debug (USB) builds use the
/// debug provider, which prints a token to register in Firebase → App Check
/// → Manage debug tokens. Nothing is blocked until "Enforce" is turned on.
Future<void> _activateAppCheck() async {
  if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
  try {
    await FirebaseAppCheck.instance.activate(
      providerAndroid: kDebugMode ? const AndroidDebugProvider() : const AndroidPlayIntegrityProvider(),
      providerApple: kDebugMode ? const AppleDebugProvider() : const AppleDeviceCheckProvider(),
    );
  } catch (e) {
    debugPrint('App Check activation failed: $e');
  }
}

class UOMPerApp extends StatelessWidget {
  const UOMPerApp({super.key});

  @override
  Widget build(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context);

    return MaterialApp(
      title: 'UOMPerApp',
      debugShowCheckedModeBanner: false,
      themeMode: themeProvider.themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      scrollBehavior: const AppScrollBehavior(),
      home: StreamBuilder<User?>(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (context, authSnapshot) {
          if (authSnapshot.connectionState == ConnectionState.waiting) return const _Splash();
          final user = authSnapshot.data;
          if (user == null) return const LoginScreen();
          // Keyed by uid so switching accounts re-runs the bootstrap.
          return SignedInGate(key: ValueKey(user.uid), user: user);
        },
      ),
    );
  }
}

/// Prepares local data for the signed-in user, then shows the app.
class SignedInGate extends StatefulWidget {
  final User user;
  const SignedInGate({super.key, required this.user});

  @override
  State<SignedInGate> createState() => _SignedInGateState();
}

class _SignedInGateState extends State<SignedInGate> with WidgetsBindingObserver {
  bool _ready = false;
  bool _failed = false;
  // Read up front: dispose() must not look up providers (the element is
  // already deactivated by then).
  late final SyncService _sync;
  late final GroupService _groups;
  late final TimetableProvider _timetable;
  late final FocusProvider _focus;
  StreamSubscription<Set<String>>? _settingsSub;

  @override
  void initState() {
    super.initState();
    _sync = context.read<SyncService>();
    _groups = context.read<GroupService>();
    _timetable = context.read<TimetableProvider>();
    _focus = context.read<FocusProvider>();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  /// Back in the foreground (phone unlocked, PC woke up): catch up on
  /// anything the live listeners missed. Settings arrive via [_settingsSub].
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _ready) unawaited(_sync.resync());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settingsSub?.cancel();
    _sync.stopRealtime();
    _groups.stopAnnouncementWatcher();
    _timetable.stopWatchingPreset();
    if (FirebaseAuth.instance.currentUser == null) unawaited(_signedOut());
    super.dispose();
  }

  /// Nothing of this account may keep showing or ringing on the device. Its
  /// data stays, and is all there again after signing back in.
  Future<void> _signedOut() async {
    if (_focus.phase != FocusPhase.idle) await _focus.stop();
    await NotificationService().cancelAll();
    await WidgetService.clear();
  }

  Future<void> _bootstrap() async {
    final timetable = context.read<TimetableProvider>();
    final notes = context.read<NoteProvider>();
    final resources = context.read<ResourceProvider>();
    final groups = context.read<GroupService>();
    final records = context.read<RecordProvider>();

    // Wait for SharedPreferences-backed setup state.
    while (!timetable.isSetupLoaded) {
      await Future.delayed(const Duration(milliseconds: 20));
    }

    Future<void> syncSettings() => _sync.syncSettings({
          SyncService.timetableSection: (apply: timetable.applyCloudSettings, snapshot: timetable.settingsSnapshot),
          SyncService.filesSection: (apply: resources.applyCloudSettings, snapshot: resources.settingsSnapshot),
          SyncService.gradesSection: (apply: records.applyCloudSettings, snapshot: records.settingsSnapshot),
        }, seed: timetable.hasCompletedSetup);

    // Settings edited on another device (course, semester dates, folder
    // sections) arrive through the realtime listener.
    _settingsSub = _sync.changes.listen((cols) {
      if (cols.contains('settings')) unawaited(syncSettings());
      if (cols.contains(SyncService.accountDeleted)) unawaited(_accountDeleted());
    });

    try {
      await _sync.prepareForUser(widget.user.uid, reload: () async {
        await timetable.loadSetupState();
        await records.load();
        // These providers loaded the previous account's files/history at startup.
        await resources.reload();
        await _focus.load();
      });
    } catch (e) {
      // E.g. the disk is full, so the previous account's data couldn't be set
      // aside. Nothing was wiped: say so instead of hanging on the splash.
      debugPrint('Could not switch accounts: $e');
      unawaited(_settingsSub?.cancel());
      if (mounted) setState(() => _failed = true);
      return;
    }

    Future<void> fullSync() async {
      await _sync.syncAll();
      await timetable.loadSessions();
      await notes.loadNotes();
      _sync.startRealtime();
      timetable.watchPreset();
      groups.ensureProfile();
      groups.startAnnouncementWatcher();
    }

    if (timetable.hasCompletedSetup) {
      // Known device: open instantly, sync in the background.
      await timetable.loadSessions();
      await notes.loadNotes();
      if (mounted) setState(() => _ready = true);
      unawaited(syncSettings().then((_) => fullSync()));
    } else {
      // Fresh device (e.g. first launch on Windows): wait briefly for the
      // cloud so we can skip onboarding if the account is already set up.
      try {
        await syncSettings().timeout(const Duration(seconds: 10));
        await fullSync().timeout(const Duration(seconds: 20));
        // The account already has classes in the cloud (e.g. a reinstall
        // where settings never synced): skip onboarding, because finishing
        // it again would replace that timetable.
        if (!timetable.hasCompletedSetup && timetable.userSessions.isNotEmpty) {
          await timetable.setSetupCompleted(true);
        }
      } catch (_) {
        // Offline — fall through to local state.
      }
      if (mounted) setState(() => _ready = true);
    }
  }

  /// The account was deleted on another device (or deleting it here was cut
  /// short): remove it from this one too.
  Future<void> _accountDeleted() async {
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    try {
      await finishDeletingAccount(_sync, widget.user);
    } catch (e) {
      debugPrint('Could not finish deleting the account: $e');
      await _sync.forgetUser(widget.user.uid);
      await FirebaseAuth.instance.signOut();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return _Splash(
        message: 'Could not switch accounts on this device.\nNothing was lost. Free up some storage and try again.',
        onRetry: () {
          setState(() => _failed = false);
          _bootstrap();
        },
      );
    }
    if (!_ready) return const _Splash(message: 'Syncing your timetable…');
    final setupDone = context.select<TimetableProvider, bool>((t) => t.hasCompletedSetup);
    return setupDone ? const HomeScreen() : const OnboardingScreen();
  }
}

class _Splash extends StatelessWidget {
  final String? message;
  final VoidCallback? onRetry;
  const _Splash({this.message, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: p.canvas,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(color: p.ink, shape: BoxShape.circle),
              child: Icon(Icons.school_rounded, color: p.onInk, size: 34),
            ),
            const SizedBox(height: 20),
            if (onRetry == null)
              SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: p.accent)),
            if (message != null) ...[
              const SizedBox(height: 14),
              Text(message!, textAlign: TextAlign.center, style: TextStyle(color: p.textSecondary)),
            ],
            if (onRetry != null) ...[
              const SizedBox(height: 20),
              FilledButton(onPressed: onRetry, child: const Text('Try again')),
              TextButton(onPressed: FirebaseAuth.instance.signOut, child: const Text('Sign out')),
            ],
          ],
        ),
      ),
    );
  }
}
