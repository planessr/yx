import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 圆形头像：有图用图，没图用昵称首字 + 稳定配色
class UserAvatar extends StatelessWidget {
  final String name;
  final int id;
  final double size;
  final bool online;
  final bool showOnlineDot;

  const UserAvatar({
    super.key,
    required this.name,
    required this.id,
    this.size = 52,
    this.online = false,
    this.showOnlineDot = false,
  });

  String get _initial {
    final n = name.trim();
    if (n.isEmpty) return '?';
    return n.substring(0, 1).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final avatar = Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: avatarColor(id),
            shape: BoxShape.circle,
          ),
          alignment: Alignment.center,
          child: Text(
            _initial,
            style: TextStyle(
              color: Colors.white,
              fontSize: size * 0.4,
              fontWeight: FontWeight.w600,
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
    return avatar;
  }
}