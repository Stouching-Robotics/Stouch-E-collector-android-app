import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/app_preferences.dart';

void main() {
  late Directory directory;
  final preferences = <AppPreferences>[];
  AppPreferences create({bool persist = true}) {
    final value = AppPreferences(
      directoryProvider: () async => directory,
      persist: persist,
    );
    preferences.add(value);
    return value;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('rv1126-preferences-');
  });
  tearDown(() async {
    for (final value in preferences) {
      value.dispose();
    }
    preferences.clear();
    await directory.delete(recursive: true);
  });

  test('compact display is default without touching BLE or logs', () async {
    final value = create();
    await value.load();
    expect(value.detailedInformation, false);
    expect(value.language, defaultAppLanguage);
    expect(await directory.list().toList(), isEmpty);
  });

  test(
    'language choice survives restart and preserves detailed information',
    () async {
      final first = create();
      await first.setDetailedInformation(true);
      await first.setLanguage(AppLanguage.chinese);
      final second = create();
      await second.load();
      expect(second.language, AppLanguage.chinese);
      expect(second.detailedInformation, true);
      await second.setLanguage(AppLanguage.english);
      final third = create();
      await third.load();
      expect(third.language, AppLanguage.english);
      expect(third.detailedInformation, true);
    },
  );

  test(
    'queued language and display changes preserve both final choices',
    () async {
      final first = create();
      await Future.wait([
        first.setLanguage(AppLanguage.chinese),
        first.setDetailedInformation(true),
        first.setLanguage(AppLanguage.english),
      ]);
      final second = create();
      await second.load();
      expect(second.language, AppLanguage.english);
      expect(second.detailedInformation, true);
    },
  );

  test('old or unsupported language settings use the APK default', () async {
    for (final fields in [
      '{"version":1,"detailedInformation":true}',
      '{"version":1,"language":"fr"}',
      '{"version":1,"language":true}',
    ]) {
      await File(
        '${directory.path}/display_preferences.json',
      ).writeAsString(fields);
      final value = create();
      await value.load();
      expect(value.language, defaultAppLanguage);
    }
  });

  test(
    'detailed information survives a new app session and can be disabled',
    () async {
      final first = create();
      await first.setDetailedInformation(true);
      final second = create();
      await second.load();
      expect(second.detailedInformation, true);
      await second.setDetailedInformation(false);
      final third = create();
      await third.load();
      expect(third.detailedInformation, false);
    },
  );

  test('queued rapid changes preserve the final choice', () async {
    final value = create();
    await Future.wait([
      value.setDetailedInformation(true),
      value.setDetailedInformation(false),
      value.setDetailedInformation(true),
    ]);
    expect(value.detailedInformation, true);
    final next = create();
    await next.load();
    expect(next.detailedInformation, true);
    expect(
      await File('${directory.path}/display_preferences.json.tmp').exists(),
      false,
    );
  });

  test('malformed JSON starts compact', () async {
    await File(
      '${directory.path}/display_preferences.json',
    ).writeAsString('{invalid');
    final value = create();
    await value.load();
    expect(value.detailedInformation, false);
    await value.setDetailedInformation(true);
    expect(value.detailedInformation, true);
  });

  test(
    'unsupported or nonboolean settings cannot enable detailed mode',
    () async {
      for (final text in [
        '[]',
        '{"version":2,"detailedInformation":true}',
        '{"version":1,"detailedInformation":"true"}',
      ]) {
        await File(
          '${directory.path}/display_preferences.json',
        ).writeAsString(text);
        final value = create();
        await value.load();
        expect(value.detailedInformation, false);
      }
    },
  );

  test('memory-only preferences never access a platform provider', () async {
    final value = AppPreferences(
      persist: false,
      directoryProvider: () async => throw StateError('must not be used'),
    );
    preferences.add(value);
    await value.setDetailedInformation(true);
    expect(value.detailedInformation, true);
  });

  test('failed persistence does not claim the choice was saved', () async {
    await File('${directory.path}/display_preferences.json').create();
    final value = create();
    await value.load();
    await directory.delete(recursive: true);
    await File(directory.path).create();
    await expectLater(
      value.setDetailedInformation(true),
      throwsA(isA<FileSystemException>()),
    );
    expect(value.detailedInformation, false);
    await File(directory.path).delete();
    await directory.create();
    await value.setDetailedInformation(true);
    expect(value.detailedInformation, true);
  });

  test(
    'disposed preferences do not notify late filesystem completions',
    () async {
      final value = create();
      await value.load();
      final save = value.setDetailedInformation(true);
      value.dispose();
      preferences.remove(value);
      await save;
      expect(value.detailedInformation, false);
    },
  );
}
