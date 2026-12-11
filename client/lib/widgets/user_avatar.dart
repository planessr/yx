import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';

/// 圆形头像：有图用图，没图用昵称首字 + 稳定配色
class UserAvatar extends StatelessWidget {
  final String name;
  final int id;
  final double size;
  final bool online;
  final bool showOnlineDot;
  /// 服务端返回的头像路径，形如 /api/v1/avatar/3，空表示没设
  final String avatar;

  const UserAvatar({
    super.key,
    required this.name,
    required this.id,
    this.size = 52,
    this.online = false,
    this.showOnlineDot = false,
    this.avatar = '',
  });

  /// 只要知道是谁，就试着拉一次，服务端没有会回 404，那时候再显示首字母
  bool get _tryNetwork => avatar.isNotEmpty || id > 0;

  /// 头像地址。带上版本号，换了头像立刻换图，不会被旧缓存挡住
  String get _avatarUrl {
    if (avatar.startsWith('http')) return avatar;
    final path = avatar.startsWith('/') ? avatar : '/api/v1/avatar/$id';
    return '${AppState.kServer}$path?v=${avatar.hashCode}';
  }

  String get _initial {
    final n = name.trim();
    if (n.isEmpty) return '?';
    return n.substring(0, 1).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final content = Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: size,
          height: size,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: avatarColor(id),
            shape: BoxShape.circle,
          ),
          alignment: Alignment.center,
          child: !_tryNetwork
          ? Text(
            _initial,
            style: TextStyle(
              color: Colors.white,
              fontSize: size * 0.4,
              fontWeight: FontWeight.w600,
            ),
          )
          : Image.network(
              _avatarUrl,
              key: ValueKey(_avatarUrl),
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Text(
                _initial,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: size * 0.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ),
        if (showOnlineDot)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: size * 0.26,
              height: size * 0.26,
              decoration: BoxDecoration(
                color: online ? const Color(0xFF4CAF50) : const Color(0xFFB0B7C3),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
            ),
          ),
      ],
    );
    return content;
  }
}