import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/send_feedback.dart';
import '../core/theme.dart';
import '../widgets/settings_tiles.dart';
import 'permission_page.dart';

/// 设置 → 通知：提示音、震动、铃声、后台通知都收在这一页
class NotificationPage extends StatefulWidget {
  final AppState app;
  const NotificationPage({super.key, required this.app});

  @override
  State<NotificationPage> createState() => _NotificationPageState();
}

class _NotificationPageState extends State<NotificationPage> {
  bool _vibrate = true;

  @override
  void initState() {
    super.initState();
    NativeBridge.getMessageVibrate().then((v) {
      if (mounted) setState(() => _vibrate = v);
    });
  }

  @override
  void dispose() {
    // 退页面就闭嘴：试听中的提示音、铃声都不能跟着跑到别的界面去响
    SendFeedback.stopPreview();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('通知')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          const SizedBox(height: 8),
          SettingsGroup(
            children: [
              SettingsTile(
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
                onTap: () => _pickSound(
                  title: '发送提示音',
                  items: SendFeedback.sounds,
                  current: SendFeedback.sound,
                  onPick: (id) async {
                    await SendFeedback.setSound(id);
                    await SendFeedback.preview(id);
                  },
                  offLabel: '不要提示音',
                  onOff: () async => SendFeedback.setEnabled(false),
                ),
              ),
              SettingsTile(
                icon: Icons.vibration_rounded,
                title: '新消息震动',
                subtitle: _vibrate ? '来消息时震两下' : '已关闭，只响不震',
                trailing: Switch(
                  value: _vibrate,
                  activeThumbColor: kBrandInk,
                  activeTrackColor: kBrand,
                  onChanged: (v) async {
                    setState(() => _vibrate = v);
                    await NativeBridge.setMessageVibrate(v);
                  },
                ),
              ),
              SettingsTile(
                icon: Icons.notifications_none_rounded,
                title: '新消息提示音',
                subtitle: '${SendFeedback.incomingLabel} · 别人发来消息时的铃声',
                onTap: () => _pickSound(
                  title: '新消息提示音',
                  items: SendFeedback.incomingSounds,
                  current: SendFeedback.incoming,
                  onPick: (id) async {
                    await SendFeedback.setIncoming(id);
                    await SendFeedback.previewIncoming(id);
                  },
                ),
              ),
              SettingsTile(
                icon: Icons.phone_in_talk_outlined,
                title: '来电铃声',
                subtitle: '${SendFeedback.callLabel} · 有人打语音电话时的铃声',
                onTap: () => _pickSound(
                  title: '来电铃声',
                  items: SendFeedback.callSounds,
                  current: SendFeedback.callRing,
                  onPick: (id) async {
                    await SendFeedback.setCallRing(id);
                    await SendFeedback.previewCall(id);
                  },
                ),
              ),
              SettingsTile(
                icon: Icons.notifications_active_outlined,
                title: '后台消息与通知',
                subtitle: '锁屏、切后台后仍能收到',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => PermissionPage(app: widget.app),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 12, 26, 0),
            child: Text(
              '铃声、提示音都在本机播放，选哪个点一下就能试听。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: Yx.dim(context).withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 一个通用的音色选择器：点哪个当场响一下，选中即生效
  Future<void> _pickSound({
    required String title,
    required List<dynamic> items,
    required String current,
    required Future<void> Function(String id) onPick,
    String? offLabel,
    Future<void> Function()? onOff,
  }) async {
    // 弹层里的选中态自己记：current 是打开那一刻的快照，
    // 只靠外层 setState 是刷不动弹层的，圆点会一直停在上一次的选择上
    var selected = current;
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
                          title,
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
                  for (final s in items)
                    InkWell(
                      onTap: () async {
                        setSheet(() => selected = s.id as String);
                        await onPick(s.id as String);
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
                              selected == s.id
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 20,
                              color: selected == s.id
                                  ? const Color(0xFF4C8B2B)
                                  : Yx.dim(context),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                s.label as String,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: Yx.fg(context),
                                ),
                              ),
                            ),
                            if (selected == s.id)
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
                  if (offLabel != null) ...[
                    const SizedBox(height: 4),
                    Divider(height: 1, color: Yx.line(context)),
                    InkWell(
                      onTap: () async {
                        setSheet(() => selected = '');
                        await onOff?.call();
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
                            Icon(
                              Icons.volume_off_outlined,
                              size: 20,
                              color: Yx.dim(context),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              offLabel,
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
                ],
              ),
            ),
          ),
        );
      },
    );
    // 弹层一关也收声，不然选完铃声它还会自己响到底
    await SendFeedback.stopPreview();
  }
}