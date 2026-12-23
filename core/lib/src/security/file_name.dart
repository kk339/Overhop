/// Untrusted file-name sanitisation for the (M2) receive path.
///
/// These helpers are placed here now so the security-critical logic lives in
/// one reviewed location before the upload flow is implemented.
library;

import 'dart:io';

/// Windows reserved device names (case-insensitive, extension ignored).
const Set<String> _reservedNames = {
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

/// Maximum length of a sanitised single file-name segment.
const int kMaxFileNameLength = 200;

final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _illegalWindowsCharsPattern = RegExp(r'[<>:"|?*]');
final RegExp _trailingDotsOrSpacesPattern = RegExp(r'[. ]+$');
final RegExp _trailingSpacesPattern = RegExp(r' +$');

String _truncatePreservingExtension(String name, int maxLength) {
  if (name.length <= maxLength) {
    return name;
  }
  final int dot = name.lastIndexOf('.');
  if (dot > 0 && name.length - dot <= 12) {
    final String extension = name.substring(dot);
    final int maxStem = maxLength - extension.length;
    if (maxStem > 0) {
      final String stem = name
          .substring(0, maxStem)
          .replaceAll(_trailingDotsOrSpacesPattern, '');
      return '${stem.isEmpty ? 'unnamed' : stem}$extension';
    }
  }
  return name
      .substring(0, maxLength)
      .replaceAll(_trailingDotsOrSpacesPattern, '');
}

/// Sanitises an untrusted, peer-supplied file name so the resulting path can
/// never escape the target directory.
///
/// Steps, in order:
///  1. collapse `\` to `/` and keep only the last path component;
///  2. strip control characters;
///  3. replace characters illegal on Windows (`< > : " | ? *`);
///  4. strip trailing dots and spaces (Windows silently drops them);
///  5. reject `.`, `..` and empty names;
///  6. cap the total length to [kMaxFileNameLength], then re-strip trailing
///     dots/spaces and fall back if truncation left an empty name;
///  7. de-fang reserved Windows device names on the final stem (re-capping if
///     the leading `_` pushed the name over [kMaxFileNameLength]).
///
/// It never returns an empty string.
String sanitizeFileName(String raw) {
  var name = raw.replaceAll('\\', '/');
  final lastSlash = name.lastIndexOf('/');
  if (lastSlash >= 0) {
    name = name.substring(lastSlash + 1);
  }
  name = name.replaceAll(_controlCharsPattern, '');
  name = name.replaceAll(_illegalWindowsCharsPattern, '_');
  name = name.replaceAll(_trailingDotsOrSpacesPattern, '');
  if (name.isEmpty || name == '.' || name == '..') {
    name = 'unnamed';
  }
  if (name.length > kMaxFileNameLength) {
    name = _truncatePreservingExtension(name, kMaxFileNameLength);
  }
  name = name.replaceAll(_trailingDotsOrSpacesPattern, '');
  if (name.isEmpty || name == '.' || name == '..') {
    name = 'unnamed';
  }
  final String stem = (name.contains('.')
          ? name.substring(0, name.indexOf('.'))
          : name)
      .replaceAll(_trailingSpacesPattern, '');
  if (_reservedNames.contains(stem.toUpperCase())) {
    name = '_$name';
    if (name.length > kMaxFileNameLength) {
      name = _truncatePreservingExtension(name, kMaxFileNameLength)
          .replaceAll(_trailingDotsOrSpacesPattern, '');
    }
  }
  return name;
}

/// Formats a collision-avoiding variant of a pre-sanitised [safeName] for
/// duplicate attempt [index] (`0` returns [safeName] unchanged; `n >= 1`
/// inserts ` (n)` before the extension while keeping the result bounded to
/// [kMaxFileNameLength] and free of trailing dots or spaces).
String formatIndexedFileName(String safeName, int index) {
  if (index == 0) {
    return safeName;
  }
  final String suffix = ' ($index)';
  final int dot = safeName.lastIndexOf('.');
  final bool hasExtension = dot > 0 &&
      (kMaxFileNameLength - suffix.length - (safeName.length - dot) > 0);
  final String rawStem = hasExtension ? safeName.substring(0, dot) : safeName;
  final String extension = hasExtension ? safeName.substring(dot) : '';
  final int maxStem = kMaxFileNameLength - suffix.length - extension.length;
  var stem =
      rawStem.length > maxStem && maxStem > 0 ? rawStem.substring(0, maxStem) : rawStem;
  stem = stem.replaceAll(_trailingDotsOrSpacesPattern, '');
  if (stem.isEmpty) {
    stem = 'unnamed';
  }
  return '$stem$suffix$extension'.replaceAll(_trailingDotsOrSpacesPattern, '');
}

/// Resolves a non-colliding [File] inside [directory].
///
/// Existing files are never overwritten (security checklist item "静默覆盖"):
/// a numeric suffix ` (n)` is inserted before the extension until a free name
/// is found.
Future<File> resolveUniqueFile(Directory directory, String rawFileName) async {
  await directory.create(recursive: true);
  final safe = sanitizeFileName(rawFileName);
  final separator = Platform.pathSeparator;
  var candidate = File('${directory.path}$separator$safe');
  if (!await candidate.exists()) {
    return candidate;
  }
  for (var index = 1; index < 100000; index++) {
    final String indexed = formatIndexedFileName(safe, index);
    candidate = File('${directory.path}$separator$indexed');
    if (!await candidate.exists()) {
      return candidate;
    }
  }
  throw FileSystemException('could not resolve a unique file name', safe);
}
