import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/send_feedback.dart';
import '../core/build_info.dart';
import '../core/update_service.dart';
import '../core/theme.dart';
import '../widgets/link_status.dart';
import '../widgets/update_dialog.dart';
import '../widgets/user_avatar.dart';
import 'permission_page.dart';
import 'password_page.dart';
import 'profile_edit_page.dart';
import '../widgets/yx_toast.dart';

class SettingsPage extends StatefulWidget {
  final AppState app;
  const SettingsPage({super.key, required this.app});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppState get app => widget.app;


  /// 连点七次版本号才出现，平时用户看不到地址入口

  bool _msgVibrate = true;

  @override
  void initState() {
    super.initState();
    NativeBridge.getMessageVibrate().then((v) {
      if (mounted) setState(() => _msgVibrate = v);
    });
  }

  UpdateInfo? _updInfo;
  _UpdState _upd = _UpdState.idle;

  Future<void> _checkUpdate() async {
    if (_upd == _UpdState.checking) return;
    setState(() => _upd = _UpdState.checking);
    UpdateInfo? info;
    var failed = false;
    try {
      info = await UpdateService.check();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      if (failed) {
        _upd = _UpdState.failed;
      } else if (info == null) {
        _upd = _UpdState.latest;
        _updInfo = null;
      } else {
        _upd = _UpdState.found;
        _updInfo = info;
      }
    });
  }

  /// 发现新版本时点这一行才打开详情，没发现就再查一次
  void _onTapUpdate() {
    if (_upd == _UpdState.checking) return;
    if (_upd == _UpdState.found && _updInfo != null) {
      showUpdateDialog(context, _updInfo!, manual: true);
      return;
    }
    _checkUpdate();
  }

  String get _updateSubtitle {
    switch (_upd) {
      case _UpdState.checking:
        return '正在检查…';
      case _UpdState.latest:
        return '已是最新版本 · $buildVersionText';
      case _UpdState.found:
        return '发现新版本 ${_updInfo?.version ?? ''}，点这里更新';
      case _UpdState.failed:
        return '检查失败，点一下重试';
      default:
        return buildVersionText;
    }
  }

  Color _updateSubtitleColor(BuildContext c) {
    switch (_upd) {
      case _UpdState.found:
        return Yx.accent(c);
      case _UpdState.failed:
        return const Color(0xFFFF5A52);
      default:
        return Yx.dim(c);
    }
  }

  Widget? _updateTrailing(BuildContext c) {
    switch (_upd) {
      case _UpdState.checking:
        return const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case _UpdState.found:
        // 有更新：绿色下载箭头 + 呼吸点，一眼能看见
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PulseDot(color: kBrand, size: 7),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_circle_down_rounded, size: 21, color: kBrand),
          ],
        );
      case _UpdState.latest:
        return Icon(Icons.check_circle_rounded, size: 20, color: Yx.dim(c));
      case _UpdState.failed:
        return const Icon(Icons.error_outline_rounded, size: 20, color: Color(0xFFFF5A52));
      default:
        return null;
    }
  }


  String get _themeLabel {
    switch (app.themeMode) {
      case ThemeMode.light:
        return '浅色';
      case ThemeMode.dark:
        return '深色';
      default:
        return '跟随系统';
    }
  }

  Future<void> _pickTheme() async {
    final v = await showModalBottomSheet<ThemeMode>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Yx.card(ctx),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 20),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final m in [ThemeMode.system, ThemeMode.light, ThemeMode.dark])
                ListTile(
                  title: Text(
                    m == ThemeMode.system ? '跟随系统' : (m == ThemeMode.light ? '浅色' : '深色'),
                    style: const TextStyle(fontSize: 15),
                  ),
                  trailing: app.themeMode == m
                      ? Icon(Icons.check_rounded, color: Yx.accent(context), size: 20)
                      : null,
                  onTap: () => Navigator.pop(ctx, m),
                ),
            ],
          ),
        ),
      ),
    );
    if (v != null) await app.setThemeMode(v);
  }

  @override
  Widget build(BuildContext context) {
    final me = app.me;
    return Scaffold(
      appBar: AppBar(title: const Text('我')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          const SizedBox(height: 18),
          Center(
            child: GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => ProfileEditPage(app: app)),
              ),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [kBrand, kBrand.withValues(alpha: 0.15)],
                  ),
                ),
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Yx.dark(context) ? kNight : Colors.white,
                  ),
                  child: UserAvatar(
                    name: me?.nickname ?? '',
                    id: me?.id ?? 0,
                    size: 86,
                    avatar: me?.avatar ?? '',
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Center(
            child: Text(
              me?.nickname ?? '',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: Yx.fg(context),
                letterSpacing: 0.2,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Center(
            child: Text(
              '@${me?.username ?? ''}',
              style: TextStyle(fontSize: 13, color: Yx.dim(context)),
            ),
          ),
          const SizedBox(height: 22),
          _group(context, [
            _tile(context,
                icon: Icons.edit_outlined,
                title: '编辑资料',
                subtitle: '头像、昵称、用户名',
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => ProfileEditPage(app: app)),
                    )),
            _tile(context,
                icon: Icons.lock_outline_rounded,
                title: '修改密码',
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => PasswordPage(app: app)),
                    )),
            _tile(context,
                icon: Icons.cleaning_services_outlined,
                title: '清理图片视频缓存',
                subtitle: '本机只缓存这些，聊天文字都在云端',
                onTap: () => _clearCache(context)),
          ]),
          const SizedBox(height: 14),
          _group(context, [
            _tile(context,
                icon: Yx.dark(context) ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                title: '外观',
                subtitle: _themeLabel,
                onTap: _pickTheme),
            _tile(context,
                icon: Icons.volume_up_outlined,
                title: '发送提示音',
                subtitle: SendFeedback.enabled
                    ? '${SendFeedback.soundLabel} · 点一下换音色'
                    : '已关闭，点一下可以打开',
                trailing: Switch(
                  value: SendFeedback.enabled,
                  activeThumbColor: kBrandInk,
                  activeTrackColor: kBrand,
                  onChanged: (v) async {
                    await SendFeedback.setEnabled(v);
                    setState(() {});
                    if (v) SendFeedback.play();
                  },
                ),
                onTap: () => _pickSentSound(context)),
            _tile(context,
                icon: Icons.vibration_rounded,
                title: '新消息震动',
                subtitle: _msgVibrate ? '来消息时震两下' : '已关闭，只响不震',
                trailing: Switch(
                  value: _msgVibrate,
                  activeThumbColor: kBrandInk,
                  activeTrackColor: kBrand,
                  onChanged: (v) async {
                    setState(() => _msgVibrate = v);
                    await NativeBridge.setMessageVibrate(v);
                  },
                )),
            _tile(context,
                icon: Icons.notifications_none_rounded,
                title: '新消息提示音',
                subtitle: '${SendFeedback.incomingLabel} · 别人发来消息时的铃声',
                onTap: () => _pickIncomingSound(context)),
            _tile(context,
                icon: Icons.phone_in_talk_outlined,
                title: '来电铃声',
                subtitle: '${SendFeedback.callLabel} · 有人打语音电话时的铃声',
                onTap: () => _pickCallSound(context)),
            _tile(context,
                icon: Icons.notifications_active_outlined,
                title: '后台消息与通知',
                subtitle: '锁屏、切后台后仍能收到',
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => PermissionPage(app: app)),
                    )),
            _tile(context,
                icon: Icons.system_update_alt_rounded,
                title: '检查更新',
                subtitle: _updateSubtitle,
                subtitleColor: _updateSubtitleColor(context),
                trailing: _updateTrailing(context),
                onTap: _onTapUpdate),
          ]),
          const SizedBox(height: 14),
          _group(context, [
            _tile(context,
                icon: Icons.logout_rounded,
                title: '退出登录',
                danger: true,
                showChevron: false,
                onTap: () => _confirmLogout(context)),
          ]),
          const SizedBox(height: 20),
          GestureDetector(
            onTap: null,
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinkStatus.dotOnly(context, app.linkState, size: 5.5),
                  Flexible(
                    child: Text(
                      '萤讯 $buildVersionText',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Yx.dim(context).withValues(alpha: 0.8),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _group(BuildContext c, List<Widget> rows) {
    final children = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0) {
        children.add(Divider(height: 0.7, thickness: 0.7, indent: 60, color: Yx.line(c)));
      }
      children.add(rows[i]);
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Yx.card(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Yx.line(c), width: 0.7),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }

  Widget _tile(
    BuildContext c, {
    required IconData icon,
    required String title,
    String? subtitle,
    Color? subtitleColor,
    Widget? trailing,
    VoidCallback? onTap,
    bool danger = false,
    bool showChevron = true,
  }) {
    final accent = danger ? const Color(0xFFE5544B) : Yx.accent(c);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: danger ? 0.12 : 0.14),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 18, color: accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: danger ? accent : Yx.fg(c),
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: subtitleColor ?? Yx.dim(c)),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null)
              trailing
            else if (showChevron && onTap != null)
              Icon(Icons.chevron_right_rounded, size: 20, color: Yx.dim(c).withValues(alpha: 0.55)),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }

  /// 选发送提示音：点哪个当场响一下，选中即生效
  Future<void> _pickSentSound(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (c) {
        return SafeArea(
          child: Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: Yx.card(context),
              borderRadius: BorderRadius.circular(20),
            ),
            child: StatefulBuilder(
              builder: (c2, setSheet) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                    child: Row(
                      children: [
                        Text(
                          '发送提示音',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Yx.fg(context),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '点一下试听',
                          style: TextStyle(fontSize: 12, color: Yx.dim(context)),
                        ),
                      ],
                    ),
                  ),
                  for (final s in SendFeedback.sounds)
                    InkWell(
                      onTap: () async {
                        await SendFeedback.setSound(s.id);
                        await SendFeedback.preview(s.id);
                        setSheet(() {});
                        if (mounted) setState(() {});
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              SendFeedback.sound == s.id
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 20,
                              color: SendFeedback.sound == s.id
                                  ? const Color(0xFF4C8B2B)
                                  : Yx.dim(context),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                s.label,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: Yx.fg(context),
                                ),
                              ),
                            ),
                            if (SendFeedback.sound == s.id)
                              Text(
                                '正在用',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Yx.dim(context),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 4),
                  Divider(height: 1, color: Yx.line(context)),
                  InkWell(
                    onTap: () async {
                      await SendFeedback.setEnabled(false);
                      if (mounted) setState(() {});
                      if (c.mounted) Navigator.pop(c);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 15,
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.volume_off_outlined,
                              size: 20, color: Yx.dim(context)),
                          const SizedBox(width: 12),
                          Text(
                            '不要提示音',
                            style: TextStyle(
                              fontSize: 15,
                              color: Yx.dim(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 选新消息提示音：同样点了就试听，选完立刻生效
  Future<void> _pickIncomingSound(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (c) {
        return SafeArea(
          child: Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: Yx.card(context),
              borderRadius: BorderRadius.circular(20),
            ),
            child: StatefulBuilder(
              builder: (c2, setSheet) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                    child: Row(
                      children: [
                        Text(
                          '新消息提示音',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Yx.fg(context),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '点一下试听',
                          style: TextStyle(fontSize: 12, color: Yx.dim(context)),
                        ),
                      ],
                    ),
                  ),
                  for (final s in SendFeedback.incomingSounds)
                    InkWell(
                      onTap: () async {
                        await SendFeedback.setIncoming(s.id);
                        await SendFeedback.previewIncoming(s.id);
                        setSheet(() {});
                        if (mounted) setState(() {});
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              SendFeedback.incoming == s.id
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 20,
                              color: SendFeedback.incoming == s.id
                                  ? const Color(0xFF4C8B2B)
                                  : Yx.dim(context),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                s.label,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: Yx.fg(context),
                                ),
                              ),
                            ),
                            if (SendFeedback.incoming == s.id)
                              Text(
                                '正在用',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Yx.dim(context),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 选来电铃声：点了试听，选中即生效
  Future<void> _pickCallSound(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (c) {
        return SafeArea(
          child: Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: Yx.card(context),
              borderRadius: BorderRadius.circular(20),
            ),
            child: StatefulBuilder(
              builder: (c2, setSheet) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                    child: Row(
                      children: [
                        Text(
                          '来电铃声',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Yx.fg(context),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '点一下试听',
                          style: TextStyle(fontSize: 12, color: Yx.dim(context)),
                        ),
                      ],
                    ),
                  ),
                  for (final s in SendFeedback.callSounds)
                    InkWell(
                      onTap: () async {
                        await SendFeedback.setCallRing(s.id);
                        await SendFeedback.previewCall(s.id);
                        setSheet(() {});
                        if (mounted) setState(() {});
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              SendFeedback.callRing == s.id
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 20,
                              color: SendFeedback.callRing == s.id
                                  ? const Color(0xFF4C8B2B)
                                  : Yx.dim(context),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                s.label,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: Yx.fg(context),
                                ),
                              ),
                            ),
                            if (SendFeedback.callRing == s.id)
                              Text(
                                '正在用',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Yx.dim(context),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 清缓存（不动登录）
  Future<void> _clearCache(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理图片视频缓存'),
        content: const Text('聊天文字只存在云端，本机不留，所以清理不会丢任何记录。'
            '这里清的是已经下载到手机的图片、视频、语音文件和头像，'
            '清完再打开会从云端重新取。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final freed = await app.clearLocalCache();
    if (!context.mounted) return;
    yxToast(context, '已清理 ${_sizeText(freed)}');
  }

  String _sizeText(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  /// 退出登录：可以选择连本地缓存一起清
  void _confirmLogout(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Yx.card(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('退出登录',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('这台手机记住的账号不会丢，点头像就能回来',
                  style: TextStyle(fontSize: 12.5, color: Yx.dim(context))),
              const SizedBox(height: 14),
              _tile(context,
                  icon: Icons.switch_account_rounded,
                  title: '切换账号',
                  subtitle: '保留这台手机上的登录状态，换个账号用',
                  showChevron: true,
                  onTap: () {
                    Navigator.pop(ctx);
                    app.switchAccount();
                  }),
              _tile(context,
                  icon: Icons.logout_rounded,
                  title: '退出登录',
                  subtitle: '账号还记在这台手机上，下次点一下补密码就能进',
                  showChevron: true,
                  onTap: () {
                    Navigator.pop(ctx);
                    app.logout();
                  }),
              _tile(context,
                  icon: Icons.delete_sweep_outlined,
                  title: '清除本地缓存并退出',
                  subtitle: '聊天记录、图片、视频、文件、头像全部删除',
                  danger: true,
                  showChevron: true,
                  onTap: () async {
                    Navigator.pop(ctx);
                    final freed = await app.clearLocalCache(includeLogin: true);
                    if (!context.mounted) return;
                    yxToast(context, '已清除 ${_sizeText(freed)}，账号已退出');
                  }),
            ],
          ),
        ),
      ),
    );
  }
}

/// 检查更新这一行自己的四种状态
enum _UpdState { idle, checking, latest, found, failed }
