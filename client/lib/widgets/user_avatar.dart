import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../core/app_state.dart';
import '../core/festival.dart';
import '../core/local_cache.dart';
import '../core/theme.dart';

/// 圆形头像：本地缓存优先，没缓存才下载一次
class UserAvatar extends StatefulWidget {
  final String name;
  final int id;
  final double size;
  final bool online;
  final bool showOnlineDot;

  /// 服务端给的头像标识（真实存储键），变了才重新下
  final String avatar;

  /// 没设头像时什么都不画（登录页的账号卡片用），默认画首字母
  final bool blankWhenNoAvatar;

  const UserAvatar({
    super.key,
    required this.name,
    required this.id,
    this.size = 52,
    this.online = false,
    this.showOnlineDot = false,
    this.avatar = '',
    this.blankWhenNoAvatar = false,
  });

  @override
  State<UserAvatar> createState() => _UserAvatarState();
}

class _UserAvatarState extends State<UserAvatar> {
  File? _file;
  bool _failed = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant UserAvatar old) {
    super.didUpdateWidget(old);
    if (old.avatar != widget.avatar || old.id != widget.id) {
      _failed = false;
      _file = null;
      _load();
    }
  }

  String get _url {
    if (widget.avatar.startsWith('http')) return widget.avatar;
    final path = widget.avatar.startsWith('/')
        ? widget.avatar
        : '/api/v1/avatar/${widget.id}';
    return '${AppState.currentServer}$path?v=${widget.avatar.hashCode}';
  }

  String get _initial {
    final n = widget.name.trim();
    if (n.isEmpty) return '?';
    return n.substring(0, 1).toUpperCase();
  }

  Future<void> _load() async {
    if (widget.id <= 0 && widget.avatar.isEmpty) return;
    if (_loading) return;
    final f = await LocalCache.avatarFile(widget.id, widget.avatar);
    if (f == null) return;
    // 本地已经有这张，直接用，不发请求
    if (await f.exists() && (await f.length()) > 0) {
      if (mounted) setState(() => _file = f);
      return;
    }
    _loading = true;
    try {
      final res = await http
          .get(Uri.parse(_url))
          .timeout(const Duration(seconds: 12));
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        await f.writeAsBytes(res.bodyBytes, flush: true);
        await LocalCache.cleanOldAvatars(widget.id, f.path);
        if (mounted) setState(() => _file = f);
      } else {
        if (mounted) setState(() => _failed = true);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 明确要求「没头像就不显示」时，连底色圆圈也别留
    if (widget.blankWhenNoAvatar && widget.avatar.trim().isEmpty) {
      return SizedBox(width: widget.size, height: widget.size);
    }
    final showImage = _file != null && !_failed;
    final content = ValueListenableBuilder<String>(
      valueListenable: Festival.mode,
      builder: (context, mode, __) {
        final decor = Festival.presetOf(mode);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: widget.size,
              height: widget.size,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: avatarColor(widget.id),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: showImage
                  ? Image.file(
                      _file!,
                      key: ValueKey('${widget.id}_${widget.avatar.hashCode}'),
                      width: widget.size,
                      height: widget.size,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => widget.blankWhenNoAvatar
                          ? const SizedBox.shrink()
                          : _letter(),
                    )
                  : (widget.blankWhenNoAvatar
                        ? const SizedBox.shrink()
                        : _letter()),
            ),
            if (widget.showOnlineDot)
              Positioned(
                right: 0,
                bottom: 0,
                child: Container(
                  width: widget.size * 0.26,
                  height: widget.size * 0.26,
                  decoration: BoxDecoration(
                    color: widget.online
                        ? const Color(0xFF4CAF50)
                        : const Color(0xFFB0B7C3),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      width: 2,
                    ),
                  ),
                ),
              ),
            if (decor != null && widget.size >= 24)
              Positioned(
                left: decor.left ? -decor.offX * widget.size : null,
                right: decor.left ? null : -decor.offX * widget.size,
                top: decor.offY * widget.size,
                child: IgnorePointer(
                  child: Image.asset(
                    decor.asset,
                    width: decor.scale * widget.size,
                    height: decor.scale * widget.size,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
          ],
        );
      },
    );
    return content;
  }

  Widget _letter() => Text(
    _initial,
    style: TextStyle(
      color: Colors.white,
      fontSize: widget.size * 0.4,
      fontWeight: FontWeight.w600,
    ),
  );
}
