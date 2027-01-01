import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neorf_launcher/app_controller.dart';
import 'package:neorf_launcher/src/rust/frb_generated.dart';
import 'package:neorf_launcher/ui/neorf_icons.dart';
import 'package:neorf_launcher/ui/neorf_widgets.dart';
import 'package:neorf_launcher/ui/settings_page.dart';
import 'package:neorf_launcher/ui/smooth_scroll_controller.dart';

Finder settingsScrollView() => find.byWidgetPredicate(
  (widget) =>
      widget is SingleChildScrollView &&
      widget.controller is NeoRFSmoothScrollController,
);

void expectPanelUsesTitledCards(
  WidgetTester tester,
  Type panelType,
  int count,
) {
  final sidebarRect = tester.getRect(
    find.byKey(const ValueKey('settings-sidebar')),
  );
  final pageRect = tester.getRect(find.byType(SettingsPage));
  final panelRect = tester.getRect(find.byType(panelType));
  final cards = find.descendant(
    of: find.byType(panelType),
    matching: find.byType(NeoRFCard),
  );
  expect(cards, findsNWidgets(count));
  final cardRect = tester.getRect(cards.first);
  expect(
    cardRect.top,
    closeTo(panelRect.top, 0.01),
    reason: '$panelType card top',
  );
  expect(sidebarRect.top, closeTo(panelRect.top, 0.01));
  expect(sidebarRect.bottom, closeTo(pageRect.bottom - 16, 0.01));
  expect(
    cardRect.left,
    closeTo(panelRect.left, 0.01),
    reason: '$panelType left',
  );
}

void expectCardTitleInside(WidgetTester tester, Type panelType, String title) {
  final label = find.descendant(
    of: find.byType(panelType),
    matching: find.text(title),
  );
  expect(label, findsOneWidget, reason: title);
  final card = find.ancestor(of: label, matching: find.byType(NeoRFCard));
  expect(card, findsOneWidget, reason: '$title inside card');
  final cardRect = tester.getRect(card);
  final labelRect = tester.getRect(label);
  expect(labelRect.left, closeTo(cardRect.left + 24, 0.01), reason: title);
  expect(labelRect.top, closeTo(cardRect.top + 22.67, 0.01), reason: title);
}

void expectBottomAction(WidgetTester tester, Type panelType, String key) {
  final pageRect = tester.getRect(find.byType(SettingsPage));
  final panelRect = tester.getRect(find.byType(panelType));
  final actionRect = tester.getRect(find.byKey(ValueKey(key)));
  expect(
    actionRect.center.dx,
    closeTo(panelRect.center.dx, 0.01),
    reason: '$key horizontal center',
  );
  expect(
    actionRect.bottom,
    closeTo(pageRect.bottom - 16 - 14, 0.01),
    reason: '$key bottom',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await NeoRFRust.init();
  });

  test('launcher package version is 0.1.0-rc.1', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 0.1.0-rc.1+1'),
    );
    expect(File('assets/author.png').existsSync(), isTrue);
  });

  testWidgets('settings panels split functions into titled cards', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = Directory.systemTemp.createTempSync('neorf-settings-');
    final controller = AppController(
      supportDirectory: directory,
      enablePolling: false,
    );
    await tester.runAsync(controller.initialize);
    var section = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: neorfThemeData(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SettingsPage(
              controller: controller,
              section: section,
              onSectionChanged: (value) => setState(() => section = value),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('设置'), findsNothing);
    expect(find.text('返回启动'), findsNothing);
    expect(find.byType(NeoRFPanelHeader), findsNothing);
    final sidebar = find.byKey(const ValueKey('settings-sidebar'));
    expect(
      find.descendant(of: sidebar, matching: find.text('启动器')),
      findsOneWidget,
    );
    for (final label in ['启动设置', '运行工具', '关于']) {
      expect(
        find.descendant(of: sidebar, matching: find.text(label)),
        findsOneWidget,
        reason: label,
      );
    }
    expect(
      find.descendant(of: sidebar, matching: find.text('关于与作者')),
      findsNothing,
    );
    for (final label in ['实例管理', '账号管理']) {
      expect(
        find.descendant(of: sidebar, matching: find.text(label)),
        findsNothing,
        reason: label,
      );
    }
    final launchTile = find.byWidgetPredicate(
      (widget) => widget is NeoRFSidebarTile && widget.label == '启动设置',
    );
    final sidebarRect = tester.getRect(sidebar);
    final tileIconRect = tester.getRect(
      find.descendant(of: launchTile, matching: find.byType(NeoRFIcon)).first,
    );
    final tileLabelRect = tester.getRect(
      find.descendant(of: launchTile, matching: find.text('启动设置')),
    );
    expect(tileIconRect.left - sidebarRect.left, closeTo(24, 0.01));
    expect(sidebarRect.right - tileLabelRect.right, closeTo(24, 0.01));
    expect(find.text('游戏根目录'), findsOneWidget);
    expect(find.text('Java 可执行文件（可选）'), findsOneWidget);
    expectPanelUsesTitledCards(tester, LaunchSettingsPanel, 4);
    for (final title in ['游戏目录与下载', 'Java 与内存', '窗口与游戏参数', '高级启动选项']) {
      expectCardTitleInside(tester, LaunchSettingsPanel, title);
    }
    expectBottomAction(tester, LaunchSettingsPanel, 'settings-save');
    await tester.tap(find.text('运行工具').first);
    await tester.pumpAndSettle();
    expect(find.text('运行工具'), findsOneWidget);
    expect(find.byType(NeoRFPanelHeader), findsNothing);
    expect(find.text('查看日志'), findsOneWidget);
    expect(find.text('服务器状态查询'), findsNothing);
    expect(find.text('服务器地址'), findsNothing);
    expectPanelUsesTitledCards(tester, ToolsPanel, 1);
    expectCardTitleInside(tester, ToolsPanel, '游戏进程与日志');
    await tester.tap(find.descendant(of: sidebar, matching: find.text('关于')));
    await tester.pumpAndSettle();
    expect(find.byType(NeoRFPanelHeader), findsNothing);
    expectCardTitleInside(tester, AboutPanel, '关于');
    expectPanelUsesTitledCards(tester, AboutPanel, 1);
    final aboutCards = find.descendant(
      of: find.byType(AboutPanel),
      matching: find.byType(NeoRFCard),
    );
    expect(aboutCards, findsOneWidget);
    final aboutCardRect = tester.getRect(aboutCards);
    expect(
      tester.getTopLeft(find.text('NeoRF Launcher')).dx,
      closeTo(aboutCardRect.left + 24 + 64 + 20, 0.01),
    );
    expect(
      tester.getTopLeft(find.text('星川羽衣')).dx,
      closeTo(aboutCardRect.left + 24 + 64 + 20, 0.01),
    );
    final launcherName = tester.widget<Text>(find.text('NeoRF Launcher'));
    final authorName = tester.widget<Text>(find.text('星川羽衣'));
    expect(launcherName.style?.fontSize, authorName.style?.fontSize);
    expect(launcherName.style?.fontWeight, authorName.style?.fontWeight);
    final launcherDetail = tester.widget<Text>(find.text('版本 0.1.0-rc.1'));
    final authorDetail = tester.widget<Text>(find.text('NeoRF 的开发者'));
    expect(launcherDetail.style?.fontSize, authorDetail.style?.fontSize);
    expect(launcherDetail.style?.fontWeight, authorDetail.style?.fontWeight);
    expect(launcherDetail.style?.color, authorDetail.style?.color);
    expect(find.text('ShengDan0914'), findsNothing);
    expect(find.text('关于与作者'), findsNothing);
    expect(find.text('关于与诊断'), findsNothing);
    expect(find.text('NeoRF Launcher'), findsOneWidget);
    expect(find.text('版本 0.1.0-rc.1'), findsOneWidget);
    expect(find.text('星川羽衣'), findsOneWidget);
    expect(find.text('NeoRF 的开发者'), findsOneWidget);
    expect(
      Platform.isMacOS
          ? find.text('获取更新')
          : find.byKey(const ValueKey('check-update')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName == 'assets/author.png',
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AboutPanel),
        matching: find.byType(Divider),
      ),
      findsNothing,
    );
    expect(find.textContaining('探测结果'), findsNothing);
    expect(find.textContaining('内核版本'), findsNothing);
    expect(find.textContaining('应用数据目录'), findsNothing);
    expect(find.textContaining('游戏根目录'), findsNothing);
    expect(find.text('重新探测'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });

  testWidgets('all settings sections use smooth mouse-wheel scrolling', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = Directory.systemTemp.createTempSync('neorf-settings-');
    final controller = AppController(
      supportDirectory: directory,
      enablePolling: false,
    );
    await tester.runAsync(controller.initialize);
    var section = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: neorfThemeData(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SettingsPage(
              controller: controller,
              section: section,
              onSectionChanged: (value) => setState(() => section = value),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    for (final label in ['启动设置', '运行工具', '关于']) {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
      expect(settingsScrollView(), findsOneWidget, reason: label);
    }
    await tester.tap(find.text('启动设置').first);
    await tester.pumpAndSettle();
    final scrollFinder = settingsScrollView();
    expect(scrollFinder, findsOneWidget);
    final scroll = tester.widget<SingleChildScrollView>(scrollFinder);
    final controllerForPage = scroll.controller! as NeoRFSmoothScrollController;
    expect(controllerForPage.position.maxScrollExtent, greaterThan(120));
    final center = tester.getCenter(scrollFinder);
    TestPointer(1, ui.PointerDeviceKind.mouse).hover(center);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: center, scrollDelta: const Offset(0, 120)),
    );
    await tester.pump();
    expect(controllerForPage.offset, 0);
    await tester.pump(const Duration(milliseconds: 60));
    expect(controllerForPage.offset, greaterThan(0));
    expect(controllerForPage.offset, lessThan(120));
    await tester.pumpAndSettle();
    expect(controllerForPage.offset, 120);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });
}
