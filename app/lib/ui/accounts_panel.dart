import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_controller.dart';
import '../app_models.dart';
import '../src/rust/api/accounts.dart' as rust_accounts;
import '../src/rust/api/types.dart';
import 'neorf_icons.dart';
import 'neorf_widgets.dart';
import 'smooth_scroll_controller.dart';

class AccountsPanel extends StatefulWidget {
  const AccountsPanel({super.key, required this.controller});

  final AppController controller;

  @override
  State<AccountsPanel> createState() => _AccountsPanelState();
}

class _AccountsPanelState extends State<AccountsPanel> {
  final Set<String> _busy = <String>{};
  final _scroll = NeoRFSmoothScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _addAccount() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _AddAccountDialog(controller: widget.controller),
    );
  }

  Future<void> _run(
    NeoRFAccountView account,
    Future<String> Function() action,
  ) async {
    setState(() => _busy.add(account.accountId));
    try {
      final message = await action();
      if (mounted) {
        neorfShowMessage(context, message);
      }
    } catch (error) {
      if (mounted) {
        neorfShowMessage(context, neorfErrorMessage(error), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy.remove(account.accountId));
      }
    }
  }

  Future<void> _refresh(
    NeoRFAccountView account, {
    required bool profileOnly,
  }) async {
    await _run(account, () async {
      final updated = profileOnly
          ? await rust_accounts.neorfAccountRefreshProfile(
              accountJson: account.json,
            )
          : await rust_accounts.neorfAccountRefresh(accountJson: account.json);
      await widget.controller.addOrReplaceAccount(updated);
      return profileOnly ? '账号资料已刷新' : '账号凭据已刷新';
    });
  }

  Future<void> _prepareLaunch(NeoRFAccountView account) async {
    await _run(account, () async {
      final updated = await rust_accounts.neorfAccountPrepareLaunch(
        accountJson: account.json,
      );
      await widget.controller.addOrReplaceAccount(updated);
      return '账号已通过启动前检查并更新';
    });
  }

  Future<void> _validate(NeoRFAccountView account) async {
    await _run(account, () async {
      final valid = await rust_accounts.neorfAuthlibValidate(
        accountJson: account.json,
      );
      return valid ? '第三方账号凭据有效' : '第三方账号凭据无效，请重新登录或尝试刷新';
    });
  }

  Future<void> _signOut(NeoRFAccountView account) async {
    await _run(account, () async {
      final signedOut = await rust_accounts.neorfAuthlibSignout(
        accountJson: account.json,
      );
      return signedOut ? '已请求第三方认证服务器注销会话' : '认证服务器没有确认注销';
    });
  }

  Future<void> _remove(NeoRFAccountView account) async {
    final confirmed = await neorfConfirm(
      context,
      title: '移除账号 ${account.name}',
      message: '这会删除本机保存的账号数据，并清除内核中的账号缓存。第三方账号不会自动向认证服务器注销。',
      confirmLabel: '移除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await widget.controller.removeAccount(account);
    if (mounted) {
      neorfShowMessage(context, '账号已从本机移除');
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Stack(
      children: [
        Positioned.fill(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (controller.accountStorageError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: NeoRFNotice(
                    message: controller.accountStorageError!,
                    kind: NeoRFNoticeKind.error,
                  ),
                ),
              Expanded(
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: const EdgeInsets.only(bottom: 92),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const NeoRFSectionLabel(title: '账号'),
                      controller.accounts.isEmpty
                          ? NeoRFCard(
                              padding: const EdgeInsets.all(12),
                              child: NeoRFEmptyState(
                                icon: NeoRFLucideIcons.userRound,
                                title: '还没有账号',
                                message: '离线、微软或第三方账号均可添加',
                                action: FilledButton.icon(
                                  onPressed: _addAccount,
                                  icon: const NeoRFIcon(
                                    icon: NeoRFLucideIcons.userRoundPlus,
                                    size: 19,
                                  ),
                                  label: const Text('添加账号'),
                                ),
                              ),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final account in controller.accounts) ...[
                                  _AccountCard(
                                    account: account,
                                    selected:
                                        account.accountId ==
                                        controller.settings.selectedAccountId,
                                    busy: _busy.contains(account.accountId),
                                    onSelect: () => unawaited(
                                      controller.selectAccount(
                                        account.accountId,
                                      ),
                                    ),
                                    onDetails: () => showDialog<void>(
                                      context: context,
                                      builder: (_) => _AccountDetailsDialog(
                                        account: account,
                                      ),
                                    ),
                                    onRefresh: account.provider == 'offline'
                                        ? null
                                        : () => unawaited(
                                            _refresh(
                                              account,
                                              profileOnly: false,
                                            ),
                                          ),
                                    onRefreshProfile:
                                        account.provider == 'offline'
                                        ? null
                                        : () => unawaited(
                                            _refresh(
                                              account,
                                              profileOnly: true,
                                            ),
                                          ),
                                    onPrepareLaunch:
                                        account.provider == 'offline'
                                        ? null
                                        : () => unawaited(
                                            _prepareLaunch(account),
                                          ),
                                    onValidate: account.provider == 'authlib'
                                        ? () => unawaited(_validate(account))
                                        : null,
                                    onSignOut: account.provider == 'authlib'
                                        ? () => unawaited(_signOut(account))
                                        : null,
                                    onRemove: () => unawaited(_remove(account)),
                                  ),
                                  const SizedBox(height: 12),
                                ],
                              ],
                            ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 14,
          child: Center(
            child: FilledButton.icon(
              key: const ValueKey('account-add'),
              onPressed: _addAccount,
              icon: const NeoRFIcon(
                icon: NeoRFLucideIcons.userRoundPlus,
                size: 19,
              ),
              label: const Text('添加账号'),
            ),
          ),
        ),
      ],
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.account,
    required this.selected,
    required this.busy,
    required this.onSelect,
    required this.onDetails,
    required this.onRefresh,
    required this.onRefreshProfile,
    required this.onPrepareLaunch,
    required this.onValidate,
    required this.onSignOut,
    required this.onRemove,
  });

  final NeoRFAccountView account;
  final bool selected;
  final bool busy;
  final VoidCallback onSelect;
  final VoidCallback onDetails;
  final VoidCallback? onRefresh;
  final VoidCallback? onRefreshProfile;
  final VoidCallback? onPrepareLaunch;
  final VoidCallback? onValidate;
  final VoidCallback? onSignOut;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return NeoRFCard(
      padding: const EdgeInsets.all(24),
      color: selected ? NeoRFColors.accentSoft : NeoRFColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _Avatar(account: account),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          account.name,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontSize: 18),
                        ),
                        Text(
                          neorfAccountKindLabel(account),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: NeoRFColors.accent,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                        if (account.gamertag != null &&
                            account.gamertag!.isNotEmpty)
                          Text(
                            account.gamertag!,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        if (selected)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const NeoRFIcon(
                                icon: NeoRFLucideIcons.circleCheck,
                                size: 16,
                                color: NeoRFColors.accent,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '当前账号',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: NeoRFColors.accent,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ],
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _AccountStatusLine(account: account),
                  ],
                ),
              ),
              if (busy)
                const Padding(
                  padding: EdgeInsets.only(left: 12),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!selected)
                FilledButton.tonal(
                  onPressed: busy ? null : onSelect,
                  child: const Text('设为当前'),
                ),
              OutlinedButton(
                onPressed: busy ? null : onDetails,
                child: const Text('详细信息'),
              ),
              if (onRefresh != null)
                OutlinedButton(
                  onPressed: busy ? null : onRefresh,
                  child: const Text('刷新凭据'),
                ),
              if (onRefreshProfile != null)
                OutlinedButton(
                  onPressed: busy ? null : onRefreshProfile,
                  child: const Text('刷新资料'),
                ),
              if (onPrepareLaunch != null)
                OutlinedButton(
                  onPressed: busy ? null : onPrepareLaunch,
                  child: const Text('启动前准备'),
                ),
              if (onValidate != null)
                OutlinedButton(
                  onPressed: busy ? null : onValidate,
                  child: const Text('校验凭据'),
                ),
              if (onSignOut != null)
                OutlinedButton(
                  onPressed: busy ? null : onSignOut,
                  child: const Text('注销会话'),
                ),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: NeoRFColors.running,
                ),
                onPressed: busy ? null : onRemove,
                child: const Text('移除账号'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.account});

  final NeoRFAccountView account;

  @override
  Widget build(BuildContext context) {
    final url = _avatarUrl(account);
    if (url == null) {
      return const SizedBox(
        width: 44,
        height: 44,
        child: NeoRFIcon(
          icon: NeoRFLucideIcons.userRound,
          color: NeoRFColors.textMuted,
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(
        url,
        width: 44,
        height: 44,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const SizedBox(width: 44, height: 44),
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : const SizedBox(width: 44, height: 44),
      ),
    );
  }
}

String? _avatarUrl(NeoRFAccountView account) {
  for (final skin in account.skins) {
    if ((skin.state ?? '').toLowerCase() == 'active' &&
        skin.url.trim().isNotEmpty) {
      return skin.url;
    }
  }
  for (final skin in account.skins) {
    if (skin.url.trim().isNotEmpty) {
      return skin.url;
    }
  }
  return null;
}

class _AccountStatusLine extends StatefulWidget {
  const _AccountStatusLine({required this.account});

  final NeoRFAccountView account;

  @override
  State<_AccountStatusLine> createState() => _AccountStatusLineState();
}

class _AccountStatusLineState extends State<_AccountStatusLine> {
  bool? _expired;
  bool? _gamePass;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant _AccountStatusLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account.json != widget.account.json) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      final expired = await rust_accounts.neorfAccountIsExpired(
        accountJson: widget.account.json,
      );
      final gamePass = await rust_accounts.neorfAccountIsGamePass(
        accountJson: widget.account.json,
      );
      if (mounted) {
        setState(() {
          _expired = expired;
          _gamePass = gamePass;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _expired = null;
          _gamePass = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final expiry = widget.account.accessTokenExpiresIn;
    final parts = <String>[
      'UUID ${widget.account.uuid.isEmpty ? '无' : widget.account.uuid}',
      if (widget.account.provider != 'offline')
        _expired == null ? '到期状态未知' : (_expired! ? '登录凭据已过期' : '登录凭据有效'),
      if (_gamePass == true) 'Xbox Game Pass',
      if (widget.account.serverName != null &&
          widget.account.serverName!.isNotEmpty)
        widget.account.serverName!,
      if (expiry != null)
        '到期时间 ${DateTime.fromMillisecondsSinceEpoch(expiry.toInt()).toLocal().toString().substring(0, 16)}',
    ];
    return SelectableText(
      parts.join('  ·  '),
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

class _AccountDetailsDialog extends StatelessWidget {
  const _AccountDetailsDialog({required this.account});

  final NeoRFAccountView account;

  @override
  Widget build(BuildContext context) {
    final expiry = account.accessTokenExpiresIn;
    final rows = <(String, String)>[
      ('账号名称', account.name),
      ('账号类型', neorfAccountKindLabel(account)),
      ('账号标识', account.accountId),
      ('UUID', account.uuid.isEmpty ? '无' : account.uuid),
      ('内核类型', account.kind),
      ('提供方', account.provider),
      ('归属', account.ownership),
      ('Demo 账号', account.demo ? '是' : '否'),
      (
        '在线账号',
        switch (account.online) {
          true => '是',
          false => '否',
          null => '不适用',
        },
      ),
      if (expiry != null)
        (
          '到期时间',
          DateTime.fromMillisecondsSinceEpoch(expiry.toInt())
              .toLocal()
              .toString(),
        ),
      if (account.xuid != null) ('XUID', account.xuid!),
      if (account.gamertag != null) ('Gamertag', account.gamertag!),
      if (account.ageGroup != null) ('年龄组', account.ageGroup!),
      if (account.clientId != null) ('客户端 ID', account.clientId!),
      if (account.serverName != null) ('认证服务器', account.serverName!),
      if (account.serverUrl != null) ('服务器地址', account.serverUrl!),
      if (account.azUserId != null) ('AzAuth 用户 ID', account.azUserId!),
      if (account.azBanned != null)
        ('AzAuth 封禁', account.azBanned! ? '是' : '否'),
      if (account.azVerified != null)
        ('AzAuth 已验证', account.azVerified! ? '是' : '否'),
      if (account.azMoney != null)
        ('AzAuth 余额', account.azMoney!.toStringAsFixed(2)),
      ('装饰数量', '皮肤 ${account.skins.length}，披风 ${account.capes.length}'),
    ];
    return AlertDialog(
      title: Text('账号详情 · ${account.name}'),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final row in rows) ...[
                SelectableText.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${row.$1}：',
                        style: const TextStyle(color: NeoRFColors.textMuted),
                      ),
                      TextSpan(text: row.$2),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              if (account.skins.isNotEmpty) ...[
                const Divider(),
                const SizedBox(height: 8),
                Text('皮肤来源', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 6),
                for (final skin in account.skins)
                  SelectableText(
                    '${skin.alias ?? skin.id ?? '皮肤'} · ${skin.state ?? '未知状态'} · ${skin.url}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
              if (account.capes.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('披风来源', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 6),
                for (final cape in account.capes)
                  SelectableText(
                    '${cape.alias ?? cape.id ?? '披风'} · ${cape.state ?? '未知状态'} · ${cape.url}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
              const SizedBox(height: 12),
              const Text(
                '访问令牌、刷新令牌和账号 JSON 不会在此处显示。',
                style: TextStyle(color: NeoRFColors.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _AddAccountDialog extends StatefulWidget {
  const _AddAccountDialog({required this.controller});

  final AppController controller;

  @override
  State<_AddAccountDialog> createState() => _AddAccountDialogState();
}

class _AddAccountDialogState extends State<_AddAccountDialog> {
  int _mode = 0;

  Future<void> _accept(NeoRFAccountView account) async {
    if (mounted) {
      Navigator.pop(context);
    }
    await widget.controller.addOrReplaceAccount(account);
  }

  @override
  Widget build(BuildContext context) {
    final modes = <String>['离线', '微软设备码', '微软浏览器', '第三方登录', '导入 JSON'];
    return AlertDialog(
      title: const Row(
        children: [
          NeoRFIcon(icon: NeoRFLucideIcons.userRoundPlus),
          SizedBox(width: 10),
          Text('添加账号'),
        ],
      ),
      content: SizedBox(
        width: 620,
        height: 500,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var index = 0; index < modes.length; index++)
                  ChoiceChip(
                    label: Text(modes[index]),
                    selected: _mode == index,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _mode = index),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            const Divider(height: 1),
            const SizedBox(height: 14),
            Expanded(
              child: switch (_mode) {
                0 => _OfflineLogin(onDone: _accept),
                1 => _DeviceCodeLogin(onDone: _accept),
                2 => _BrowserLogin(onDone: _accept),
                3 => _AuthlibLogin(onDone: _accept),
                _ => _ImportAccount(onDone: _accept),
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

class _OfflineLogin extends StatefulWidget {
  const _OfflineLogin({required this.onDone});

  final Future<void> Function(NeoRFAccountView account) onDone;

  @override
  State<_OfflineLogin> createState() => _OfflineLoginState();
}

class _OfflineLoginState extends State<_OfflineLogin> {
  final _username = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = await rust_accounts.neorfOfflineAccount(
        username: _username.text.trim(),
      );
      await widget.onDone(account);
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NeoRFNotice(
            message: '离线账号只能用于支持离线模式的服务器。用户名需为 3 到 16 位 ASCII 字母、数字或下划线。',
            kind: NeoRFNoticeKind.info,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _username,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: '用户名'),
            onSubmitted: (_) => unawaited(_create()),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            NeoRFNotice(message: _error!, kind: NeoRFNoticeKind.error),
          ],
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _busy ? null : _create,
              child: Text(_busy ? '正在创建' : '创建离线账号'),
            ),
          ),
        ],
      ),
    );
  }
}

class _DeviceCodeLogin extends StatefulWidget {
  const _DeviceCodeLogin({required this.onDone});

  final Future<void> Function(NeoRFAccountView account) onDone;

  @override
  State<_DeviceCodeLogin> createState() => _DeviceCodeLoginState();
}

class _DeviceCodeLoginState extends State<_DeviceCodeLogin> {
  rust_accounts.NeoRFDeviceCodeHandle? _handle;
  bool _busy = false;
  bool _waiting = false;
  String? _error;

  Future<void> _begin() async {
    setState(() {
      _busy = true;
      _error = null;
      _handle = null;
    });
    try {
      final handle = await rust_accounts.neorfMicrosoftBeginLogin();
      if (mounted) {
        setState(() => _handle = handle);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _open(Uri uri) async {
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      setState(() => _error = '无法打开浏览器，请复制链接后手动打开');
    }
  }

  Future<void> _complete() async {
    final handle = _handle;
    if (handle == null) {
      return;
    }
    setState(() {
      _waiting = true;
      _error = null;
    });
    try {
      final account = await rust_accounts.neorfMicrosoftCompleteLogin(
        codeJson: handle.codeJson,
      );
      await widget.onDone(account);
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _waiting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final handle = _handle;
    final info = handle?.info;
    final link = info == null
        ? ''
        : (info.verificationUriComplete.isNotEmpty
              ? info.verificationUriComplete
              : info.verificationUri);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NeoRFNotice(
            message: '先获取代码并在浏览器中完成微软授权，再点击等待登录。等待期间窗口可以继续操作，但此流程本身无法通过内核取消。',
            kind: NeoRFNoticeKind.info,
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: _busy || _waiting ? null : _begin,
              icon: const NeoRFIcon(icon: NeoRFLucideIcons.keyRound, size: 19),
              label: Text(_busy ? '正在获取代码' : '获取登录代码'),
            ),
          ),
          if (info != null) ...[
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: NeoRFColors.surfaceAlt,
                borderRadius: BorderRadius.circular(NeoRFRadii.control),
                border: Border.all(color: NeoRFColors.border),
              ),
              child: Column(
                children: [
                  SelectableText(
                    info.userCode,
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '代码有效期约 ${info.expiresIn} 秒',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 14),
                  SelectableText(
                    link,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: info.userCode),
                          );
                          if (context.mounted) {
                            neorfShowMessage(context, '登录代码已复制');
                          }
                        },
                        icon: const NeoRFIcon(
                          icon: NeoRFLucideIcons.copy,
                          size: 17,
                        ),
                        label: const Text('复制代码'),
                      ),
                      OutlinedButton.icon(
                        onPressed: link.isEmpty
                            ? null
                            : () => unawaited(_open(Uri.parse(link))),
                        icon: const NeoRFIcon(
                          icon: NeoRFLucideIcons.externalLink,
                          size: 17,
                        ),
                        label: const Text('打开登录页面'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _waiting || _busy ? null : _complete,
                icon: _waiting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const NeoRFIcon(
                        icon: NeoRFLucideIcons.badgeCheck,
                        size: 19,
                      ),
                label: Text(_waiting ? '正在等待微软确认' : '完成授权并等待登录'),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 14),
            NeoRFNotice(message: _error!, kind: NeoRFNoticeKind.error),
          ],
        ],
      ),
    );
  }
}

class _BrowserLogin extends StatefulWidget {
  const _BrowserLogin({required this.onDone});

  final Future<void> Function(NeoRFAccountView account) onDone;

  @override
  State<_BrowserLogin> createState() => _BrowserLoginState();
}

class _BrowserLoginState extends State<_BrowserLogin> {
  final _clientId = TextEditingController();
  final _redirectUri = TextEditingController();
  final _redirectUrl = TextEditingController();
  rust_accounts.NeoRFAuthorizeRequestView? _request;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _clientId.dispose();
    _redirectUri.dispose();
    _redirectUrl.dispose();
    super.dispose();
  }

  Future<void> _begin() async {
    setState(() {
      _busy = true;
      _error = null;
      _request = null;
    });
    try {
      final request = await rust_accounts.neorfMicrosoftAuthorizeRequest(
        clientId: _clientId.text.trim().isEmpty ? null : _clientId.text.trim(),
        redirectUri: _redirectUri.text.trim().isEmpty
            ? null
            : _redirectUri.text.trim(),
      );
      if (mounted) {
        setState(() => _request = request);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _complete() async {
    final request = _request;
    if (request == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = await rust_accounts.neorfMicrosoftLoginWithRedirect(
        clientId: _clientId.text.trim().isEmpty ? null : _clientId.text.trim(),
        request: request,
        redirectUrl: _redirectUrl.text.trim(),
      );
      await widget.onDone(account);
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NeoRFNotice(
            message: '浏览器 PKCE 流程需要手动把授权后的完整回调地址粘贴回来。重定向 URI 必须已在 Azure 应用中注册。',
            kind: NeoRFNoticeKind.info,
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _clientId,
                  decoration: const InputDecoration(labelText: '客户端 ID（可选）'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _redirectUri,
                  decoration: const InputDecoration(labelText: '重定向 URI（可选）'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: _busy ? null : _begin,
              child: Text(_busy && request == null ? '正在生成' : '生成授权链接'),
            ),
          ),
          if (request != null) ...[
            const SizedBox(height: 16),
            SelectableText(
              request.url,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => launchUrl(
                    Uri.parse(request.url),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const NeoRFIcon(
                    icon: NeoRFLucideIcons.externalLink,
                    size: 17,
                  ),
                  label: const Text('打开授权页面'),
                ),
                OutlinedButton.icon(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: request.url)),
                  icon: const NeoRFIcon(icon: NeoRFLucideIcons.copy, size: 17),
                  label: const Text('复制授权链接'),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _redirectUrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '回调地址',
                hintText: '粘贴浏览器跳转后的完整 URL',
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _busy ? null : _complete,
                child: Text(_busy ? '正在完成登录' : '完成登录'),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 14),
            NeoRFNotice(message: _error!, kind: NeoRFNoticeKind.error),
          ],
        ],
      ),
    );
  }
}

class _AuthlibLogin extends StatefulWidget {
  const _AuthlibLogin({required this.onDone});

  final Future<void> Function(NeoRFAccountView account) onDone;

  @override
  State<_AuthlibLogin> createState() => _AuthlibLoginState();
}

class _AuthlibLoginState extends State<_AuthlibLogin> {
  final _server = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  NeoRFAuthServerView? _serverInfo;
  rust_accounts.NeoRFAuthlibLoginView_SelectProfile? _selection;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _server.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _discover() async {
    setState(() {
      _busy = true;
      _error = null;
      _serverInfo = null;
    });
    try {
      final server = await rust_accounts.neorfAuthlibDiscoverServer(
        input: _server.text.trim(),
      );
      if (mounted) {
        setState(() => _serverInfo = server);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _login() async {
    setState(() {
      _busy = true;
      _error = null;
      _selection = null;
    });
    try {
      final result = await rust_accounts.neorfAuthlibLogin(
        serverUrl: _server.text.trim(),
        username: _username.text.trim(),
        password: _password.text,
      );
      _password.clear();
      if (result is rust_accounts.NeoRFAuthlibLoginView_LoggedIn) {
        await widget.onDone(result.account);
      } else if (result is rust_accounts.NeoRFAuthlibLoginView_SelectProfile &&
          mounted) {
        setState(() => _selection = result);
      }
    } catch (error) {
      if (mounted) {
        _password.clear();
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _selectProfile(String selectionId, String profileId) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = await rust_accounts.neorfAuthlibSelectProfile(
        selectionId: selectionId,
        profileId: profileId,
      );
      await widget.onDone(account);
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final serverInfo = _serverInfo;
    final selection = _selection;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NeoRFNotice(
            message: '支持 Yggdrasil、Authlib-Injector 兼容认证服务器。密码只传给本次登录调用，不会保存在界面或应用存储中。',
            kind: NeoRFNoticeKind.info,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _server,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: '认证服务器地址',
              hintText: '例如 https://littleskin.cn/api/yggdrasil',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _discover,
                  child: Text(_busy ? '正在连接' : '检测服务器'),
                ),
              ),
            ],
          ),
          if (serverInfo != null) ...[
            const SizedBox(height: 10),
            NeoRFNotice(
              message:
                  '${serverInfo.serverName}\nAPI ${serverInfo.apiRoot}${serverInfo.homepage == null ? '' : '\n主页 ${serverInfo.homepage}'}',
              kind: NeoRFNoticeKind.success,
            ),
          ],
          const SizedBox(height: 14),
          TextField(
            controller: _username,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: '用户名或邮箱'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _password,
            enabled: !_busy,
            obscureText: true,
            decoration: const InputDecoration(labelText: '密码'),
            onSubmitted: (_) => unawaited(_login()),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _busy ? null : _login,
              child: Text(_busy ? '正在登录' : '登录第三方账号'),
            ),
          ),
          if (selection != null) ...[
            const SizedBox(height: 14),
            const Divider(),
            const SizedBox(height: 8),
            Text('选择游戏角色', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            for (final profile in selection.profiles)
              ListTile(
                dense: true,
                title: Text(profile.name),
                subtitle: Text(profile.id),
                trailing: FilledButton(
                  onPressed: _busy
                      ? null
                      : () => unawaited(
                          _selectProfile(selection.selectionId, profile.id),
                        ),
                  child: const Text('使用'),
                ),
              ),
            const Text(
              '角色选择会话保存在内核内存中，约 10 分钟后过期。',
              style: TextStyle(color: NeoRFColors.textMuted, fontSize: 12),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 14),
            NeoRFNotice(message: _error!, kind: NeoRFNoticeKind.error),
          ],
        ],
      ),
    );
  }
}

class _ImportAccount extends StatefulWidget {
  const _ImportAccount({required this.onDone});

  final Future<void> Function(NeoRFAccountView account) onDone;

  @override
  State<_ImportAccount> createState() => _ImportAccountState();
}

class _ImportAccountState extends State<_ImportAccount> {
  final _json = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _json.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = await rust_accounts.neorfAccountFromJson(
        json: _json.text.trim(),
      );
      _json.clear();
      await widget.onDone(account);
    } catch (error) {
      if (mounted) {
        setState(() => _error = neorfErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NeoRFNotice(
            message: '粘贴 NeoRF 内核格式的账号 JSON。内容包含登录令牌，导入后会由系统凭据保护机制加密保存；不要粘贴到聊天或公开位置。',
            kind: NeoRFNoticeKind.warning,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _json,
            enabled: !_busy,
            maxLines: 9,
            decoration: const InputDecoration(
              labelText: '账号 JSON',
              alignLabelWithHint: true,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            NeoRFNotice(message: _error!, kind: NeoRFNoticeKind.error),
          ],
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _busy ? null : _import,
              child: Text(_busy ? '正在解析' : '导入账号'),
            ),
          ),
        ],
      ),
    );
  }
}
