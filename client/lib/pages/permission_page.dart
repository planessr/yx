import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';

/// 后台收消息的权限引导页。
/// 安卓的后台保活不是一个开关就能搞定，这里把三步集中到一页，用户按顺序点完即可。
class PermissionPage extends StatefulWidget {
  final AppState app;
  const PermissionPage({super.key, required this.app});

  @override
  State<PermissionPage> createState() => _PermissionPageState();
}

class _PermissionPageState extends State<PermissionPage> {
  bool _notifyOk = false;
  bool _batteryOk = false;
  bool _loading = true;
  bool _autoStartTapped = false;
  bool _notifyOn = true;
  bool _fullScreenOk = true;
  bool _overlayOk = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final notify = await NativeBridge.hasNotificationPermission();
    final battery = await NativeBridge.isIgnoringBatteryOptimizations();
    final on = await NativeBridge.getMessageNotify();
    final fs = await NativeBridge.canUseFullScreenIntent();
    final ov = await NativeBridge.canDrawOverlays();
    if (!mounted) return;
    setState(() {
      _notifyOk = notify;
      _batteryOk = battery;
      _notifyOn = on;
      _fullScreenOk = fs;
      _overlayOk = ov;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final supported = NativeBridge.supported;
    return Scaffold(
      appBar: AppBar(
        title: const Text('后台消息设置'),
        actions: [
          IconButton(
            tooltip: '刷新状态',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                if (!supported)
                  _notice('当前平台不需要额外设置。长连接会随 App 一起运行，'
                      '只有安卓才需要做后台保活。'),
                if (supported) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                    decoration: BoxDecoration(
                      color: Yx.card(context),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFE6E9EF)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '消息通知',
                                style: TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _notifyOn
                                    ? '收到消息会弹横幅、响铃并震动'
                                    : '已关闭，只有打开 App 才能看到新消息',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _ysSwitch(
                          on: _notifyOn,
                          onChanged: (v) async {
                            setState(() => _notifyOn = v);
                            await NativeBridge.setMessageNotify(v);
                            if (!v) {
                              await NativeBridge.cancelAllNotifications();
                            } else if (!_notifyOk) {
                              await NativeBridge.requestNotificationPermission();
                              await _refresh();
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12, left: 4),
                    child: Text(
                      '做完这几步，锁屏和后台也能收消息，来电会直接弹到最前面',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                  ),
                  _stepCard(
                    index: 1,
                    title: '允许发送通知',
                    desc: '没有这个权限，消息到了也不会弹出来，只会在后台默默收着。',
                    done: _notifyOk,
                    actionText: _notifyOk ? '已开启' : '去开启',
                    onAction: _notifyOk
                        ? null
                        : () async {
                            final ok = await NativeBridge.requestNotificationPermission();
                            await _refresh();
                            if (!ok && mounted) {
                              _toast('未获得通知权限，正在打开系统设置');
                              await NativeBridge.openNotificationSettings();
                            }
                          },
                  ),
                  _stepCard(
                    index: 2,
                    title: '忽略电池优化',
                    desc: '系统省电策略会在熄屏后冻结后台程序，加入白名单后连接才不会被掐断。',
                    done: _batteryOk,
                    actionText: _batteryOk ? '已加入白名单' : '去设置',
                    onAction: _batteryOk
                        ? null
                        : () async {
                            await NativeBridge.requestIgnoreBatteryOptimizations();
                            // 用户从系统页面回来后刷新状态
                            await Future.delayed(const Duration(seconds: 1));
                            await _refresh();
                          },
                  ),
                  _stepCard(
                    index: 3,
                    title: '允许自启动',
                    desc: '大部分国产手机会拦截 App 自启动。点下面的按钮会跳到对应机型的设置页，'
                        '把"自启动"和"后台活动"打开。',
                    done: _autoStartTapped,
                    actionText: _autoStartTapped ? '已跳转过' : '去设置',
                    onAction: () async {
                      final ok = await NativeBridge.openAutoStartSettings();
                      setState(() => _autoStartTapped = true);
                      if (!ok && mounted) {
                        _toast('没有找到自启动设置页，请手动在系统设置里打开');
                      }
                    },
                  ),

                  if (!_fullScreenOk)
                    _stepCard(
                      index: 4,
                      title: '允许来电全屏显示',
                      desc: '安卓 14 起，"全屏通知"是独立开关。不开的话，别人打进来只是一条横幅，'
                          '要自己点开才看得到通话界面。',
                      done: false,
                      actionText: '去开启',
                      onAction: () async {
                        await NativeBridge.openFullScreenIntentSetting();
                        await Future.delayed(const Duration(seconds: 1));
                        await _refresh();
                      },
                    ),
                  if (!_overlayOk)
                    _stepCard(
                      index: 5,
                      title: '允许显示在其他应用上层',
                      desc: '手机上打进来的时候，要靠这个权限才能把通话界面直接顶到桌面、别的应用和锁屏上面；'
                          '不开的话会一直只是一条通知。',
                      done: false,
                      actionText: '去开启',
                      onAction: () async {
                        await NativeBridge.openOverlaySetting();
                        await Future.delayed(const Duration(seconds: 1));
                        await _refresh();
                      },
                    ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF7E6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        Row(
                          children: [
                            Icon(Icons.lightbulb_outline, size: 18, color: Color(0xFFB8860B)),
                            SizedBox(width: 6),
                            Text(
                              '还有两件事能显著提升存活率',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF8A6A00),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 8),
                        Text(
                          '1. 在最近任务界面把萤讯往下拉一下，锁定卡片，清理后台时就不会被一起清掉。\n'
                          '2. 华为/荣耀在"应用启动管理"里把萤讯改成手动管理，三个开关全打开。',
                          style: TextStyle(fontSize: 13, height: 1.6, color: Color(0xFF6B5300)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 48,
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: kBrand),
                      onPressed: () async {
                        await _refresh();
                        if (mounted) Navigator.of(context).pop();
                      },
                      child: const Text('完成'),
                    ),
                  ),
                ],
              ],
            ),
    );
  }

  /// 自己画的开关：白色圆点在绿色轨道上，不受主题色影响
  Widget _ysSwitch({required bool on, required ValueChanged<bool> onChanged}) {
    final dark = Yx.dark(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(!on),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        width: 52,
        height: 30,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: on
              ? kBrand
              : (dark ? const Color(0xFF2A3646) : const Color(0xFFE6E9EF)),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: on
                ? kBrand
                : (dark ? const Color(0xFF3A4A5C) : const Color(0xFFD3DAE3)),
            width: 1,
          ),
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          alignment: on ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _notice(String text) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF6FD),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 14, height: 1.6)),
    );
  }

  Widget _stepCard({
    required int index,
    required String title,
    required String desc,
    required bool done,
    required String actionText,
    VoidCallback? onAction,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Yx.card(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: done ? const Color(0xFFB7E4C7) : const Color(0xFFE6E9EF),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: done ? const Color(0xFF2ECC71) : Yx.accent(context),
                  shape: BoxShape.circle,
                ),
                child: done
                    ? const Icon(Icons.check, size: 15, color: Colors.white)
                    : Text(
                        '$index',
                        style: TextStyle(
                          color: Yx.card(context),
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
              if (done)
                const Text(
                  '已完成',
                  style: TextStyle(fontSize: 12, color: Color(0xFF2ECC71)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            desc,
            style: TextStyle(fontSize: 13, height: 1.55, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: onAction,
              child: Text(
                actionText,
                style: TextStyle(
                  color: onAction == null ? Colors.grey : Yx.accent(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }
}