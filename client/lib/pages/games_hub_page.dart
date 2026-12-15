import 'dart:math';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import 'pet_page.dart';
import 'rope_game_page.dart';

/// 游戏中心：加号里点「游戏」进来的二级页面。
///
/// 按玩法分类摆：能一起动手的先放上面，还在做的压在下面。
/// 现在有两个——一起跳绳（两个人一根绳）、一起养萤火虫（每天来一趟）。
class GamesHubPage extends StatefulWidget {
  const GamesHubPage({
    super.key,
    required this.app,
    required this.chat,
    required this.peerName,
  });

  final AppState app;
  final Chat chat;
  final String peerName;

  @override
  State<GamesHubPage> createState() => _GamesHubPageState();
}

class _GamesHubPageState extends State<GamesHubPage> {
  PetState? _pet;

  @override
  void initState() {
    super.initState();
    _pet = widget.app.pets[widget.chat.id];
    _loadPet();
  }

  Future<void> _loadPet() async {
    try {
      final p = await widget.app.loadPet(widget.chat.id);
      if (!mounted) return;
      setState(() => _pet = p);
    } catch (_) {
      // 拿不到就先不显示等级，不影响点进去
    }
  }

  void _openRope() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RopeGamePage(
          app: widget.app,
          chatId: widget.chat.id,
          myName: widget.app.me?.nickname ?? '我',
          peerName: widget.peerName,
        ),
      ),
    );
  }

  Future<void> _openPet() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PetPage(
          app: widget.app,
          chatId: widget.chat.id,
          peerName: widget.peerName,
        ),
      ),
    );
    _loadPet();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    final pet = _pet;
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF0A111A) : const Color(0xFFF3F6F2),
      appBar: AppBar(
        backgroundColor: dark
            ? const Color(0xFF0A111A)
            : const Color(0xFFF3F6F2),
        title: const Text('游戏'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 26),
        children: [
          _hero(dark),
          const SizedBox(height: 22),
          _sectionTitle(dark, '一起玩'),
          const SizedBox(height: 10),
          _gameCard(
            dark: dark,
            title: '一起跳绳',
            desc: '两个人一根绳，谁绊倒就按一下拉他起来',
            tag: '合作 · 实时',
            badge: null,
            accent: const Color(0xFF3FA9C9),
            kind: _ArtKind.rope,
            onTap: _openRope,
          ),
          const SizedBox(height: 11),
          _gameCard(
            dark: dark,
            title: '一起养萤火虫',
            desc: '喂它、摸摸头、逗它玩，两个人养同一只',
            tag: '养成 · 每天',
            badge: pet == null ? null : 'Lv.${pet.level} ${pet.stage}',
            accent: kBrand,
            kind: _ArtKind.firefly,
            onTap: _openPet,
          ),
          const SizedBox(height: 24),
          _sectionTitle(dark, '还在做'),
          const SizedBox(height: 10),
          _gameCard(
            dark: dark,
            title: '五子棋',
            desc: '轮流出子，随时退出随时接着下',
            tag: '对战',
            badge: null,
            accent: const Color(0xFF8A7BEA),
            kind: _ArtKind.stone,
            onTap: null,
          ),
          const SizedBox(height: 11),
          _gameCard(
            dark: dark,
            title: '你画我猜',
            desc: '一个人画一个人猜，看谁先笑出声',
            tag: '合作',
            badge: null,
            accent: const Color(0xFFFFA15E),
            kind: _ArtKind.brush,
            onTap: null,
          ),
        ],
      ),
    );
  }

  Widget _hero(bool dark) {
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? [const Color(0xFF16281E), const Color(0xFF0E1620)]
              : [const Color(0xFFE9F7CE), const Color(0xFFF7FBEF)],
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '和 ${widget.peerName} 一起玩',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Yx.fg(context),
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  '都是两个人的：一个甩绳一个跳，一只萤火虫两个人养。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.55,
                    color: Yx.dim(context),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 66,
            height: 66,
            child: CustomPaint(painter: _HeroArt(dark: dark)),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(bool dark, String text) {
    return Row(
      children: [
        Container(
          width: 3,
          height: 13,
          decoration: BoxDecoration(
            color: kBrand,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          text,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: Yx.fg(context),
          ),
        ),
      ],
    );
  }

  Widget _gameCard({
    required bool dark,
    required String title,
    required String desc,
    required String tag,
    required String? badge,
    required Color accent,
    required _ArtKind kind,
    required VoidCallback? onTap,
  }) {
    final ready = onTap != null;
    return Opacity(
      opacity: ready ? 1 : 0.55,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF131E2B) : Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      accent.withValues(alpha: 0.26),
                      accent.withValues(alpha: 0.08),
                    ],
                  ),
                ),
                child: CustomPaint(
                  painter: _CardArt(kind: kind, accent: accent),
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: Yx.fg(context),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (badge != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              badge,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: dark ? accent : accent,
                              ),
                            ),
                          )
                        else
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: dark
                                  ? const Color(0xFF1D2A38)
                                  : const Color(0xFFEFF3E8),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              tag,
                              style: TextStyle(
                                fontSize: 10,
                                color: Yx.dim(context),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      desc,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: Yx.dim(context),
                      ),
                    ),
                  ],
                ),
              ),
              if (ready)
                Icon(Icons.chevron_right_rounded, color: Yx.dim(context)),
            ],
          ),
        ),
      ),
    );
  }
}

enum _ArtKind { rope, firefly, stone, brush }

/// 卡片左边的插画：都是现画的，跟着卡片走
class _CardArt extends CustomPainter {
  _CardArt({required this.kind, required this.accent});

  final _ArtKind kind;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final s = size.width / 58;
    switch (kind) {
      case _ArtKind.rope:
        // 一道弧 + 两个小人
        canvas.drawPath(
          Path()
            ..moveTo(15 * s, 22 * s)
            ..quadraticBezierTo(c.dx, 46 * s, 43 * s, 22 * s),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2 * s
            ..strokeCap = StrokeCap.round
            ..color = accent,
        );
        for (final dx in [15.0, 43.0]) {
          canvas.drawCircle(
            Offset(dx * s, 19 * s),
            4.4 * s,
            Paint()..color = accent.withValues(alpha: 0.9),
          );
          canvas.drawLine(
            Offset(dx * s, 23 * s),
            Offset(dx * s, 34 * s),
            Paint()
              ..strokeWidth = 3 * s
              ..strokeCap = StrokeCap.round
              ..color = accent.withValues(alpha: 0.55),
          );
        }
        break;

      case _ArtKind.firefly:
        final glow = Rect.fromCircle(center: c, radius: 20 * s);
        canvas.drawCircle(
          Offset(c.dx, c.dy + 4 * s),
          13 * s,
          Paint()
            ..shader = RadialGradient(
              colors: [
                accent.withValues(alpha: 0.85),
                accent.withValues(alpha: 0),
              ],
            ).createShader(glow),
        );
        // 翅膀
        for (final dir in [-1.0, 1.0]) {
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(c.dx + dir * 9 * s, c.dy - 6 * s),
              width: 12 * s,
              height: 20 * s,
            ),
            Paint()..color = Colors.white.withValues(alpha: 0.5),
          );
        }
        canvas.drawCircle(
          Offset(c.dx, c.dy + 6 * s),
          8 * s,
          Paint()..color = accent,
        );
        canvas.drawCircle(
          Offset(c.dx, c.dy - 6 * s),
          5 * s,
          Paint()..color = const Color(0xFF2B3A22),
        );
        canvas.drawCircle(
          Offset(c.dx - 1.6 * s, c.dy - 7 * s),
          1.4 * s,
          Paint()..color = Colors.white,
        );
        canvas.drawCircle(
          Offset(c.dx + 2 * s, c.dy - 7 * s),
          1.4 * s,
          Paint()..color = Colors.white,
        );
        break;

      case _ArtKind.stone:
        for (var i = 0; i < 3; i++) {
          canvas.drawCircle(
            Offset((18 + i * 10) * s, 20 * s),
            4.2 * s,
            Paint()..color = accent.withValues(alpha: 0.85),
          );
        }
        for (var i = 0; i < 2; i++) {
          canvas.drawCircle(
            Offset((23 + i * 10) * s, 30 * s),
            4.2 * s,
            Paint()..color = accent.withValues(alpha: 0.4),
          );
        }
        break;

      case _ArtKind.brush:
        canvas.drawPath(
          Path()
            ..moveTo(20 * s, 38 * s)
            ..quadraticBezierTo(26 * s, 18 * s, 40 * s, 20 * s),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3 * s
            ..strokeCap = StrokeCap.round
            ..color = accent,
        );
        canvas.drawCircle(
          Offset(40 * s, 20 * s),
          3.4 * s,
          Paint()..color = accent.withValues(alpha: 0.5),
        );
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _CardArt o) =>
      o.kind != kind || o.accent != accent;
}

class _HeroArt extends CustomPainter {
  _HeroArt({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width * 0.5, size.height * 0.56);
    final rnd = Random(7);
    // 两只小光点靠在一起
    for (var i = 0; i < 9; i++) {
      final a = rnd.nextDouble() * 2 * pi;
      final d = 8 + rnd.nextDouble() * 22;
      final p = c + Offset(cos(a) * d, sin(a) * d * 0.7);
      canvas.drawCircle(
        p,
        1.6 + rnd.nextDouble(),
        Paint()
          ..color = kBrand.withValues(alpha: 0.35 + rnd.nextDouble() * 0.4)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.4),
      );
    }
    for (final dx in [-9.0, 9.0]) {
      final p = Offset(c.dx + dx, c.dy);
      canvas.drawCircle(
        p,
        13,
        Paint()
          ..shader = RadialGradient(
            colors: [
              kBrand.withValues(alpha: 0.55),
              kBrand.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: p, radius: 13)),
      );
      canvas.drawCircle(p, 4.6, Paint()..color = kBrand);
    }
    canvas.drawPath(
      Path()
        ..moveTo(c.dx - 4, c.dy + 3)
        ..quadraticBezierTo(c.dx, c.dy + 9, c.dx + 4, c.dy + 3),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round
        ..color = kBrand.withValues(alpha: 0.55),
    );
  }

  @override
  bool shouldRepaint(covariant _HeroArt o) => o.dark != dark;
}
