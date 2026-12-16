import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/update_service.dart';
import 'yx_toast.dart';

/// 更新弹窗：不强制，随时可以"以后再说"
Future<void> showUpdateDialog(
  BuildContext context,
  UpdateInfo info, {
  bool manual = false,
}) {
  return showDialog(
    context: context,
    barrierDismissible: !manual ? true : false,
    builder: (_) => _UpdateDialog(info: info, manual: manual),
  );
}

class _UpdateDialog extends StatefulWidget {
  final UpdateInfo info;
  final bool manual;
  const _UpdateDialog({required this.info, required this.manual});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog>
    with WidgetsBindingObserver {
  /// 去系统设置开了「安装未知应用」后回到 App，自动接着下
  bool _waitingPermission = false;
  String _step = '';
  double _progress = 0;
  int _received = 0;
  int _total = 0;
  double _bps = 0;
  bool _downloading = false;
  bool _done = false;
  File? _apk;
  String? _error;

  UpdateInfo get info => widget.info;

  /// 前几秒一个字节都没回来，多半是服务器正在准备安装包，给个说明别让用户干等
  Timer? _slowHint;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _slowHint?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_waitingPermission) return;
    _waitingPermission = false;
    UpdateService.canInstall().then((ok) {
      if (ok && mounted) _start();
    });
  }

  String _size(int b) {
    if (b <= 0) return '0 B';
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _start() async {
    setState(() {
      _downloading = true;
      _error = null;
      _step = '正在测试线路';
    });

    // 先看有没有装应用权限，没有就引导去开
    final can = await UpdateService.canInstall();
    if (!can) {
      _waitingPermission = true;
      await UpdateService.openInstallSetting();
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _step = '';
      });
      yxToast(context, '请允许「萤讯」安装应用，然后回来重试');
      return;
    }

    try {
      final ranked = await UpdateService.probe(
        info.mirrors,
        onStep: (t) {
          if (mounted) setState(() => _step = t);
        },
      );
      if (!mounted) return;
      setState(() {
        _step = ranked.isEmpty ? '线路都不通，改用直连' : '已选最快线路，开始下载';
        _total = info.size;
      });

      _slowHint?.cancel();
      _slowHint = Timer(const Duration(seconds: 7), () {
        if (!mounted || _received > 0 || !_downloading) return;
        setState(() => _step = '服务器正在准备安装包，再多等一会儿');
      });

      final file = await UpdateService.download(
        info,
        ranked: ranked,
        onProgress: (r, t, bps) {
          if (!mounted) return;
          _slowHint?.cancel();
          setState(() {
            _received = r;
            _total = t > 0 ? t : r;
            _bps = bps;
            _progress = t > 0 ? (r / t).clamp(0.0, 1.0) : 0;
            _step = '正在下载';
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _apk = file;
        _done = true;
        _downloading = false;
        _step = '';
        _progress = 1;
      });
      await UpdateService.install(file);
    } catch (e) {
      _slowHint?.cancel();
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _step = '';
        _error = '下载失败，换个网络再试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = Yx.fg(context);
    final dim = Yx.dim(context);

    return Dialog(
      backgroundColor: dark ? const Color(0xFF17212B) : kLightCard,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: const Color(0xFFC6F04D),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const Icon(
                    Icons.system_update_alt_rounded,
                    color: Color(0xFF0E1621),
                    size: 21,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '发现新版本',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: dark
                                  ? const Color(0xFF24303C)
                                  : const Color(0xFFEFF3F6),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              info.version,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            [if (info.sizeText.isNotEmpty) info.sizeText]
                                .join(' · '),
                            style: TextStyle(fontSize: 12, color: dim),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (info.building) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.hourglass_top_rounded,
                    size: 14,
                    color: Color(0xFFFFA726),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '这个提交刚推上去，云端还在打包。现在装可能还是上一版，过几分钟再点一次检查更稳。',
                      style: TextStyle(fontSize: 12, height: 1.4, color: dim),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            Text(
              '本次更新',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 210),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final n in info.notes)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 6, right: 8),
                              child: Container(
                                width: 4,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: dim,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                n,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.45,
                                  color: fg,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (info.notes.isEmpty)
                      Text(
                        '细节优化与问题修复',
                        style: TextStyle(fontSize: 13.5, color: fg),
                      ),
                  ],
                ),
              ),
            ),
            if (_downloading || _done) ...[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: _done ? 1 : (_progress > 0 ? _progress : null),
                  minHeight: 5,
                  backgroundColor: dark
                      ? const Color(0xFF24303C)
                      : const Color(0xFFE8EDF2),
                  valueColor: const AlwaysStoppedAnimation(Color(0xFF4CA6F5)),
                ),
              ),
              const SizedBox(height: 7),
              Row(
                children: [
                  Text(
                    _done
                        ? '下载完成'
                        : (_step.isEmpty
                              ? '准备中'
                              : '$_step ${(_progress * 100).toStringAsFixed(0)}%'),
                    style: TextStyle(fontSize: 12, color: dim),
                  ),
                  const Spacer(),
                  if (!_done && _downloading)
                    Text(
                      _bps > 0
                          ? '${_size(_received)} / ${_size(_total)} · ${_size(_bps.toInt())}/s'
                          : '${_size(_received)} / ${_size(_total)}',
                      style: TextStyle(fontSize: 12, color: dim),
                    ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFFE53935),
                ),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              children: [
                TextButton(
                  onPressed: _downloading ? null : _later,
                  style: TextButton.styleFrom(foregroundColor: dim),
                  child: Text(_done ? '关闭' : '以后再说'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: _downloading
                      ? null
                      : (_done ? _installAgain : _start),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF4CA6F5),
                    foregroundColor: Colors.white,
                    minimumSize: const Size(112, 42),
                  ),
                  child: Text(_downloading ? '下载中' : (_done ? '重新安装' : '立即更新')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _later() {
    // 不强制：点了就是不想现在更，同版本不再自动弹
    if (!_done) UpdateService.skip(widget.info.version);
    Navigator.of(context).pop();
  }

  void _installAgain() {
    final f = _apk;
    if (f != null) UpdateService.install(f);
  }
}
