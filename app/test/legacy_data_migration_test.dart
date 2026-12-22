/// Unit tests for the one-time legacy `lanlink` → `Overhop` data directory and
/// database filename migration helper in `bootstrap/create_deps_native.dart`.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:overhop_app/bootstrap/create_deps_native.dart'
    show migrateLegacyDataDirectory;
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('overhop_migration_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  });

  test('migrates legacy lanlink directory and db/wal/shm files to Overhop',
      () async {
    final String legacyDir = p.join(sandbox.path, 'lanlink');
    final String overhopDir = p.join(sandbox.path, 'Overhop');
    await Directory(p.join(legacyDir, 'certs')).create(recursive: true);
    await File(p.join(legacyDir, 'lanlink.db')).writeAsString('db-bytes');
    await File(p.join(legacyDir, 'lanlink.db-wal')).writeAsString('wal-bytes');
    await File(p.join(legacyDir, 'lanlink.db-shm')).writeAsString('shm-bytes');
    await File(p.join(legacyDir, 'settings.json')).writeAsString('{}');

    migrateLegacyDataDirectory(overhopDir: overhopDir, legacyDir: legacyDir);

    expect(Directory(legacyDir).existsSync(), isFalse);
    expect(Directory(overhopDir).existsSync(), isTrue);
    expect(File(p.join(overhopDir, 'overhop.db')).readAsStringSync(),
        'db-bytes');
    expect(File(p.join(overhopDir, 'overhop.db-wal')).readAsStringSync(),
        'wal-bytes');
    expect(File(p.join(overhopDir, 'overhop.db-shm')).readAsStringSync(),
        'shm-bytes');
    expect(File(p.join(overhopDir, 'lanlink.db')).existsSync(), isFalse);
    expect(File(p.join(overhopDir, 'settings.json')).existsSync(), isTrue);
    expect(Directory(p.join(overhopDir, 'certs')).existsSync(), isTrue);
  });

  test('is idempotent and never overwrites existing Overhop directory or db',
      () async {
    final String legacyDir = p.join(sandbox.path, 'lanlink');
    final String overhopDir = p.join(sandbox.path, 'Overhop');
    await Directory(legacyDir).create(recursive: true);
    await Directory(overhopDir).create(recursive: true);
    await File(p.join(legacyDir, 'lanlink.db')).writeAsString('legacy-db');
    await File(p.join(overhopDir, 'overhop.db')).writeAsString('current-db');

    migrateLegacyDataDirectory(overhopDir: overhopDir, legacyDir: legacyDir);

    expect(Directory(legacyDir).existsSync(), isTrue);
    expect(File(p.join(overhopDir, 'overhop.db')).readAsStringSync(),
        'current-db');
  });

  test('renames lanlink.db inside existing Overhop dir when overhop.db missing',
      () async {
    final String legacyDir = p.join(sandbox.path, 'lanlink');
    final String overhopDir = p.join(sandbox.path, 'Overhop');
    await Directory(overhopDir).create(recursive: true);
    await File(p.join(overhopDir, 'lanlink.db')).writeAsString('moved-db');

    migrateLegacyDataDirectory(overhopDir: overhopDir, legacyDir: legacyDir);

    expect(File(p.join(overhopDir, 'overhop.db')).readAsStringSync(),
        'moved-db');
    expect(File(p.join(overhopDir, 'lanlink.db')).existsSync(), isFalse);
  });

  test('is a safe no-op when neither directory exists', () {
    final String legacyDir = p.join(sandbox.path, 'lanlink');
    final String overhopDir = p.join(sandbox.path, 'Overhop');

    migrateLegacyDataDirectory(overhopDir: overhopDir, legacyDir: legacyDir);

    expect(Directory(legacyDir).existsSync(), isFalse);
    expect(Directory(overhopDir).existsSync(), isFalse);
  });
}
