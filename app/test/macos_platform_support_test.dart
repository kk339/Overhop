/// Unit tests for macOS desktop shell commands and default save directory
/// resolution (`system_platform_ports.dart` & `create_deps_native.dart`).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:overhop_app/bootstrap/create_deps_native.dart'
    show resolveDefaultSaveDirectory;
import 'package:overhop_app/data/real/system_platform_ports.dart'
    show resolveDesktopOpenCommand, resolveDesktopRevealCommand;
import 'package:path/path.dart' as p;

void main() {
  group('Desktop shell command resolution', () {
    test('Windows uses explorer for open and /select, for reveal', () {
      final openCmd = resolveDesktopOpenCommand(
        operatingSystem: 'windows',
        path: r'C:\Users\demo\report.pdf',
      );
      expect(openCmd, isNotNull);
      expect(openCmd!.executable, 'explorer');
      expect(openCmd.arguments, <String>[r'C:\Users\demo\report.pdf']);

      final revealCmd = resolveDesktopRevealCommand(
        operatingSystem: 'windows',
        path: r'C:\Users\demo\report.pdf',
      );
      expect(revealCmd, isNotNull);
      expect(revealCmd!.executable, 'explorer');
      expect(
        revealCmd.arguments,
        <String>['/select,', r'C:\Users\demo\report.pdf'],
      );
    });

    test('macOS uses open for open and open -R for reveal in Finder', () {
      final openCmd = resolveDesktopOpenCommand(
        operatingSystem: 'macos',
        path: '/Users/demo/Downloads/Overhop/report.pdf',
      );
      expect(openCmd, isNotNull);
      expect(openCmd!.executable, 'open');
      expect(
        openCmd.arguments,
        <String>['/Users/demo/Downloads/Overhop/report.pdf'],
      );

      final revealCmd = resolveDesktopRevealCommand(
        operatingSystem: 'macos',
        path: '/Users/demo/Downloads/Overhop/report.pdf',
      );
      expect(revealCmd, isNotNull);
      expect(revealCmd!.executable, 'open');
      expect(
        revealCmd.arguments,
        <String>['-R', '/Users/demo/Downloads/Overhop/report.pdf'],
      );
    });

    test('non-Windows/non-macOS platforms return null', () {
      for (final String os in const <String>['linux', 'android', 'ios']) {
        expect(
          resolveDesktopOpenCommand(operatingSystem: os, path: '/tmp/a.txt'),
          isNull,
        );
        expect(
          resolveDesktopRevealCommand(operatingSystem: os, path: '/tmp/a.txt'),
          isNull,
        );
      }
    });
  });

  group('Default save directory resolution', () {
    test('macOS uses <Downloads>/Overhop when Downloads is available', () {
      final String dir = resolveDefaultSaveDirectory(
        operatingSystem: 'macos',
        overhopDirectory: '/Users/demo/Library/Application Support/overhop',
        macosDownloadsPath: '/Users/demo/Downloads',
      );
      expect(dir, p.join('/Users/demo/Downloads', 'Overhop'));
    });

    test('macOS falls back to <overhopDirectory>/received when Downloads is null or empty', () {
      const String overhopDir = '/Users/demo/Library/Application Support/overhop';
      expect(
        resolveDefaultSaveDirectory(
          operatingSystem: 'macos',
          overhopDirectory: overhopDir,
          macosDownloadsPath: null,
        ),
        p.join(overhopDir, 'received'),
      );
      expect(
        resolveDefaultSaveDirectory(
          operatingSystem: 'macos',
          overhopDirectory: overhopDir,
          macosDownloadsPath: '',
        ),
        p.join(overhopDir, 'received'),
      );
    });

    test('iOS uses Documents directory directly', () {
      final String dir = resolveDefaultSaveDirectory(
        operatingSystem: 'ios',
        overhopDirectory: '/var/mobile/app/support/overhop',
        iosDocumentsPath: '/var/mobile/app/Documents',
      );
      expect(dir, '/var/mobile/app/Documents');
    });

    test('Windows uses <overhopDirectory>/received', () {
      final String dir = resolveDefaultSaveDirectory(
        operatingSystem: 'windows',
        overhopDirectory: r'C:\Users\demo\AppData\Local\Overhop',
      );
      expect(dir, p.join(r'C:\Users\demo\AppData\Local\Overhop', 'received'));
    });
  });
}
