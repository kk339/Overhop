import 'dart:io';

import 'package:overhop_core/overhop_core.dart';
import 'package:test/test.dart';

/// Unit tests for untrusted file-name sanitisation and collision-free resolution
/// — the security-critical part of the M2 receive path.
void main() {
  group('sanitizeFileName', () {
    test('keeps a plain name untouched', () {
      expect(sanitizeFileName('holiday.png'), 'holiday.png');
      expect(sanitizeFileName('my report 2026.pdf'), 'my report 2026.pdf');
    });

    test('keeps only the last path component', () {
      expect(sanitizeFileName('a/b/c.txt'), 'c.txt');
      expect(sanitizeFileName(r'C:\Users\me\Desktop\notes.md'), 'notes.md');
    });

    test('defuses path traversal', () {
      expect(sanitizeFileName(r'..\..\etc\passwd'), 'passwd');
      expect(sanitizeFileName('../../secret.txt'), 'secret.txt');
      expect(sanitizeFileName('..'), 'unnamed');
    });

    test('replaces characters that are illegal on Windows', () {
      expect(sanitizeFileName('a<b>c:d"e|f?g*h.txt'), 'a_b_c_d_e_f_g_h.txt');
    });

    test('strips control characters', () {
      expect(sanitizeFileName('a\u0000b\u001F c'), 'ab c');
    });

    test('strips trailing dots and spaces (Windows drops them silently)', () {
      expect(sanitizeFileName('report.txt...'), 'report.txt');
      expect(sanitizeFileName('report.   '), 'report');
    });

    test('de-fangs reserved device names', () {
      expect(sanitizeFileName('CON'), '_CON');
      expect(sanitizeFileName('nul.txt'), '_nul.txt');
      expect(sanitizeFileName('LPT1'), '_LPT1');
      expect(sanitizeFileName('com9.log'), '_com9.log');
    });

    test('never returns an empty name', () {
      expect(sanitizeFileName(''), 'unnamed');
      expect(sanitizeFileName('   '), 'unnamed');
      expect(sanitizeFileName('...'), 'unnamed');
      expect(sanitizeFileName('.'), 'unnamed');
    });

    test('caps the total length while keeping a short extension', () {
      final long = '${'a' * 300}.txt';
      final sanitized = sanitizeFileName(long);
      expect(sanitized.length, lessThanOrEqualTo(200));
      expect(sanitized.endsWith('.txt'), isTrue);
    });

    test('strips trailing spaces and dots exposed by 200-char truncation', () {
      final trailingSpacesAfterCut = '${'a' * 195}     ${'b' * 50}';
      expect(sanitizeFileName(trailingSpacesAfterCut), 'a' * 195);

      final trailingDotsAfterCut = '${'a' * 195}.....${'b' * 50}';
      expect(sanitizeFileName(trailingDotsAfterCut), 'a' * 195);

      final allSpacesBeforeCut = '${' ' * 200}${'b' * 50}';
      expect(sanitizeFileName(allSpacesBeforeCut), 'unnamed');

      final allSpacesBeforeCutWithExt = '${' ' * 200}${'b' * 50}.txt';
      expect(sanitizeFileName(allSpacesBeforeCutWithExt), 'unnamed.txt');

      final stemTrailingSpacesWithExt = '${'a' * 190}      ${'b' * 50}.txt';
      expect(sanitizeFileName(stemTrailingSpacesWithExt), '${'a' * 190}.txt');
    });

    test('de-fangs Windows reserved names exposed after truncation', () {
      expect(sanitizeFileName('CON${' ' * 200}x'), '_CON');
      expect(sanitizeFileName('CON${' ' * 200}x.txt'), '_CON.txt');
      expect(sanitizeFileName('nul${'.' * 200}x'), '_nul.x');
      expect(sanitizeFileName('nul${'.' * 200}1234567890123'), '_nul');
      expect(sanitizeFileName('CON   .txt'), '_CON   .txt');

      final reservedAt200 = 'CON.${'a' * 196}';
      final sanitized = sanitizeFileName(reservedAt200);
      expect(sanitized.startsWith('_CON.'), isTrue);
      expect(sanitized.length, lessThanOrEqualTo(200));
    });
  });

  group('formatIndexedFileName', () {
    test('keeps 200-char duplicate names bounded without trailing spaces/dots',
        () {
      final maxLenWithExt = '${'a' * 196}.txt';
      final indexed = formatIndexedFileName(maxLenWithExt, 1);
      expect(indexed.length, lessThanOrEqualTo(200));
      expect(indexed.endsWith(' (1).txt'), isTrue);

      final spacesBeforeCut = '${'a' * 190}    b.txt';
      final indexedSpaces = formatIndexedFileName(spacesBeforeCut, 1);
      expect(indexedSpaces.length, lessThanOrEqualTo(200));
      expect(indexedSpaces, '${'a' * 190} (1).txt');

      final noExt = 'a' * 200;
      final indexedNoExt = formatIndexedFileName(noExt, 42);
      expect(indexedNoExt.length, lessThanOrEqualTo(200));
      expect(indexedNoExt.endsWith(' (42)'), isTrue);
    });
  });

  group('resolveUniqueFile', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('overhop_names_');
    });

    tearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    test('returns the sanitised name when the file does not exist', () async {
      final file = await resolveUniqueFile(dir, 'note.txt');
      expect(file.path, endsWith('note.txt'));
    });

    test('never overwrites an existing file', () async {
      final first = await resolveUniqueFile(dir, 'dup.txt');
      await first.writeAsString('one');

      final second = await resolveUniqueFile(dir, 'dup.txt');

      expect(second.path, isNot(first.path));
      expect(second.path, endsWith('dup (1).txt'));
      expect(await first.readAsString(), 'one');
    });

    test('inserts the suffix before the extension', () async {
      await File(
        '${dir.path}${Platform.pathSeparator}archive.tar.gz',
      ).writeAsString('x');

      final next = await resolveUniqueFile(dir, 'archive.tar.gz');

      expect(next.path, endsWith('archive.tar (1).gz'));
    });

    test('sanitises the name before resolving', () async {
      final file = await resolveUniqueFile(dir, r'..\..\etc\passwd');
      expect(file.path, endsWith('passwd'));
    });

    test('creates the target directory when it is missing', () async {
      final nested = Directory(
        '${dir.path}${Platform.pathSeparator}inbox',
      );
      expect(await nested.exists(), isFalse);

      final file = await resolveUniqueFile(nested, 'a.bin');

      expect(await nested.exists(), isTrue);
      expect(file.path, endsWith('a.bin'));
    });
  });
}
