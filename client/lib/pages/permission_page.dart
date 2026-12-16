import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../widgets/yx_toast.dart';

/// 后台收消息、来电弹出的权限引导页。
/// 安卓这些开关分散在系统各处，这里一次性全列出来，并标明每项到底有没有开启，
/// 已经开好的也继续显示（只标成已完成），省得用户以为"是不是漏了一项"。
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
  bool _fullScreenOk = false;
  bool _overlayOk = false;
  bool _micOk = false;
  bool _installOk = false;
  Map<String, dynamic>? _diag;

  /// 除了"自启动"（系统不提供查询接口，只能记录是否跳转过），其余都能真实读回状态
  int get _doneCount => [
    _notifyOk,
    _fullScreenOk,
    _overlayOk,
    _batteryOk,
    _autoStartTapped,
    _micOk,
    _installOk,
  ].where((e) => e).length;
  static const int _totalCount = 7;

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
    final mic = await NativeBridge.hasMicPermission();
    final install = await NativeBridge.canInstallPackages();
    final diag = await NativeBridge.diagAudio();
    if (!mounted) return;
    setState(() {
      _notifyOk = notify;
      _batteryOk = battery;
      _notifyOn = on;
      _fullScreenOk = fs;
      _overlayOk = ov;
      _micOk = mic;
      _installOk = install;
      _diag = diag;
      _loading = false;
    });
  }

  /// 从系统设置回来之后自动刷新一次
  Future<void> _openThenRefresh(Future<dynamic> Function() open) async {
    await open();
    await Future.delayed(const Duration(milliseconds: 800));
    await _refresh();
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
                  _notice(
                    '当前平台不需要额外设置。长连接会随 App 一起运行，'
                    '只有安卓才需要做后台保活。',
                  ),
                if (supported) ...[
                  _soundDiagCard(),
                  const SizedBox(height: 14),
                  _summaryCard(),
                  const SizedBox(height: 14),
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                    decoration: BoxDecoration(
                      color: Yx.card(context),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Yx.line(context)),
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
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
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
                      '下面每一项都标了当前状态，全部开启后锁屏和后台也能收消息、来电会直接弹到最前面',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  _stepCard(
                    index: 1,
                    title: '允许发送通知',
                    desc: '没有这个权限，消息到了也不会弹出来，只会在后台默默收着。',
                    done: _notifyOk,
                    actionText: _notifyOk ? '再看一下' : '去开启',
                    onAction: () async {
                      if (!_notifyOk) {
                        await NativeBridge.requestNotificationPermission();
                        await _refresh();
                        if (!_notifyOk) {
                          await _openThenRefresh(
                            NativeBridge.openNotificationSettings,
                          );
                        }
                      } else {
                        await _openThenRefresh(
                          NativeBridge.openNotificationSettings,
                        );
                      }
                    },
                  ),
                  _stepCard(
                    index: 2,
                    title: '允许来电全屏显示',
                    desc:
                        '安卓 14 起"全屏通知"是独立开关。不开的话，别人打进来只是一条横幅，'
                        '要自己点开才看得到通话界面。',
                    done: _fullScreenOk,
                    actionText: _fullScreenOk ? '再看一下' : '去开启',
                    onAction: () => _openThenRefresh(
                      NativeBridge.openFullScreenIntentSetting,
                    ),
                  ),
                  _stepCard(
                    index: 3,
                    title: '允许显示在其他应用上层',
                    desc:
                        '别人打进来时，要靠这个权限才能把通话界面直接顶到桌面、别的应用和锁屏上面；'
                        '不开的话会一直只是一条通知。',
                    done: _overlayOk,
                    actionText: _overlayOk ? '再看一下' : '去开启',
                    onAction: () =>
                        _openThenRefresh(NativeBridge.openOverlaySetting),
                  ),
                  _stepCard(
                    index: 4,
                    title: '忽略电池优化',
                    desc: '系统省电策略会在熄屏后冻结后台程序，加入白名单后连接才不会被掐断。',
                    done: _batteryOk,
                    actionText: _batteryOk ? '再看一下' : '去设置',
                    onAction: () => _openThenRefresh(
                      NativeBridge.requestIgnoreBatteryOptimizations,
                    ),
                  ),
                  _stepCard(
                    index: 5,
                    title: '允许自启动',
                    desc:
                        '大部分国产手机会拦截 App 自启动。点下面的按钮会跳到对应机型的设置页，'
                        '把"自启动"和"后台活动"打开。系统不给查询接口，这里只能记录你跳转过。',
                    done: _autoStartTapped,
                    actionText: _autoStartTapped ? '再去一次' : '去设置',
                    onAction: () async {
                      final ok = await NativeBridge.openAutoStartSettings();
                      setState(() => _autoStartTapped = true);
                      if (!ok && mounted) {
                        _toast('没有找到自启动设置页，请手动在系统设置里打开');
                      }
                    },
                  ),
                  _stepCard(
                    index: 6,
                    title: '允许使用麦克风',
                    desc: '语音通话必须开麦，否则接起来也是哑的，或者直接卡在"正在接通"。',
                    done: _micOk,
                    actionText: _micOk ? '再看一下' : '去开启',
                    onAction: () async {
                      if (!_micOk) {
                        await NativeBridge.requestMicPermission();
                        await _refresh();
                      } else {
                        _toast('麦克风已开启，如需关闭请到系统设置里改');
                      }
                    },
                  ),
                  _stepCard(
                    index: 7,
                    title: '允许安装未知应用',
                    desc: 'App 内下载更新后要装上去，需要这个权限。不开的话点了更新会没反应。',
                    done: _installOk,
                    actionText: _installOk ? '再看一下' : '去开启',
                    onAction: () =>
                        _openThenRefresh(NativeBridge.openInstallSetting),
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
                            Icon(
                              Icons.lightbulb_outline,
                              size: 18,
                              color: Color(0xFFB8860B),
                            ),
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
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.6,
                            color: Color(0xFF6B5300),
                          ),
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

  /// 顶部总览：一眼看出还差几项
  /// 声音自检：很多人以为"设置里开了"就是响了，实际是手机静音/通知音量为 0/渠道被系统锁哑。
  /// 这里直接把系统读数摊开，不用猜。
  Widget _soundDiagCard() {
    final d = _diag;
    final rows = <Widget>[];
    if (d == null) {
      rows.add(const Text('读不到系统声音状态', style: TextStyle(fontSize: 13)));
    } else {
      final vol = (d['volume'] as num?)?.toInt() ?? -1;
      final max = (d['max'] as num?)?.toInt() ?? -1;
      final ringer = (d['ringer'] as num?)?.toInt() ?? -1;
      final dnd = d['dnd'] == true;
      final ringerText = switch (ringer) {
        0 => '静音（完全不出声）',
        1 => '仅震动（这就是只有震动没声音的原因）',
        2 => '正常',
        _ => '未知',
      };
      rows.add(_diagRow('通知音量', vol < 0 ? '读不到' : '$vol / $max', ok: vol > 0));
      rows.add(_diagRow('铃声模式', ringerText, ok: ringer == 2));
      rows.add(_diagRow('勿扰模式', dnd ? '已开启（会吞掉所有声音）' : '关闭', ok: !dnd));
      final list = (d['channels'] as List?) ?? const [];
      for (final raw in list) {
        if (raw is! Map) continue;
        final id = '${raw['id']}';
        final name = id.contains('call') ? '语音通话' : '新消息';
        if (raw['exists'] != true) {
          rows.add(_diagRow(name, '渠道未创建', ok: false));
          continue;
        }
        final hasSound = raw['hasSound'] == true;
        final imp = (raw['importance'] as num?)?.toInt() ?? 0;
        final dead = imp == 0;
        rows.add(
          _diagRow(
            name,
            dead ? '已被系统关闭' : (hasSound ? '有铃声 · 级别 $imp' : '无铃声 · 级别 $imp'),
            ok: hasSound && !dead,
          ),
        );
      }
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: Yx.card(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Yx.line(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.volume_up_outlined, size: 18),
              const SizedBox(width: 6),
              const Text(
                '声音自检',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              TextButton(
                onPressed: _refresh,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('重新检测', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ...rows,
          const SizedBox(height: 6),
          const Text(
            '读出来是"仅震动""音量 0"或"无铃声"，就是系统在拦，跟 App 无关；'
            '这几项都在手机设置里改，改完点右上角刷新。',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.5,
              color: Color(0xFF8A94A6),
            ),
          ),
        ],
      ),
    );
  }

  Widget _diagRow(String label, String value, {required bool ok}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            ok ? Icons.check_circle : Icons.error_outline,
            size: 15,
            color: ok ? const Color(0xFF5BA83A) : const Color(0xFFD9534F),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 66,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF5A6472)),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                color: ok ? const Color(0xFF2A3340) : const Color(0xFFD9534F),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryCard() {
    final done = _doneCount;
    final allDone = done >= _totalCount;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: allDone ? const Color(0xFFEAF9F0) : const Color(0xFFFFF4E5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: allDone ? const Color(0xFFB7E4C7) : const Color(0xFFFFD9A3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            allDone ? Icons.verified_rounded : Icons.report_problem_outlined,
            size: 22,
            color: allDone ? const Color(0xFF2ECC71) : const Color(0xFFE08A00),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  allDone ? '全部 $done 项都已开启' : '共 $_totalCount 项，已开启 $done 项',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  allDone ? '锁屏和后台收消息、来电弹出都没问题了' : '下面没打勾的，点右边的按钮按提示打开就行',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                ),
              ],
            ),
          ),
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
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                done ? '已开启' : '未开启',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: done
                      ? const Color(0xFF2ECC71)
                      : const Color(0xFFE08A00),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            desc,
            style: TextStyle(
              fontSize: 13,
              height: 1.55,
              color: Colors.grey.shade600,
            ),
          ),
          const SizedBox(height: 6),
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
    yxToast(context, msg, duration: const Duration(seconds: 3));
  }
}
