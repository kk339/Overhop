/// Pure-Dart payload encoder/parser for `overhop://connect?...` QR codes and
/// direct LAN address handoff.
///
/// **Layering:** pure Dart (`dart:core` only) — zero `flutter` or `dart:io`
/// imports so domain logic stays testable and Web-safe.
library;

/// Default TCP port used when a connect URI or bare IP omits a port.
const int kDefaultQrConnectPort = 49494;

/// URI scheme for Overhop direct-connect QR codes.
const String kQrConnectScheme = 'overhop';

/// Parsed connection payload carried by an Overhop QR code or pasted link.
class QrConnectPayload {
  /// Creates a connect payload.
  const QrConnectPayload({
    required this.host,
    this.port = kDefaultQrConnectPort,
    this.fingerprint,
    this.alias,
  });

  /// LAN IP address or local hostname of the peer.
  final String host;

  /// Peer listening TCP port (`1..65535`).
  final int port;

  /// Optional peer certificate fingerprint (full or short prefix).
  final String? fingerprint;

  /// Optional human-readable device alias.
  final String? alias;

  /// Canonical `host:port` string suitable for `HomeController.addManualPeer`.
  String get manualTarget {
    if (host.contains(':') && !host.startsWith('[')) {
      return '[$host]:$port';
    }
    return '$host:$port';
  }

  /// Encodes this payload into a compact `overhop://connect?...` URI.
  String encode() {
    final StringBuffer buffer = StringBuffer('$kQrConnectScheme://connect')
      ..write('?h=')
      ..write(Uri.encodeQueryComponent(host.trim()))
      ..write('&p=')
      ..write(port);
    final String? fp = fingerprint?.trim();
    if (fp != null && fp.isNotEmpty) {
      buffer
        ..write('&fp=')
        ..write(Uri.encodeQueryComponent(fp));
    }
    final String? name = alias?.trim();
    if (name != null && name.isNotEmpty) {
      buffer
        ..write('&a=')
        ..write(Uri.encodeQueryComponent(name));
    }
    return buffer.toString();
  }

  /// Attempts to parse [raw] as either an `overhop://connect?...` URI or a
  /// plain LAN `IP` / `IP:PORT` string (including `[IPv6]` / `[IPv6]:PORT`).
  ///
  /// Returns `null` for unrelated URLs (e.g. `https://example.com`) or
  /// arbitrary non-Overhop QR text.
  static QrConnectPayload? tryParse(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    if (trimmed.contains('://')) {
      return _tryParseUri(trimmed);
    }

    return _tryParsePlainAddress(trimmed);
  }

  static QrConnectPayload? _tryParseUri(String raw) {
    final Uri? uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme.toLowerCase() != kQrConnectScheme) {
      return null;
    }
    final String authority = uri.host.toLowerCase();
    final String path = uri.path.toLowerCase();
    final bool isConnect = authority == 'connect' ||
        (authority.isEmpty && (path == '/connect' || path == 'connect'));
    if (!isConnect) {
      return null;
    }

    final String? rawHost = uri.queryParameters['h']?.trim();
    if (rawHost == null || rawHost.isEmpty) {
      return null;
    }
    final String normalizedHost = _stripIpv6Brackets(rawHost);
    if (!_isValidUriHost(normalizedHost)) {
      return null;
    }

    final String? rawPort = uri.queryParameters['p']?.trim();
    final int port;
    if (rawPort == null || rawPort.isEmpty) {
      port = kDefaultQrConnectPort;
    } else {
      final int? parsedPort = int.tryParse(rawPort);
      if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
        return null;
      }
      port = parsedPort;
    }

    final String? rawFp = uri.queryParameters['fp']?.trim();
    final String? fp = (rawFp != null && rawFp.isNotEmpty) ? rawFp : null;

    final String? rawAlias = uri.queryParameters['a']?.trim();
    final String? alias =
        (rawAlias != null && rawAlias.isNotEmpty) ? rawAlias : null;

    return QrConnectPayload(
      host: normalizedHost,
      port: port,
      fingerprint: fp,
      alias: alias,
    );
  }

  static QrConnectPayload? _tryParsePlainAddress(String raw) {
    if (raw.contains(RegExp(r'[\s/?#]'))) {
      return null;
    }

    // Bracketed IPv6: `[fe80::1]` or `[fe80::1]:49494`.
    if (raw.startsWith('[')) {
      final int close = raw.indexOf(']');
      if (close <= 1) {
        return null;
      }
      final String host = raw.substring(1, close);
      if (!_isValidIpv6(host)) {
        return null;
      }
      final String rest = raw.substring(close + 1);
      if (rest.isEmpty) {
        return QrConnectPayload(host: host, port: kDefaultQrConnectPort);
      }
      if (!rest.startsWith(':')) {
        return null;
      }
      final int? port = _parsePort(rest.substring(1));
      if (port == null) {
        return null;
      }
      return QrConnectPayload(host: host, port: port);
    }

    // Bare IPv6 without brackets (contains >= 2 colons).
    final int firstColon = raw.indexOf(':');
    final int lastColon = raw.lastIndexOf(':');
    if (firstColon != -1 && firstColon != lastColon) {
      if (_isValidIpv6(raw)) {
        return QrConnectPayload(host: raw, port: kDefaultQrConnectPort);
      }
      return null;
    }

    // IPv4 or IPv4:port.
    if (firstColon != -1) {
      final String host = raw.substring(0, firstColon);
      final int? port = _parsePort(raw.substring(firstColon + 1));
      if (port == null || !_isValidIpv4(host)) {
        return null;
      }
      return QrConnectPayload(host: host, port: port);
    }

    if (_isValidIpv4(raw)) {
      return QrConnectPayload(host: raw, port: kDefaultQrConnectPort);
    }
    return null;
  }

  static int? _parsePort(String value) {
    if (value.isEmpty) {
      return null;
    }
    final int? parsed = int.tryParse(value);
    if (parsed == null || parsed < 1 || parsed > 65535) {
      return null;
    }
    return parsed;
  }

  static String _stripIpv6Brackets(String value) {
    if (value.startsWith('[') && value.endsWith(']') && value.length > 2) {
      return value.substring(1, value.length - 1);
    }
    return value;
  }

  static bool _isValidUriHost(String host) {
    if (host.isEmpty || host.length > 253) {
      return false;
    }
    if (host.contains(RegExp(r'[\s/\\?#]'))) {
      return false;
    }
    if (_isValidIpv4(host) || _isValidIpv6(host)) {
      return true;
    }
    // Allow local hostnames (e.g. `workstation.local`) inside `overhop://`.
    return RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(host);
  }

  static bool _isValidIpv4(String host) {
    try {
      Uri.parseIPv4Address(host);
      return true;
    } on FormatException {
      return false;
    }
  }

  static bool _isValidIpv6(String host) {
    try {
      final int zoneIndex = host.indexOf('%');
      final String address =
          zoneIndex == -1 ? host : host.substring(0, zoneIndex);
      Uri.parseIPv6Address(address);
      return true;
    } on FormatException {
      return false;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is QrConnectPayload &&
      other.host == host &&
      other.port == port &&
      other.fingerprint == fingerprint &&
      other.alias == alias;

  @override
  int get hashCode => Object.hash(host, port, fingerprint, alias);

  @override
  String toString() =>
      'QrConnectPayload(host: $host, port: $port, fp: $fingerprint, alias: $alias)';
}
