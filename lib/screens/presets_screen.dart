import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../providers/timetable_provider.dart';
import '../services/auth_service.dart';
import '../services/preset_service.dart';
import '../theme/app_theme.dart';
import '../widgets/ui.dart';

String _periodOf(TimetablePreset p) =>
    [if (p.programme.isNotEmpty) p.programme, 'Y${p.year} S${p.semester}', '${p.sessions.length} classes'].join(' · ');

/// Lets the user choose a ready-made timetable. Null when cancelled, offline
/// or when none are published yet (a snackbar says which).
Future<TimetablePreset?> pickPreset(BuildContext context) async {
  List<TimetablePreset> presets;
  try {
    presets = await PresetService.watchAll().first.timeout(const Duration(seconds: 10));
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn\'t load ready-made timetables. Check your connection.')));
    }
    return null;
  }
  if (!context.mounted) return null;
  if (presets.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No ready-made timetables yet')));
    return null;
  }
  return showChoiceSheet<TimetablePreset>(
    context,
    title: 'Ready-made timetables',
    options: presets,
    selected: null,
    labelOf: (p) => p.name,
    subtitleOf: _periodOf,
    iconOf: (_) => Icons.event_note_rounded,
  );
}

/// Admin and course reps: publish your own timetable as a preset, update or
/// delete the presets you may edit. Everyone following a preset gets updates
/// automatically.
class PresetAdminScreen extends StatelessWidget {
  const PresetAdminScreen({super.key});

  Future<void> _publishNew(BuildContext context) async {
    final tp = context.read<TimetableProvider>();
    if (tp.userSessions.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Add classes to your own timetable first')));
      return;
    }
    final name = await showControllerDialog<String>(
      context,
      initial: '${tp.courseName} Y${tp.studyYear} S${tp.semester}'.trim(),
      builder: (ctx, c) => AlertDialog(
        title: const Text('Publish my timetable'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: 'Name students will see', helperText: '${tp.userSessions.length} classes'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Publish')),
        ],
      ),
    );
    if (name == null || name.isEmpty || !context.mounted) return;
    await _run(context, 'Published "$name"', () => PresetService.publish(
          name: name,
          programme: tp.courseName,
          year: tp.studyYear,
          semester: tp.semester,
          sessions: tp.userSessions,
        ));
  }

  Future<void> _update(BuildContext context, TimetablePreset p) async {
    final tp = context.read<TimetableProvider>();
    final ok = await confirmDestructive(context,
        title: 'Update "${p.name}"?',
        message: 'It becomes a copy of your timetable (${tp.userSessions.length} classes). '
            'Everyone who picked it gets the change automatically.',
        action: 'Update');
    if (!ok || !context.mounted) return;
    await _run(context, 'Updated "${p.name}"', () => PresetService.publish(
          id: p.id,
          ownerUid: p.ownerUid,
          name: p.name,
          programme: tp.courseName.isEmpty ? p.programme : tp.courseName,
          year: tp.studyYear,
          semester: tp.semester,
          sessions: tp.userSessions,
        ));
  }

  Future<void> _delete(BuildContext context, TimetablePreset p) async {
    final ok = await confirmDestructive(context,
        title: 'Delete "${p.name}"?',
        message: 'New students can no longer pick it. People who already use it keep their classes but stop getting updates.');
    if (!ok || !context.mounted) return;
    await _run(context, 'Deleted "${p.name}"', () => PresetService.delete(p.id));
  }

  Future<void> _run(BuildContext context, String done, Future<void> Function() work) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await work().timeout(const Duration(seconds: 15));
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(AuthService.friendlyError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: p.canvas,
      appBar: AppBar(title: const Text('Ready-made timetables')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _publishNew(context),
        icon: const Icon(Icons.publish_rounded),
        label: const Text('Publish my timetable'),
      ),
      body: StreamBuilder<List<TimetablePreset>>(
        stream: PresetService.watchAll(),
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('Couldn\'t load: ${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          // Course reps see only what they published; the admin sees all.
          final presets = snap.data!.where(PresetService.canEdit).toList();
          if (presets.isEmpty) {
            return const EmptyState(
              icon: Icons.event_note_rounded,
              title: 'No presets yet',
              subtitle: 'Build a timetable as your own, then publish it. Edit your timetable and press Update to push changes.',
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            children: [
              for (final preset in presets)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SoftCard(
                    radius: 22,
                    padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(preset.name, style: TextStyle(fontWeight: FontWeight.w700, color: p.textPrimary)),
                          const SizedBox(height: 2),
                          Text('${_periodOf(preset)} · updated ${DateFormat('d MMM HH:mm').format(preset.updatedAt)}',
                              style: TextStyle(fontSize: 12, color: p.textSecondary)),
                        ]),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Preset options',
                        onSelected: (v) => v == 'update' ? _update(context, preset) : _delete(context, preset),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'update', child: Text('Update with my timetable')),
                          PopupMenuItem(value: 'delete', child: Text('Delete')),
                        ],
                      ),
                    ]),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
