import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/build_info.dart';
import '../core/theme.dart';
import '../core/update_service.dart';
import '../widgets/yx_toast.dart';

const Color _kGreen = Color(0xFF43D17C);
const Color _kYellow = Color(0xFFF5C542);
const Color _kGray = Color(0xFF66727F);

/// 版本与更新：当前用的、线上最新的、以及一条条历史。
/// 里面直接能下包、能装，不用再弹窗
class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> with WidgetsBindingObserver {
  bool _loading = true;
  String _err = '';
  List<ReleaseRow> _rows = const [];
  UpdateInfo? _latest;

  // 下载态
  bool _busy = false;
  bool _waitingPermission = false;
  bool _ready = false;
  double _progress = 0;
  int _received = 0;
  int _total = 0;
  double _bps = 0;
  String _step = '';
  File? _apk;
  Timer? _slowHint;

  bool get _hasNew => _latest != null && _latest!.version != kBuildSha;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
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
      if (ok && mounted) _download();
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = '';
    });
    UpdateInfo? info;
    var rows = <ReleaseRow>[];
    var failed = false;
    try {
      info = await UpdateService.latest();
      rows = await UpdateService.history();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _latest = info;
      _rows = rows;
      _loading = false;
      _err = failed ? '连不上服务器，检查下网络' : '';
    });
  }

  String _size(int b) {
    if (b <= 0) return '0 B';
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _download() async {
    final info = _latest;
    if (info == null) return;
    setState(() {
      _busy = true;
      _ready = false;
      _err = '';
      _progress = 0;
      _received = 0;
      _bps = 0;
      _step = '正在测试线路';
    });

    final can = await UpdateService.canInstall();
    if (!can) {
      _waitingPermission = true;
      await UpdateService.openInstallSetting();
      if (!mounted) return;
      setState(() {
        _busy = false;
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
        if (!mounted || _received > 0 || !_busy) return;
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
        _ready = true;
        _busy = false;
        _step = '安装包已下好';
        _progress = 1;
      });
      await UpdateService.install(file);
    } catch (_) {
      _slowHint?.cancel();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _step = '';
        _err = '下载失败，换个网络再试';
      });
    }
  }

  /// 这一条相对「我现在用的」是什么身份
  _RowKind _kindOf(int index) {
    if (_rows[index].version == kBuildSha) return _RowKind.current;
    final mine = _rows.indexWhere((r) => r.version == kBuildSha);
    // 我这个版本压根不在流水里（比记录还老），那就全是新的
    if (mine < 0) return _RowKind.newer;
    return index < mine ? _RowKind.newer : _RowKind.older;
  }

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('版本与更新'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded, size: 22),
            tooltip: '刷新',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            _meCard(dark),
            const SizedBox(height: 14),
            _latestCard(dark),
            const SizedBox(height: 22),
            _historyHead(),
            const SizedBox(height: 6),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  ),
                ),
              )
            else if (_rows.isEmpty)
              _emptyHistory()
            else
              ...List.generate(_rows.length, (i) {
                final row = _rows[i];
                final kind = _kindOf(i);
                return _historyRow(
                  row,
                  kind,
                  last: i == _rows.length - 1,
                  waiting:
                      kind == _RowKind.newer &&
                      _latest != null &&
                      row.version == _latest!.version &&
                      _busy,
                );
              }),
          ],
        ),
      ),
    );
  }

  // ---------- 我这台手机在跑的版本 ----------

  Widget _meCard(bool dark) {
    final card = Yx.card(context);
    final fg = Yx.fg(context);
    final dim = Yx.dim(context);
    final mine = _rows.where((r) => r.version == kBuildSha).toList();
    final row = mine.isEmpty ? null : mine.first;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Yx.line(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _led(_kYellow),
              const SizedBox(width: 8),
              Text(
                '当前使用',
                style: TextStyle(
                  fontSize: 12.5,
                  letterSpacing: 0.4,
                  color: _kYellow,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              if (_hasNew && !_loading)
                Text('不是最新', style: TextStyle(fontSize: 11.5, color: dim)),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            buildVersionText,
            style: TextStyle(
              fontSize: 26,
              height: 1.1,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              fontFamily: 'monospace',
              color: fg,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            row == null
                ? '本地调试版，不属于线上任何一个版本'
                : [
                    if (row.date.isNotEmpty) row.date,
                    if (row.sizeText.isNotEmpty) row.sizeText,
                  ].join('  ·  '),
            style: TextStyle(fontSize: 12.5, color: dim),
          ),
        ],
      ),
    );
  }

  // ---------- 线上最新 ----------

  Widget _latestCard(bool dark) {
    final fg = Yx.fg(context);
    final dim = Yx.dim(context);
    final info = _latest;
    final color = !_hasNew ? Yx.line(context) : _kGreen;

    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: Yx.card(context),
        border: Border.all(
          color: _hasNew ? _kGreen.withValues(alpha: 0.55) : Yx.line(context),
        ),
        boxShadow: _hasNew
            ? [
                BoxShadow(
                  color: _kGreen.withValues(alpha: 0.14),
                  blurRadius: 22,
                  offset: const Offset(0, 8),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _led(_hasNew ? _kGreen : _kYellow),
              const SizedBox(width: 8),
              Text(
                _hasNew ? '线上最新' : '已是最新版本',
                style: TextStyle(
                  fontSize: 12.5,
                  letterSpacing: 0.4,
                  fontWeight: FontWeight.w600,
                  color: _hasNew ? _kGreen : _kYellow,
                ),
              ),
              const Spacer(),
              if (info != null && info.sizeText.isNotEmpty)
                Text(
                  info.sizeText,
                  style: TextStyle(fontSize: 11.5, color: dim),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            info == null ? '服务器还没发布过安装包' : info.version,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              fontFamily: 'monospace',
              letterSpacing: 0.4,
              color: fg,
            ),
          ),
          if (info != null && info.date.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(info.date, style: TextStyle(fontSize: 12.5, color: dim)),
          ],
          if (info != null && info.notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            ...info.notes
                .take(6)
                .map(
                  (n) => Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 6, right: 7),
                          child: Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            n,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.45,
                              color: fg.withValues(alpha: 0.86),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
          ],
          if (_err.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              _err,
              style: const TextStyle(fontSize: 12.5, color: Color(0xFFE5674F)),
            ),
          ],
          if (info != null) ...[
            const SizedBox(height: 14),
            if (_busy || _ready) _progressBlock(dim) else _updateButton(),
          ],
        ],
      ),
    );
  }

  Widget _updateButton() {
    return SizedBox(
      width: double.infinity,
      height: 44,
      child: FilledButton.icon(
        onPressed: _hasNew ? _download : null,
        style: FilledButton.styleFrom(
          backgroundColor: kBrand,
          foregroundColor: kBrandInk,
          disabledBackgroundColor: Yx.chip(context),
          disabledForegroundColor: Yx.dim(context),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        icon: Icon(
          _hasNew ? Icons.arrow_downward_rounded : Icons.check_rounded,
          size: 19,
        ),
        label: Text(
          _hasNew
              ? '立即更新到 ${_latest!.version.length > 7 ? _latest!.version.substring(0, 7) : _latest!.version}'
              : '已是最新版本',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _progressBlock(Color dim) {
    final done = _ready;
    final pct = (_progress * 100).clamp(0, 100).toStringAsFixed(0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: done ? 1 : _progress,
            minHeight: 7,
            backgroundColor: Yx.chip(context),
            valueColor: AlwaysStoppedAnimation(done ? _kGreen : kBrand),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                done
                    ? '安装包已下好，按系统提示完成安装'
                    : '${_step.isEmpty ? '正在下载' : _step}  ${done ? '' : '$pct%'}',
                style: TextStyle(fontSize: 12, color: dim),
              ),
            ),
            if (!done)
              Text(
                _bps > 0
                    ? '${_size(_received)} / ${_size(_total)}  ${(_bps / 1024 / 1024).toStringAsFixed(1)}M/s'
                    : '${_size(_received)} / ${_size(_total)}',
                style: TextStyle(
                  fontSize: 12,
                  color: dim,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        if (done && _apk != null) ...[
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: OutlinedButton.icon(
              onPressed: () => UpdateService.install(_apk!),
              icon: const Icon(Icons.install_desktop_rounded, size: 18),
              label: const Text('重新调起安装'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _historyHead() {
    final dim = Yx.dim(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Container(
          width: 3,
          height: 13,
          margin: const EdgeInsets.only(right: 8, bottom: 1),
          decoration: BoxDecoration(
            color: kBrand,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Text(
          '更新历史',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: Yx.fg(context),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '${_rows.length} 个版本',
          style: TextStyle(fontSize: 11.5, color: dim),
        ),
      ],
    );
  }

  Widget _emptyHistory() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 30),
      child: Center(
        child: Text(
          _err.isEmpty ? '还没有历史版本' : _err,
          style: TextStyle(fontSize: 13, color: Yx.dim(context)),
        ),
      ),
    );
  }

  Widget _historyRow(
    ReleaseRow r,
    _RowKind kind, {
    required bool last,
    required bool waiting,
  }) {
    final dim = Yx.dim(context);
    final color = kind.color;
    final title = kind.title;
    final isCurrent = kind == _RowKind.current;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 左边：一颗小灯 + 下面连着的竖线
          SizedBox(
            width: 26,
            child: Column(
              children: [
                const SizedBox(height: 7),
                _led(color, size: isCurrent ? 9 : 8),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 1,
                      margin: const EdgeInsets.only(top: 5),
                      color: Yx.line(context),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 16),
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
                decoration: BoxDecoration(
                  color: isCurrent
                      ? Yx.chip(context).withValues(alpha: 0.55)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(13),
                  border: isCurrent
                      ? Border.all(color: _kYellow.withValues(alpha: 0.32))
                      : null,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          r.short,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            fontFamily: 'monospace',
                            color: kind == _RowKind.older
                                ? dim
                                : Yx.fg(context),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (r.date.isNotEmpty)
                          Text(
                            r.date,
                            style: TextStyle(fontSize: 11.5, color: dim),
                          ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            waiting ? '等待更新' : title,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: color,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (r.notes.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        r.notes.join('  ·  '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: kind == _RowKind.older
                              ? dim
                              : Yx.fg(context).withValues(alpha: 0.8),
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      r.sha.isEmpty ? 'sha256 未记录' : 'sha256 ${r.sha}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontFamily: 'monospace',
                        letterSpacing: 0.2,
                        color: dim.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _led(Color c, {double size = 8}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: c.withValues(alpha: 0.65),
            blurRadius: 7,
            spreadRadius: 1,
          ),
        ],
      ),
    );
  }
}

enum _RowKind {
  newer(_kGreen, '新版本'),
  current(_kYellow, '当前'),
  older(_kGray, '历史');

  const _RowKind(this.color, this.title);
  final Color color;
  final String title;
}

/// 任何功能因为对方版本太低用不了时，弹这个。点「去更新」直接进更新页
Future<void> showVersionTooOld(BuildContext context, {String what = '这个功能'}) {
  return showDialog(
    context: context,
    builder: (ctx) {
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      return Dialog(
        backgroundColor: dark ? const Color(0xFF17212B) : kLightCard,
        insetPadding: const EdgeInsets.symmetric(horizontal: 32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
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
                      color: _kYellow.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(
                      Icons.error_outline_rounded,
                      color: _kYellow,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '你的版本过低，请更新。',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Yx.fg(ctx),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '$what需要更新的版本才能用，更新完再回来就行，聊天记录都不会丢。',
                style: TextStyle(fontSize: 13, height: 1.5, color: Yx.dim(ctx)),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 42,
                      child: TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(
                          '以后再说',
                          style: TextStyle(color: Yx.dim(ctx), fontSize: 14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 42,
                      child: FilledButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const UpdatePage(),
                            ),
                          );
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: kBrand,
                          foregroundColor: kBrandInk,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          '去更新',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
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
