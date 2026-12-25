import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uom_per_app/models/note.dart';
import 'package:uom_per_app/providers/note_provider.dart';
import 'package:uom_per_app/screens/notes_tab.dart';
import 'package:uom_per_app/services/sync_service.dart';
import 'package:uom_per_app/theme/app_theme.dart';

import 'screens_overflow_test.dart' show FakeIsarService;

class _Notes extends NoteProvider {
  final saved = <String>[];
  _Notes(FakeIsarService isar) : super(isar, SyncService(isar));

  @override
  Future<void> updateNote(Note note) async => saved.add('${note.title}|${note.content}');
}

/// Closing the note sheet on a phone used to throw the text away.
void main() {
  Future<_Notes> open(WidgetTester t, {Note? note}) async {
    t.view.physicalSize = const Size(780, 1688);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final notes = _Notes(FakeIsarService());
    await t.pumpWidget(ChangeNotifierProvider<NoteProvider>.value(
      value: notes,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (c) => TextButton(onPressed: () => showNoteEditor(c, note: note), child: const Text('open')),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return notes;
  }

  testWidgets('back keeps what was typed', (t) async {
    final notes = await open(t);
    await t.enterText(find.byType(TextField).first, 'Exam tips');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(notes.saved, ['Exam tips|']);
  });

  testWidgets('Save stays below the status bar while typing', (t) async {
    t.view.padding = const FakeViewPadding(top: 96);
    t.view.viewPadding = const FakeViewPadding(top: 96);
    final notes = await open(t);
    await t.enterText(find.byType(TextField).first, 'Exam tips');
    t.view.viewInsets = const FakeViewPadding(bottom: 640);
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('Save')).dy, greaterThanOrEqualTo(48));
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(notes.saved.last, 'Exam tips|');
  });

  testWidgets('only looking at a note does not change it', (t) async {
    final notes = await open(t, note: Note(title: 'Old', content: 'text', timestamp: DateTime(2026)));
    await t.tap(find.byType(TextField).first);
    await t.pumpAndSettle(const Duration(seconds: 1));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(notes.saved, isEmpty);
  });
}
