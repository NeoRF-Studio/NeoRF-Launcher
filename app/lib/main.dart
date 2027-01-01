import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'app_controller.dart';
import 'portable_paths.dart';
import 'src/rust/frb_generated.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final portable = Platform.isWindows ? NeoRFPortablePaths.resolve() : null;
  if (portable != null) {
    try {
      await neorfMigrateLegacyPortableData(portable);
    } catch (error) {
      stderr.writeln('NeoRF data migration failed: $error');
    }
  }
  final window = WindowManager.instance.getCurrent();
  if (window != null) {
    window.title = 'NeoRF';
    window.titleBarStyle = TitleBarStyle.hidden;
    window.isWindowControlButtonsVisible = false;
    window.isResizable = true;
    window.isMaximizable = false;
    window.isFullScreenable = false;
    window.isMinimizable = true;
    window.setSize(const Size(760, 560).toNative(), false);
    window.minimumSize = const Size(760, 560).toNative();
    window.aspectRatio = 760 / 560;
    window.center();
  }

  final controller = AppController(
    supportDirectory: portable?.configDirectory,
    portableRoot: portable?.home,
  );
  try {
    final executableDirectory = File(Platform.resolvedExecutable).parent;
    final coreLibrary = Platform.isMacOS
        ? File(
            p.normalize(
              p.join(
                executableDirectory.path,
                '..',
                'Frameworks',
                'libneorf_core.dylib',
              ),
            ),
          )
        : File(p.join(executableDirectory.path, 'neorf_core.dll'));
    if (Platform.isMacOS && !coreLibrary.existsSync()) {
      throw StateError('NeoRF core library not found: ${coreLibrary.path}');
    }
    await NeoRFRust.init(
      externalLibrary: coreLibrary.existsSync()
          ? ExternalLibrary.open(coreLibrary.path)
          : null,
    );
    await controller.initialize();
  } catch (error) {
    stderr.writeln('NeoRF startup failed: $error');
    controller.startupError = 'NeoRF 启动失败：$error';
    controller.initialized = true;
  }
  if (window != null) {
    window.show();
    window.focus();
  }
  runApp(NeoRFApp(controller: controller));
}
