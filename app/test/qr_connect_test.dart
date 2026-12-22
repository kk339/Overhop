import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/real/native_qr_scanner.dart';
import 'package:overhop_app/domain/peer_discovery.dart';
import 'package:overhop_app/domain/qr_connect.dart';
import 'package:overhop_app/domain/qr_scanner.dart';
import 'package:overhop_app/ui/widgets/manual_peer_dialog.dart';
import 'package:overhop_app/ui/widgets/qr_code_view.dart';

import 'support/fakes.dart';
import 'support/pump_app.dart';

class _FakeQrScanner implements QrScannerPort {
  _FakeQrScanner({
    required this.isSupported,
    QrScanResult? nextResult,
  }) : nextResult = nextResult ?? const QrScanResult.canceled();

  @override
  final bool isSupported;

  QrScanResult nextResult;
  int scanCount = 0;

  @override
  Future<QrScanResult> scan() async {
    scanCount++;
    return nextResult;
  }
}

void _expectFinderAt(QrMatrix m, int topRow, int leftCol) {
  for (int dr = 0; dr < 7; dr++) {
    for (int dc = 0; dc < 7; dc++) {
      final bool expectedDark = dr == 0 ||
          dr == 6 ||
          dc == 0 ||
          dc == 6 ||
          (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4);
      expect(
        m.isDark(topRow + dr, leftCol + dc),
        expectedDark,
        reason: 'Finder mismatch at ($topRow+$dr, $leftCol+$dc)',
      );
    }
  }
}

void _expectValidQrStructure(QrMatrix m) {
  expect(m.version, inInclusiveRange(1, 10));
  expect(m.size, 21 + 4 * (m.version - 1));

  // 3 finder patterns at top-left, top-right, bottom-left.
  _expectFinderAt(m, 0, 0);
  _expectFinderAt(m, 0, m.size - 7);
  _expectFinderAt(m, m.size - 7, 0);

  // Separators around top-left finder.
  for (int i = 0; i <= 7; i++) {
    expect(m.isDark(7, i), isFalse);
    expect(m.isDark(i, 7), isFalse);
  }

  // Timing patterns on row 6 and column 6.
  for (int i = 8; i <= m.size - 9; i++) {
    expect(m.isDark(6, i), i.isEven, reason: 'Row 6 timing at col $i');
    expect(m.isDark(i, 6), i.isEven, reason: 'Col 6 timing at row $i');
  }

  // Fixed dark module at (4*V + 9, 8).
  expect(m.isDark(4 * m.version + 9, 8), isTrue);

  // Format information copies must agree on all 15 bits.
  const List<int> row8Cols = <int>[0, 1, 2, 3, 4, 5, 7, 8];
  const List<int> col8Rows = <int>[7, 5, 4, 3, 2, 1, 0];
  for (int i = 0; i < 7; i++) {
    expect(
      m.isDark(8, row8Cols[i]),
      m.isDark(m.size - 1 - i, 8),
      reason: 'Format bit ${14 - i} mismatch between copies',
    );
  }
  expect(m.isDark(8, 8), m.isDark(8, m.size - 8));
  for (int i = 0; i < 7; i++) {
    expect(
      m.isDark(col8Rows[i], 8),
      m.isDark(8, m.size - 7 + i),
      reason: 'Format bit ${6 - i} mismatch between copies',
    );
  }

  // Reasonable dark/light balance.
  int dark = 0;
  final int total = m.size * m.size;
  for (int r = 0; r < m.size; r++) {
    for (int c = 0; c < m.size; c++) {
      if (m.isDark(r, c)) {
        dark++;
      }
    }
  }
  final double ratio = dark / total;
  expect(ratio, greaterThan(0.25));
  expect(ratio, lessThan(0.75));
}

void main() {
  group('QrConnectPayload encode & parse', () {
    test('round-trips IPv4, custom port, fingerprint, and Chinese alias', () {
      const QrConnectPayload original = QrConnectPayload(
        host: '192.168.1.20',
        port: 51234,
        fingerprint: 'A1B2C3D4E5F60718',
        alias: '我的电脑 Mac',
      );
      final String encoded = original.encode();
      expect(encoded, startsWith('overhop://connect?h=192.168.1.20&p=51234'));
      expect(encoded, contains('&fp=A1B2C3D4E5F60718'));
      expect(encoded, contains('&a='));

      final QrConnectPayload? parsed = QrConnectPayload.tryParse(encoded);
      expect(parsed, original);
      expect(parsed!.manualTarget, '192.168.1.20:51234');
    });

    test('parses case-insensitive scheme and defaults omitted port', () {
      final QrConnectPayload? parsed = QrConnectPayload.tryParse(
        'OVERHOP://CONNECT?h=10.0.0.8&a=Desk',
      );
      expect(parsed, isNotNull);
      expect(parsed!.host, '10.0.0.8');
      expect(parsed.port, kDefaultQrConnectPort);
      expect(parsed.alias, 'Desk');
      expect(parsed.manualTarget, '10.0.0.8:49494');
    });

    test('accepts plain IP, IP:PORT, and bracketed IPv6', () {
      final QrConnectPayload? ipOnly =
          QrConnectPayload.tryParse('192.168.31.15');
      expect(ipOnly, isNotNull);
      expect(ipOnly!.host, '192.168.31.15');
      expect(ipOnly.port, kDefaultQrConnectPort);
      expect(ipOnly.manualTarget, '192.168.31.15:49494');

      final QrConnectPayload? ipPort =
          QrConnectPayload.tryParse('192.168.31.15:50001');
      expect(ipPort, isNotNull);
      expect(ipPort!.host, '192.168.31.15');
      expect(ipPort.port, 50001);

      final QrConnectPayload? ipv6 =
          QrConnectPayload.tryParse('[fe80::1]:49494');
      expect(ipv6, isNotNull);
      expect(ipv6!.host, 'fe80::1');
      expect(ipv6.port, 49494);
      expect(ipv6.manualTarget, '[fe80::1]:49494');
    });

    test('rejects unrelated URLs, invalid ports, and arbitrary text', () {
      const List<String> invalidInputs = <String>[
        '',
        '   ',
        'https://example.com/menu?table=8',
        'weixin://wxpay/bizpayurl?pr=123456',
        'overhop://other?h=192.168.1.1&p=49494',
        'overhop://connect?p=49494',
        'overhop://connect?h=192.168.1.1&p=0',
        'overhop://connect?h=192.168.1.1&p=70000',
        'overhop://connect?h=192.168.1.1&p=abc',
        '999.168.1.1',
        '192.168.1.1:99999',
        'hello world',
      ];
      for (final String bad in invalidInputs) {
        expect(
          QrConnectPayload.tryParse(bad),
          isNull,
          reason: 'Should reject "$bad"',
        );
      }
    });
  });

  group('ISO/IEC 18004 pure-Dart QR encoder', () {
    test('short (~20 bytes), medium (~95 bytes), and long (~180 bytes) inputs',
        () {
      const String shortData = 'overhop://connect?h=1';
      final String mediumData = const QrConnectPayload(
        host: '192.168.100.245',
        port: 49494,
        fingerprint: 'A1B2C3D4E5F60718',
        alias: 'MacBook-Pro',
      ).encode();
      final String longData =
          'overhop://connect?h=192.168.100.245&p=49494&fp=${'A' * 64}&a=${'X' * 66}';

      expect(shortData.length, inInclusiveRange(15, 25));
      expect(mediumData.length, inInclusiveRange(70, 110));
      expect(longData.length, inInclusiveRange(165, 210));

      final QrMatrix mShort = encodeQrMatrix(shortData);
      final QrMatrix mMedium = encodeQrMatrix(mediumData);
      final QrMatrix mLong = encodeQrMatrix(longData);

      _expectValidQrStructure(mShort);
      _expectValidQrStructure(mMedium);
      _expectValidQrStructure(mLong);

      expect(mShort.version, 2);
      expect(mMedium.version, inInclusiveRange(4, 6));
      expect(mLong.version, inInclusiveRange(9, 10));

      // Deterministic across repeated invocations.
      final QrMatrix mMediumAgain = encodeQrMatrix(mediumData);
      expect(mMediumAgain.version, mMedium.version);
      expect(mMediumAgain.size, mMedium.size);
      for (int r = 0; r < mMedium.size; r++) {
        for (int c = 0; c < mMedium.size; c++) {
          expect(mMediumAgain.isDark(r, c), mMedium.isDark(r, c));
        }
      }
    });

    test('throws ArgumentError when payload exceeds V10-M 213-byte limit', () {
      expect(
        () => encodeQrMatrix('A' * 214),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('NativeQrScanner MethodChannel contract', () {
    test('maps ok, canceled, denied, busy, and error responses accurately',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel channel = MethodChannel(kQrScannerChannelName);
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      Map<String, Object?> nextReply = <String, Object?>{'status': 'canceled'};
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        expect(call.method, kScanQrCodeMethod);
        expect(call.arguments, isNull);
        return nextReply;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
      });

      final NativeQrScanner scanner = NativeQrScanner(enabled: true);
      expect(scanner.isSupported, isTrue);

      nextReply = <String, Object?>{
        'status': 'ok',
        'text': 'overhop://connect?h=192.168.1.20&p=49494',
      };
      final QrScanResult ok = await scanner.scan();
      expect(ok.status, QrScanStatus.ok);
      expect(ok.text, 'overhop://connect?h=192.168.1.20&p=49494');

      nextReply = <String, Object?>{'status': 'canceled'};
      expect((await scanner.scan()).status, QrScanStatus.canceled);

      nextReply = <String, Object?>{'status': 'denied'};
      expect((await scanner.scan()).status, QrScanStatus.denied);

      nextReply = <String, Object?>{'status': 'busy'};
      expect((await scanner.scan()).status, QrScanStatus.failed);

      nextReply = <String, Object?>{'status': 'error', 'message': '相机初始化失败'};
      final QrScanResult err = await scanner.scan();
      expect(err.status, QrScanStatus.failed);
      expect(err.message, '相机初始化失败');
    });
  });

  group('PhoneShell QR scan entry point', () {
    testWidgets(
      'shows phone-scan-qr-button only when qrScanner.isSupported is true',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(400, 840));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);

        await pumpShell(
          tester,
          backend: backend,
          qrScanner: const NoopQrScanner(),
          settle: true,
        );
        expect(
          find.byKey(const ValueKey<String>('phone-scan-qr-button')),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        final _FakeQrScanner supportedScanner =
            _FakeQrScanner(isSupported: true);
        await pumpShell(
          tester,
          backend: backend,
          qrScanner: supportedScanner,
          settle: true,
        );
        expect(
          find.byKey(const ValueKey<String>('phone-scan-qr-button')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'scanning a valid overhop:// QR probes peer, opens conversation, and shows toast',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(400, 840));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);
        backend.discovery.setManualProbeOutcome(
          const ManualProbeOk(
            fingerprint: 'MAC1234567890',
            alias: 'Mac',
            host: '192.168.1.20',
            port: 49494,
          ),
        );
        final _FakeQrScanner scanner = _FakeQrScanner(
          isSupported: true,
          nextResult: const QrScanResult.ok(
            'overhop://connect?h=192.168.1.20&p=49494&a=Mac',
          ),
        );

        await pumpShell(
          tester,
          backend: backend,
          qrScanner: scanner,
          settle: true,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('phone-scan-qr-button')),
        );
        await tester.pumpAndSettle();

        expect(scanner.scanCount, 1);
        expect(
          backend.discovery.probeHostCalls,
          <String>['192.168.1.20:49494'],
        );
        // Conversation detail opened with Mac in the app bar + toast shown.
        expect(find.text('Mac'), findsWidgets);
        expect(find.text('已连接 Mac'), findsOneWidget);
        // Scan button is hidden once inside conversation detail.
        expect(
          find.byKey(const ValueKey<String>('phone-scan-qr-button')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'shows clear Chinese notices for unrelated QR and denied permission',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(400, 840));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);
        final _FakeQrScanner scanner = _FakeQrScanner(
          isSupported: true,
          nextResult: const QrScanResult.ok('https://restaurant.example/menu'),
        );

        await pumpShell(
          tester,
          backend: backend,
          qrScanner: scanner,
          settle: true,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('phone-scan-qr-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('这不是 Overhop 的连接二维码'), findsOneWidget);
        expect(backend.discovery.probeHostCalls, isEmpty);

        scanner.nextResult = const QrScanResult.denied();
        await tester.tap(
          find.byKey(const ValueKey<String>('phone-scan-qr-button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('需要相机权限才能扫码'), findsOneWidget);
      },
    );
  });

  group('ManualPeerDialog QR display & paste/scan integration', () {
    testWidgets(
      'shows QrCodeView when local IP is present and supports pasting overhop:// URI',
      (WidgetTester tester) async {
        final List<String> connected = <String>[];
        await pumpApp(
          tester,
          ManualPeerDialog(
            localAddress: '192.168.1.10',
            localPort: 49494,
            localFingerprint: 'AABBCCDD11223344',
            localAlias: 'Desktop',
            onConnect: (String target) async {
              connected.add(target);
              return null;
            },
          ),
          settle: true,
        );

        expect(find.byType(QrCodeView), findsOneWidget);
        expect(find.text('二维码直连'), findsOneWidget);
        expect(find.text('复制连接串'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('manual-peer-scan-qr')),
          findsNothing,
        );

        await tester.enterText(
          find.byKey(const ValueKey<String>('manual-peer-input')),
          'overhop://connect?h=192.168.1.25&p=50000&a=Mac',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('manual-peer-connect')),
        );
        await tester.pumpAndSettle();

        expect(connected, <String>['192.168.1.25:50000']);
      },
    );

    testWidgets(
      'hides QrCodeView when local IP is absent and shows scan button when supported',
      (WidgetTester tester) async {
        final List<String> connected = <String>[];
        final _FakeQrScanner scanner = _FakeQrScanner(
          isSupported: true,
          nextResult: const QrScanResult.ok(
            'overhop://connect?h=10.0.0.42&p=49494&a=Studio',
          ),
        );
        await pumpApp(
          tester,
          ManualPeerDialog(
            localAddress: null,
            localPort: null,
            onConnect: (String target) async {
              connected.add(target);
              return null;
            },
          ),
          qrScanner: scanner,
          settle: true,
        );

        expect(find.byType(QrCodeView), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('manual-peer-scan-qr')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('manual-peer-scan-qr')),
        );
        await tester.pumpAndSettle();

        expect(scanner.scanCount, 1);
        expect(connected, <String>['10.0.0.42:49494']);
      },
    );
  });
}
