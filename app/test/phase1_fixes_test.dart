import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lanlink_app/controllers/settings_controller.dart';
import 'package:lanlink_app/data/fake/fake_backend.dart';
import 'package:lanlink_app/data/real/app_log.dart';
import 'package:lanlink_app/data/real/lan_transfer_service.dart';
import 'package:lanlink_app/data/real/system_platform_ports.dart';
import 'package:lanlink_app/domain/clock.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_core/lanlink_core.dart';
import 'package:path/path.dart' as p;

void main() {
  test('SystemPlatformPorts persists themeMode and accent across reloads',
      () async {
    final Directory temp =
        await Directory.systemTemp.createTemp('lanlink-p1-settings-');
    addTearDown(() => temp.delete(recursive: true));

    final String settingsPath = p.join(temp.path, 'settings.json');
    final String saveDir = p.join(temp.path, 'received');
    final SystemPlatformPorts ports = SystemPlatformPorts(
      settingsPath: settingsPath,
      defaultAlias: 'Host',
      defaultSaveDirectory: saveDir,
    );

    await ports.saveSettings(
      AppSettings(
        alias: 'Host',
        saveDirectory: saveDir,
        themeMode: 'dark',
        accent: 'violet',
      ),
    );

    final AppSettings reloaded = await ports.loadSettings();
    expect(reloaded.themeMode, 'dark');
    expect(reloaded.accent, 'violet');
  });

  test('SettingsController.setAppearance persists without clobbering fields',
      () async {
    final FakeBackend backend = FakeBackend();
    final SettingsController controller = SettingsController(
      platform: backend.platform,
      discovery: backend.discovery,
      transfer: backend.transfer,
    );
    addTearDown(controller.dispose);

    await controller.load();
    await controller.setAppearance(themeMode: 'dark', accent: 'pink');

    final AppSettings stored = await backend.platform.loadSettings();
    expect(stored.themeMode, 'dark');
    expect(stored.accent, 'pink');
    expect(stored.alias, isNotEmpty);
    expect(stored.saveDirectory, isNotEmpty);
  });

  test('LanTransferService hot-updates settings without restarting socket',
      () async {
    final Directory temp =
        await Directory.systemTemp.createTemp('lanlink-p1-hot-');
    addTearDown(() => temp.delete(recursive: true));

    final DeviceCertificate cert = await DeviceCertificate.loadOrCreate(
      directory: Directory(p.join(temp.path, 'certs')),
      commonName: 'hot-test',
    );
    final Directory dir1 = Directory(p.join(temp.path, 'dir1'));
    final Directory dir2 = Directory(p.join(temp.path, 'dir2'));
    await dir1.create(recursive: true);

    final LanTransferService service = LanTransferService(
      certificate: cert,
      clock: const SystemClock(),
      alias: 'Alpha',
      tcpPort: 0,
      saveDirectory: dir1.path,
      acceptUploads: true,
    );
    addTearDown(service.dispose);

    await service.startReceiver();
    final int? portBefore = service.localPort;
    expect(portBefore, isNotNull);

    await service.setAccepting(false);
    await service.setAlias('Beta');
    await service.setSaveDirectory(dir2.path);

    // Same bound ephemeral port proves the server did not tear down & rebind.
    expect(service.localPort, portBefore);
    expect(service.accepting, isFalse);
    expect(service.saveDirectory, dir2.path);
  });

  test('AppLog batches writes and flushes all lines cleanly on close',
      () async {
    final Directory temp =
        await Directory.systemTemp.createTemp('lanlink-p1-log-');
    addTearDown(() => temp.delete(recursive: true));

    final String logPath = p.join(temp.path, 'lanlink.log');
    final AppLog log = await AppLog.open(logPath);
    for (int i = 0; i < 20; i++) {
      log.log('line-$i');
    }
    await log.close();

    final String content = await File(logPath).readAsString();
    expect(content, contains('line-0'));
    expect(content, contains('line-19'));
  });
}
