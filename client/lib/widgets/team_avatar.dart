import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 「萤讯团队」的头像：直接用客户端图标，圆角小方块，跟用户头像区分开
class TeamAvatar extends StatelessWidget {
  final double size;
  const TeamAvatar({super.key, this.size = 52});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.26),
        boxShadow: [
          BoxShadow(
            color: kBrand.withValues(alpha: 0.16),
            blurRadius: size * 0.3,
            offset: Offset(0, size * 0.05),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/logo.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}
