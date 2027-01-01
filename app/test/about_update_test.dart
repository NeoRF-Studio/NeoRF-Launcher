import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neorf_launcher/neorf_updates.dart';
import 'package:neorf_launcher/ui/neorf_widgets.dart';
import 'package:neorf_launcher/ui/settings_page.dart';

class _FakeUpdateService implements NeoRFUpdateService {
  _FakeUpdateService({this.update});

  final NeoRFUpdateInfo? update;
  int checks = 0;
  int installs = 0;

  @override
  Future<NeoRFUpdateCheckResult> checkForUpdate() async {
    checks++;
    return NeoRFUpdateCheckResult(update: update);
  }

  @override
  Future<void> downloadAndInstall(
    NeoRFUpdateInfo update, {
    required NeoRFUpdateProgress onProgress,
  }) async {
    installs++;
    onProgress(0.5);
    await Future<void>.delayed(Duration.zero);
    onProgress(1);
  }
}

NeoRFUpdateInfo _updateInfo() {
  return NeoRFUpdateInfo(
    version: '0.1.0-rc.2',
    tag: 'v0.1.0-rc.2',
    notes: '',
    downloadUrl: Uri.parse('https://example.com/NeoRF.exe'),
    pageUrl: Uri.parse('https://example.com/releases'),
  );
}

void main() {
  testWidgets('about update button checks and installs an update', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(760, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _FakeUpdateService(update: _updateInfo());
    final controller = NeoRFUpdateController(service: service);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: neorfThemeData(),
        home: Scaffold(body: AboutPanel(updateController: controller)),
      ),
    );
    await tester.pump();
    expect(find.text('NeoRF 的开发者'), findsOneWidget);
    if (Platform.isMacOS) {
      expect(find.text('获取更新'), findsOneWidget);
      expect(service.checks, 0);
      return;
    }
    expect(find.text('检查更新'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('check-update')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(service.checks, 1);
    expect(find.text('更新到 0.1.0-rc.2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('check-update')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(service.installs, 1);
    expect(find.text('重启后生效'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
