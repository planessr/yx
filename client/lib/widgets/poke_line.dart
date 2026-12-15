import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 拍一拍那一行字：先轻轻放大一下再回到正常，像被戳了一下
class PokeLine extends StatefulWidget {
  const PokeLine({super.key, required this.text});

  final String text;

  @override
  State<PokeLine> createState() => _PokeLineState();
}

class _PokeLineState extends State<PokeLine>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0.94, end: 1.05), weight: 30),
    TweenSequenceItem(tween: Tween(begin: 1.05, end: 0.995), weight: 30),
    TweenSequenceItem(tween: Tween(begin: 0.995, end: 1.0), weight: 40),
  ]).animate(CurvedAnimation(parent: _c, curve: Curves.easeOut));

  @override
  void initState() {
    super.initState();
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _scale,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Yx.chip(context),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Text(
          widget.text,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.2, color: Yx.dim(context)),
        ),
      ),
    );
  }
}