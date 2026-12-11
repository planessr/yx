import 'dart:io';

import 'package:flutter/material.dart';

/// 全屏看大图，支持双指缩放、双击放大
class ImageViewerPage extends StatefulWidget {
  /// 本地文件路径，优先使用
  final String? filePath;

  /// 没有本地文件时回退到网络地址
  final String? url;
  final String? heroTag;

  const ImageViewerPage({super.key, this.filePath, this.url, this.heroTag});

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  final _transform = TransformationController();

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _onDoubleTap(TapDownDetails d) {
    if (_transform.value.getMaxScaleOnAxis() > 1.05) {
      _transform.value = Matrix4.identity();
    } else {
      // 放大时把点击的那个点钉在原地，视觉上就是从正中放大
      const s = 2.2;
      final p = d.localPosition;
      _transform.value = Matrix4.identity()
        ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
        ..scaleByDouble(s, s, s, 1);
    }
  }

  Widget _image() {
    if (widget.filePath != null) {
      return Image.file(
        File(widget.filePath!),
        fit: BoxFit.contain,
        errorBuilder: (c, e, s) => const Center(
          child: Text('图片已损坏', style: TextStyle(color: Colors.white70)),
        ),
      );
    }
    return Image.network(
      widget.url ?? '',
      fit: BoxFit.contain,
      loadingBuilder: (c, child, p) {
        if (p == null) return child;
        return Center(
          child: SizedBox(
            width: 34,
            height: 34,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: Colors.white,
              value: p.expectedTotalBytes == null
                  ? null
                  : p.cumulativeBytesLoaded / p.expectedTotalBytes!,
            ),
          ),
        );
      },
      errorBuilder: (c, e, s) => const Center(
        child: Text('图片加载失败', style: TextStyle(color: Colors.white70)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget img = _image();
    if (widget.heroTag != null) {
      img = Hero(tag: widget.heroTag!, child: img);
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onDoubleTapDown: _onDoubleTap,
              onDoubleTap: () {},
              child: InteractiveViewer(
                transformationController: _transform,
                minScale: 1,
                maxScale: 4,
                child: Center(child: img),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                color: Colors.black.withValues(alpha: 0.35),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.close_rounded, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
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
}