import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_controller.dart';
import '../app_models.dart';
import '../neorf_release.dart';
import '../neorf_updates.dart';
import '../portable_paths.dart';
import '../src/rust/api/crash.dart' as rust_crash;
import 'neorf_icons.dart';
import 'neorf_side_page.dart';
import 'neorf_widgets.dart';
import 'smooth_scroll_controller.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    required this.section,
    required this.onSectionChanged,
    this.updateController,
  });

  final AppController controller;
  final int section;
  final ValueChanged<int> onSectionChanged;
  final NeoRFUpdateController? updateController;

  @override
  Widget build(BuildContext context) {
    return NeoRFSidePage(
      sidebar: _SettingsSidebar(
        section: section,
        onSectionChanged: onSectionChanged,
      ),
      child: switch (section) {
        0 => LaunchSettingsPanel(controller: controller),
        1 => ToolsPanel(controller: controller),
        _ => AboutPanel(updateController: updateController),
      },
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NeoRFCard(
      padding: const EdgeInsets.fromLTRB(24, 22.67, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: NeoRFColors.textMuted,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _SettingsSidebar extends StatelessWidget {
  const _SettingsSidebar({
    required this.section,
    required this.onSectionChanged,
  });

  final int section;
  final ValueChanged<int> onSectionChanged;

  @override
  Widget build(BuildContext context) {
    const entries = <({String label, String icon})>[
      (label: '启动设置', icon: NeoRFLucideIcons.slidersHorizontal),
      (label: '运行工具', icon: NeoRFLucideIcons.terminal),
      (label: '关于', icon: NeoRFLucideIcons.info),
    ];
    return NeoRFSidebarCard(
      key: const ValueKey('settings-sidebar'),
      groups: [
        NeoRFSidebarGroup(
          label: '启动器',
          items: [
            for (var index = 0; index < entries.length; index++)
              NeoRFSidebarItem(
                label: entries[index].label,
                icon: entries[index].icon,
                selected: section == index,
                onTap: () => onSectionChanged(index),
              ),
          ],
        ),
      ],
    );
  }
}

class LaunchSettingsPanel extends StatefulWidget {
  const LaunchSettingsPanel({super.key, required this.controller});

  final AppController controller;

  @override
  State<LaunchSettingsPanel> createState() => _LaunchSettingsPanelState();
}

class _LaunchSettingsPanelState extends State<LaunchSettingsPanel> {
  late final TextEditingController _root;
  late final TextEditingController _jvmArgs;
  late final TextEditingController _gameArgs;
  late final TextEditingController _ignored;
  late final TextEditingController _javaPath;
  late final TextEditingController _javaVersion;
  late final TextEditingController _javaKind;
  late final TextEditingController _memoryMin;
  late final TextEditingController _memoryMax;
  late final TextEditingController _customUrl;
  late final TextEditingController _mcp;
  late final TextEditingController _concurrency;
  late final TextEditingController _timeout;
  late final TextEditingController _screenWidth;
  late final TextEditingController _screenHeight;
  late String _downloadSource;
  late bool _fullscreen;
  late bool _intelEnabledMac;
  late bool _ignoreLog4j;
  late bool _bypassOffline;
  late bool _detached;
  late bool _autoChinese;
  bool _saving = false;
  String? _error;
  final _scroll = NeoRFSmoothScrollController();

  @override
  void initState() {
    super.initState();
    final settings = widget.controller.settings;
    _root = TextEditingController(text: settings.gameRoot);
    _jvmArgs = TextEditingController(text: settings.jvmArgs);
    _gameArgs = TextEditingController(text: settings.gameArgs);
    _ignored = TextEditingController(text: settings.ignoredRaw);
    _javaPath = TextEditingController(text: settings.javaPath);
    _javaVersion = TextEditingController(text: settings.javaVersion);
    _javaKind = TextEditingController(text: settings.javaKind);
    _memoryMin = TextEditingController(text: settings.memoryMin);
    _memoryMax = TextEditingController(text: settings.memoryMax);
    _customUrl = TextEditingController(text: settings.customUrl);
    _mcp = TextEditingController(text: settings.mcp);
    _concurrency = TextEditingController(
      text: '${settings.downloadConcurrency}',
    );
    _timeout = TextEditingController(text: '${settings.timeoutSeconds}');
    _screenWidth = TextEditingController(text: '${settings.screenWidth}');
    _screenHeight = TextEditingController(text: '${settings.screenHeight}');
    _downloadSource = settings.downloadSource;
    _fullscreen = settings.fullscreen;
    _intelEnabledMac = settings.intelEnabledMac;
    _ignoreLog4j = settings.ignoreLog4j;
    _bypassOffline = settings.bypassOffline;
    _detached = settings.detached;
    _autoChinese = settings.autoChinese;
  }

  @override
  void dispose() {
    for (final controller in [
      _root,
      _jvmArgs,
      _gameArgs,
      _ignored,
      _javaPath,
      _javaVersion,
      _javaKind,
      _memoryMin,
      _memoryMax,
      _customUrl,
      _mcp,
      _concurrency,
      _timeout,
      _screenWidth,
      _screenHeight,
    ]) {
      controller.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _pickJava() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 Java 可执行文件',
      type: FileType.any,
    );
    if (result != null &&
        result.files.isNotEmpty &&
        result.files.single.path != null &&
        mounted) {
      setState(() => _javaPath.text = result.files.single.path!);
    }
  }

  Future<void> _save() async {
    final root = _root.text.trim();
    if (root.isEmpty) {
      setState(() => _error = '游戏目录不能为空');
      return;
    }
    final concurrency = int.tryParse(_concurrency.text.trim());
    final timeout = int.tryParse(_timeout.text.trim());
    final width = int.tryParse(_screenWidth.text.trim());
    final height = int.tryParse(_screenHeight.text.trim());
    if (concurrency == null || concurrency < 1 || concurrency > 64) {
      setState(() => _error = '下载并发数必须是 1 到 64 的整数');
      return;
    }
    if (timeout == null || timeout < 1) {
      setState(() => _error = '下载超时必须是大于等于 1 的整数秒');
      return;
    }
    if (width == null || height == null || width < 0 || height < 0) {
      setState(() => _error = '窗口宽高必须是大于等于 0 的整数，0 表示留空');
      return;
    }
    if (_memoryMin.text.trim().isEmpty || _memoryMax.text.trim().isEmpty) {
      setState(() => _error = '最小内存和最大内存不能为空，例如 1G、2G 或 512M');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final next = widget.controller.settings.copyWith(
        gameRoot: root,
        jvmArgs: _jvmArgs.text,
        gameArgs: _gameArgs.text,
        ignoredRaw: _ignored.text,
        javaPath: _javaPath.text.trim(),
        javaVersion: _javaVersion.text.trim(),
        javaKind: _javaKind.text.trim(),
        memoryMin: _memoryMin.text.trim(),
        memoryMax: _memoryMax.text.trim(),
        customUrl: _customUrl.text.trim(),
        mcp: _mcp.text.trim(),
        downloadConcurrency: concurrency,
        timeoutSeconds: timeout,
        screenWidth: width,
        screenHeight: height,
        downloadSource: _downloadSource,
        fullscreen: _fullscreen,
        intelEnabledMac: _intelEnabledMac,
        ignoreLog4j: _ignoreLog4j,
        bypassOffline: _bypassOffline,
        detached: _detached,
        autoChinese: _autoChinese,
      );
      await widget.controller.updateSettings(next);
      if (mounted) {
        neorfShowMessage(context, '启动设置已保存');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.only(bottom: 92),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error != null) ...[
                  NeoRFNotice(message: _error!, kind: NeoRFNoticeKind.error),
                  const SizedBox(height: 14),
                ],
                _SettingsCard(
                  title: '游戏目录与下载',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _root,
                        readOnly: true,
                        decoration: const InputDecoration(labelText: '游戏根目录'),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            flex: 2,
                            child: NeoRFDropdown<String>(
                              label: '下载源',
                              value:
                                  neorfDownloadSources.containsKey(
                                    _downloadSource,
                                  )
                                  ? _downloadSource
                                  : 'auto',
                              items: [
                                for (final entry
                                    in neorfDownloadSources.entries)
                                  DropdownMenuItem(
                                    value: entry.key,
                                    child: Text(entry.value),
                                  ),
                              ],
                              onChanged: (value) => setState(
                                () => _downloadSource = value ?? 'auto',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _concurrency,
                              decoration: const InputDecoration(
                                labelText: '下载并发',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _timeout,
                              decoration: const InputDecoration(
                                labelText: '超时（秒）',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                _SettingsCard(
                  title: 'Java 与内存',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _javaPath,
                              decoration: const InputDecoration(
                                labelText: 'Java 可执行文件（可选）',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            onPressed: _pickJava,
                            icon: const NeoRFIcon(
                              icon: NeoRFLucideIcons.folderOpen,
                              size: 18,
                            ),
                            label: const Text('浏览'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _javaVersion,
                              decoration: const InputDecoration(
                                labelText: 'Java 版本标识（可选）',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _javaKind,
                              decoration: const InputDecoration(
                                labelText: 'Java 类型（可选）',
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _memoryMin,
                              decoration: const InputDecoration(
                                labelText: '最小内存',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _memoryMax,
                              decoration: const InputDecoration(
                                labelText: '最大内存',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                _SettingsCard(
                  title: '窗口与游戏参数',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: _SettingSwitch(
                          label: '自动设置为中文',
                          value: _autoChinese,
                          onChanged: (value) =>
                              setState(() => _autoChinese = value),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _screenWidth,
                              decoration: const InputDecoration(
                                labelText: '游戏窗口宽',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _screenHeight,
                              decoration: const InputDecoration(
                                labelText: '游戏窗口高',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('全屏启动'),
                              value: _fullscreen,
                              onChanged: (value) =>
                                  setState(() => _fullscreen = value),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _jvmArgs,
                        maxLines: 2,
                        decoration: const InputDecoration(
                          labelText: '额外 JVM 参数',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _gameArgs,
                        maxLines: 2,
                        decoration: const InputDecoration(labelText: '额外游戏参数'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                _SettingsCard(
                  title: '高级启动选项',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _customUrl,
                        decoration: const InputDecoration(
                          labelText: '自定义文件清单 URL（可选）',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _mcp,
                        decoration: const InputDecoration(
                          labelText: 'MCP 映射路径（可选，相对实例目录）',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _ignored,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: '校验忽略路径（每行一个，相对实例目录）',
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 18,
                        runSpacing: 4,
                        children: [
                          _SettingSwitch(
                            label: 'Intel Mac 兼容模式',
                            value: _intelEnabledMac,
                            onChanged: (value) =>
                                setState(() => _intelEnabledMac = value),
                          ),
                          _SettingSwitch(
                            label: '忽略 Log4j 防护',
                            value: _ignoreLog4j,
                            onChanged: (value) =>
                                setState(() => _ignoreLog4j = value),
                          ),
                          _SettingSwitch(
                            label: '离线模式绕过检查',
                            value: _bypassOffline,
                            onChanged: (value) =>
                                setState(() => _bypassOffline = value),
                          ),
                          _SettingSwitch(
                            label: '游戏独立运行',
                            value: _detached,
                            onChanged: (value) =>
                                setState(() => _detached = value),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 14,
          child: Center(
            child: FilledButton.icon(
              key: const ValueKey('settings-save'),
              onPressed: _saving ? null : _save,
              icon: const NeoRFIcon(icon: NeoRFLucideIcons.save, size: 19),
              label: Text(_saving ? '正在保存' : '保存设置'),
            ),
          ),
        ),
      ],
    );
  }
}

class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Switch(value: value, onChanged: onChanged),
        Text(label),
      ],
    );
  }
}

class ToolsPanel extends StatefulWidget {
  const ToolsPanel({super.key, required this.controller});

  final AppController controller;

  @override
  State<ToolsPanel> createState() => _ToolsPanelState();
}

class _ToolsPanelState extends State<ToolsPanel> {
  bool _previewing = false;
  final _scroll = NeoRFSmoothScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _openLogs() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _LogsDialog(controller: widget.controller),
    );
  }

  Future<void> _analyzeLastExit() async {
    final status =
        widget.controller.lastExitStatus ?? widget.controller.processStatus;
    final path = status.logPath;
    if (path == null || path.isEmpty) {
      neorfShowMessage(context, '当前没有可分析的游戏日志', error: true);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _CrashAnalysisDialog(
        logPath: path,
        exitCode: status.exitCode,
        pid: status.pid,
      ),
    );
  }

  Future<void> _previewCommand() async {
    if (_previewing) {
      return;
    }
    setState(() => _previewing = true);
    try {
      final command = await widget.controller.buildCommandPreview();
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('启动命令预览（已脱敏）'),
          content: SizedBox(
            width: 760,
            height: 420,
            child: SingleChildScrollView(
              child: SelectableText(
                command,
                style: const TextStyle(
                  fontFamily: 'Cascadia Mono',
                  fontFamilyFallback: NeoRFFonts.codeFallback,
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: command));
                if (dialogContext.mounted) {
                  neorfShowMessage(dialogContext, '命令行已复制');
                }
              },
              child: const Text('复制'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        neorfShowMessage(context, neorfErrorMessage(error), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _previewing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final status = controller.processStatus;
    final lastExit = controller.lastExitStatus;
    final latestEvent = controller.launchEvents.isEmpty
        ? null
        : controller.launchEvents.last;
    return SingleChildScrollView(
      controller: _scroll,
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SettingsCard(
            title: '游戏进程与日志',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Chip(label: Text(controller.statusLabel)),
                    if (status.pid != null)
                      Chip(label: Text('PID ${status.pid}')),
                    if (status.stage != null)
                      Chip(label: Text('阶段 ${status.stage}')),
                    if (status.exitReason != null)
                      Chip(label: Text('退出原因 ${status.exitReason}')),
                    if (status.exitCode != null)
                      Chip(label: Text('退出码 ${status.exitCode}')),
                    if (status.instanceId != null)
                      Chip(label: Text('实例 ${status.instanceId}')),
                  ],
                ),
                const SizedBox(height: 10),
                if (latestEvent != null)
                  SelectableText(
                    '最近事件：${neorfLaunchEventText(latestEvent)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (status.message != null && status.message!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SelectableText('状态信息：${status.message}'),
                ],
                if (status.logPath != null && status.logPath!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    '日志文件：${status.logPath}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (lastExit != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    '上次退出：${lastExit.exitReason ?? '未知'}，退出码 ${lastExit.exitCode ?? '无'}，日志 ${lastExit.logPath ?? '无'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _openLogs,
                      icon: const NeoRFIcon(
                        icon: NeoRFLucideIcons.scrollText,
                        size: 18,
                      ),
                      label: const Text('查看日志'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _analyzeLastExit,
                      icon: const NeoRFIcon(
                        icon: NeoRFLucideIcons.stethoscope,
                        size: 18,
                      ),
                      label: const Text('分析崩溃'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _previewing ? null : _previewCommand,
                      icon: const NeoRFIcon(
                        icon: NeoRFLucideIcons.codeXml,
                        size: 18,
                      ),
                      label: Text(_previewing ? '正在生成' : '预览启动命令'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LogsDialog extends StatefulWidget {
  const _LogsDialog({required this.controller});

  final AppController controller;

  @override
  State<_LogsDialog> createState() => _LogsDialogState();
}

class _LogsDialogState extends State<_LogsDialog> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.refreshLogs());
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(widget.controller.refreshLogs());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        final text = controller.logs.isEmpty
            ? '当前会话还没有日志。启动游戏后，内核会把 stdout、stderr 和启动日志写入这里。'
            : controller.logs.join('\n');
        final status = controller.lastExitStatus ?? controller.processStatus;
        return AlertDialog(
          title: const Row(
            children: [
              NeoRFIcon(icon: NeoRFLucideIcons.scrollText),
              SizedBox(width: 10),
              Text('游戏日志'),
            ],
          ),
          content: SizedBox(
            width: 880,
            height: 540,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        '${controller.statusLabel}${controller.processStatus.pid == null ? '' : ' · PID ${controller.processStatus.pid}'} · ${controller.logs.length} 行',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (controller.logsLoading)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: NeoRFColors.textPrimary,
                      borderRadius: BorderRadius.circular(NeoRFRadii.control),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        text,
                        style: const TextStyle(
                          fontFamily: 'Cascadia Mono',
                          fontFamilyFallback: NeoRFFonts.codeFallback,
                          fontSize: 12,
                          height: 1.45,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
                if (status.logPath != null && status.logPath!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    '日志文件：${status.logPath}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: controller.logs.isEmpty
                          ? null
                          : () async {
                              await Clipboard.setData(
                                ClipboardData(text: controller.logs.join('\n')),
                              );
                              if (context.mounted) {
                                neorfShowMessage(context, '日志已复制');
                              }
                            },
                      icon: const NeoRFIcon(
                        icon: NeoRFLucideIcons.copy,
                        size: 17,
                      ),
                      label: const Text('复制全部'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(controller.refreshLogs()),
                      icon: const NeoRFIcon(
                        icon: NeoRFLucideIcons.refreshCw,
                        size: 17,
                      ),
                      label: const Text('刷新'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed:
                          status.logPath == null || status.logPath!.isEmpty
                          ? null
                          : () {
                              final path = status.logPath!;
                              showDialog<void>(
                                context: context,
                                builder: (_) => _CrashAnalysisDialog(
                                  logPath: path,
                                  exitCode: status.exitCode,
                                  pid: status.pid,
                                ),
                              );
                            },
                      icon: const NeoRFIcon(
                        icon: NeoRFLucideIcons.stethoscope,
                        size: 17,
                      ),
                      label: const Text('分析崩溃'),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CrashAnalysisDialog extends StatefulWidget {
  const _CrashAnalysisDialog({required this.logPath, this.exitCode, this.pid});

  final String logPath;
  final int? exitCode;
  final int? pid;

  @override
  State<_CrashAnalysisDialog> createState() => _CrashAnalysisDialogState();
}

class _CrashAnalysisDialogState extends State<_CrashAnalysisDialog> {
  rust_crash.NeoRFCrashAnalysis? _analysis;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final analysis = await rust_crash.neorfAnalyzeGameCrash(
        logPath: widget.logPath,
        exitCode: widget.exitCode,
        pid: widget.pid,
      );
      if (mounted) {
        setState(() => _analysis = analysis);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final analysis = _analysis;
    return AlertDialog(
      title: const Row(
        children: [
          NeoRFIcon(icon: NeoRFLucideIcons.stethoscope),
          SizedBox(width: 10),
          Text('崩溃分析'),
        ],
      ),
      content: SizedBox(
        width: 760,
        height: 520,
        child: _loading
            ? const Center(child: NeoRFLoadingLine(label: '正在分析日志、崩溃报告和模组'))
            : _error != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  NeoRFNotice(message: _error!, kind: NeoRFNoticeKind.error),
                  const SizedBox(height: 12),
                  OutlinedButton(onPressed: _load, child: const Text('重试')),
                ],
              )
            : analysis == null
            ? const SizedBox.shrink()
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SelectableText(
                      analysis.summary,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '退出码 ${analysis.exitCode ?? '未知'} · 已检查模组 ${analysis.installedModCount} 个 · 发现 ${analysis.findings.length} 条结论',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    for (final finding in analysis.findings) ...[
                      Container(
                        padding: const EdgeInsets.all(14),
                        margin: const EdgeInsets.only(bottom: 10),
                        decoration: BoxDecoration(
                          color: NeoRFColors.surfaceAlt,
                          borderRadius: BorderRadius.circular(
                            NeoRFRadii.control,
                          ),
                          border: Border.all(color: NeoRFColors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              finding.title,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            const SizedBox(height: 4),
                            Text('${finding.kind} · 置信度 ${finding.confidence}'),
                            const SizedBox(height: 8),
                            SelectableText(finding.detail),
                            if (finding.suggestion.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              SelectableText(
                                '建议：${finding.suggestion}',
                                style: const TextStyle(
                                  color: NeoRFColors.accent,
                                ),
                              ),
                            ],
                            if (finding.evidence.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              for (final evidence in finding.evidence)
                                SelectableText(
                                  '证据：$evidence',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    if (analysis.suspects.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        '可疑模组',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      for (final suspect in analysis.suspects)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: SelectableText(
                            '${suspect.name} ${suspect.version} · ${suspect.fileName} · 置信度 ${suspect.confidence}\n${suspect.reasons.join('；')}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                    ],
                    if (analysis.sources.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        '分析来源',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      for (final source in analysis.sources)
                        SelectableText(
                          '${source.kind} · ${source.path}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                    if (analysis.findings.isEmpty) ...[
                      const SizedBox(height: 12),
                      const NeoRFNotice(
                        message: '内核没有在这个日志及相关崩溃文件中找到明确原因。可以查看原始日志或检查下方分析来源。',
                        kind: NeoRFNoticeKind.info,
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : _load,
          child: const Text('重新分析'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class AboutPanel extends StatefulWidget {
  const AboutPanel({super.key, this.updateController});

  final NeoRFUpdateController? updateController;

  @override
  State<AboutPanel> createState() => _AboutPanelState();
}

class _AboutPanelState extends State<AboutPanel> {
  final _scroll = NeoRFSmoothScrollController();
  late final NeoRFUpdateController _update;
  late final bool _ownsUpdate;

  @override
  void initState() {
    super.initState();
    _ownsUpdate = widget.updateController == null;
    _update =
        widget.updateController ??
        NeoRFUpdateController(
          service: GithubNeoRFUpdateService(
            homeDirectory: NeoRFPortablePaths.resolve().home,
          ),
        );
  }

  @override
  void dispose() {
    if (_ownsUpdate) {
      _update.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _checkForUpdate() async {
    try {
      final available = await _update.check();
      if (!mounted) {
        return;
      }
      final pending = _update.update;
      neorfShowMessage(
        context,
        available && pending != null ? '发现新版本 ${pending.version}' : '当前已是最新版本',
      );
    } catch (error) {
      if (mounted) {
        neorfShowMessage(context, neorfErrorMessage(error), error: true);
      }
    }
  }

  Future<void> _installUpdate() async {
    try {
      await _update.install();
      if (!mounted) {
        return;
      }
      neorfShowMessage(context, '更新已安装，重启 NeoRF 后生效');
    } catch (error) {
      if (mounted) {
        neorfShowMessage(context, neorfErrorMessage(error), error: true);
      }
    }
  }

  Future<void> _openReleases() async {
    try {
      final opened = await launchUrl(
        Uri.parse('$neorfGitHubRepositoryUrl/releases'),
        mode: LaunchMode.externalApplication,
      );
      if (!opened && mounted) {
        neorfShowMessage(context, '无法打开 NeoRF Releases 页面', error: true);
      }
    } catch (error) {
      if (mounted) {
        neorfShowMessage(context, neorfErrorMessage(error), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      controller: _scroll,
      padding: const EdgeInsets.only(bottom: 28),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _SettingsCard(
            title: '关于',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _AboutRow(
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.asset(
                      'assets/logo.png',
                      width: 64,
                      height: 64,
                    ),
                  ),
                  title: 'NeoRF Launcher',
                  detail: '版本 $neorfVersion',
                  trailing: Platform.isMacOS
                      ? OutlinedButton(
                          onPressed: () => unawaited(_openReleases()),
                          child: const Text('获取更新'),
                        )
                      : _UpdateButton(
                          controller: _update,
                          onCheck: _checkForUpdate,
                          onInstall: _installUpdate,
                        ),
                ),
                const SizedBox(height: 24),
                _AboutRow(
                  leading: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: NeoRFColors.surfaceAlt,
                      border: Border.all(color: NeoRFColors.border),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Image.asset('assets/author.png', fit: BoxFit.cover),
                  ),
                  title: '星川羽衣',
                  detail: 'NeoRF 的开发者',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AboutRow extends StatelessWidget {
  const _AboutRow({
    required this.leading,
    required this.title,
    required this.detail,
    this.trailing,
  });

  final Widget leading;
  final String title;
  final String detail;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        leading,
        const SizedBox(width: 20),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: textTheme.titleMedium?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                detail,
                style: textTheme.bodyMedium?.copyWith(
                  color: NeoRFColors.textMuted,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 16), trailing!],
      ],
    );
  }
}

class _UpdateButton extends StatelessWidget {
  const _UpdateButton({
    required this.controller,
    required this.onCheck,
    required this.onInstall,
  });

  final NeoRFUpdateController controller;
  final Future<void> Function() onCheck;
  final Future<void> Function() onInstall;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final state = controller.state;
        if (state == NeoRFUpdateState.checking) {
          return const OutlinedButton(
            key: ValueKey('check-update'),
            onPressed: null,
            child: Text('检查中'),
          );
        }
        if (state == NeoRFUpdateState.downloading) {
          final progress = controller.progress;
          return OutlinedButton(
            key: const ValueKey('check-update'),
            onPressed: null,
            child: Text(
              progress == null ? '正在下载' : '下载 ${(progress * 100).round()}%',
            ),
          );
        }
        if (state == NeoRFUpdateState.available) {
          final version = controller.update?.version ?? '';
          return FilledButton.tonal(
            key: const ValueKey('check-update'),
            onPressed: () => unawaited(onInstall()),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16),
            ),
            child: Text('更新到 $version'),
          );
        }
        if (state == NeoRFUpdateState.ready) {
          return const OutlinedButton(
            key: ValueKey('check-update'),
            onPressed: null,
            child: Text('重启后生效'),
          );
        }
        return OutlinedButton(
          key: const ValueKey('check-update'),
          onPressed: () => unawaited(onCheck()),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: const Text('检查更新'),
        );
      },
    );
  }
}
