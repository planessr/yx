import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/device_info.dart';
import '../core/theme.dart';
import '../widgets/yx_toast.dart';

/// 登录设备：列出发过验证码、被信任过的设备，能一台台踢下线
class DevicesPage extends StatefulWidget {
  final AppState app;
  const DevicesPage({super.key, required this.app});

  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  List<Map<String, dynamic>>? _list;
  String _selfId = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _selfId = await DeviceInfo.id();
    try {
      final d = await widget.app.api.listDevices();
      if (mounted) setState(() => _list = d);
    } catch (e) {
      if (mounted) {
        setState(() => _list = []);
        yxToast(context, e.toString().replaceAll('ApiException: ', ''));
      }
    }
  }

  Future<void> _remove(Map<String, dynamic> d) async {
    final id = d['device_id']?.toString() ?? '';
    final self = id == _selfId;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(self ? '移除当前这台设备？' : '下线这台设备？'),
        content: Text(
          self ? '移除后，这台手机下次登录要重新验一次邮箱。' : '移除后，这台设备再登录就要重新收邮箱验证码。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    setState(() => _busy = true);
    try {
      await widget.app.api.removeDevice(id);
      await _load();
    } catch (e) {
      if (mounted)
        yxToast(context, e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _time(int ms) {
    if (ms <= 0) return '—';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final diff = now.difference(d);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 30) return '${diff.inDays} 天前';
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return Scaffold(
      appBar: AppBar(title: const Text('登录设备')),
      body: list == null
          ? const Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : list.isEmpty
          ? Center(
              child: Text(
                '还没有记录',
                style: TextStyle(color: Yx.dim(context), fontSize: 13),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 10),
              itemCount: list.length,
              separatorBuilder: (_, __) => Divider(
                height: 0.7,
                thickness: 0.7,
                indent: 22,
                endIndent: 22,
                color: Yx.line(context),
              ),
              itemBuilder: (_, i) {
                final d = list[i];
                final self = d['device_id']?.toString() == _selfId;
                final name = (d['name']?.toString().trim().isNotEmpty ?? false)
                    ? d['name'].toString()
                    : '未知设备';
                return ListTile(
                  leading: Icon(
                    self
                        ? Icons.smartphone_rounded
                        : Icons.devices_other_rounded,
                    color: self ? Yx.accent(context) : Yx.dim(context),
                  ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (self) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Yx.accent(context).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '本机',
                            style: TextStyle(
                              fontSize: 11,
                              color: Yx.accent(context),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Text(
                    '最近使用 ${_time((d['last_seen'] as num?)?.toInt() ?? 0)}',
                    style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
                  ),
                  trailing: TextButton(
                    onPressed: _busy ? null : () => _remove(d),
                    child: const Text('移除', style: TextStyle(fontSize: 13)),
                  ),
                );
              },
            ),
    );
  }
}
