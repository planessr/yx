import 'package:flutter/material.dart';

/// 全屏看大图，支持双指缩放、双击放大
class ImageViewerPage extends StatefulWidget {
  final String url;
  final String? heroTag;
  const ImageViewerPage({super.key, required this.url, this.heroTag});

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
      final p = d.localPosition;
      _transform.value = Matrix4.identity()
        ..translateByDouble(-p.dx, -p.dy, 0, 1)
        ..scaleByDouble(2.2, 2.2, 2.2, 1)
        ..translateByDouble(p.dx / 2.2, p.dy / 2.2, 0, 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget img = Image.network(
      widget.url,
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