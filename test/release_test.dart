import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:uom_per_app/services/ai_service.dart';
import 'package:uom_per_app/services/preset_service.dart';
import 'package:uom_per_app/utils/app_info.dart';
import 'package:uom_per_app/utils/meeting_links.dart';

void main() {
  test('Settings shows the version that is being released', () {
    final version = RegExp(r'^version: ([\d.]+)\+\d+', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1);
    expect(appVersion, version);
  });

  test('the preset admin is the same account in the app and in the rules', () {
    expect(File('firestore.rules').readAsStringSync(), contains("'${PresetService.adminUid}'"));
  });

  test('scanned timetables: odd answers are cleaned up, not crashed on', () {
    final r = AiService.parseResponse('```json\n[{"moduleName":"Maths","day":"TUE","startTime":900,"weeks":"all"}, 5, {"day":"Monday"}]\n```');
    expect(r.single['moduleName'], 'Maths');
    expect(r.single['day'], 'Tuesday');
    expect(r.single['startTime'], '900');
    expect(r.single['weeks'], isEmpty);
    expect(() => AiService.parseResponse('sorry, no'), throwsFormatException);
  });

  test('links from other people only ever open as web pages', () {
    for (final bad in ['javascript:alert(1)', 'file:///etc/passwd', 'intent://x#Intent;end', 'tel:123']) {
      final uri = Uri.tryParse(MeetingLinks.normalize(bad)!);
      expect(uri == null || uri.scheme == 'https', isTrue, reason: bad);
    }
  });

  test('Android: no access to the whole photo, video and music library', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    for (final kind in ['IMAGES', 'VIDEO', 'AUDIO']) {
      expect(manifest, contains('READ_MEDIA_$kind" tools:node="remove"'));
    }
  });
}
