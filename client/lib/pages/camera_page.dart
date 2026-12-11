import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 拍到的结果：照片或视频，路径在缓存目录里
class CameraResult {
  final String path;
  final bool isVideo;
  CameraResult(this.path, this.isVideo);
}

/// 微信那种玩法：点一下拍照，按住不放录视频，最长 30 秒
class CameraPage extends StatefulWidget {
  const CameraPage({super.key});

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> with WidgetsBindingObserver {
  static const int maxSeconds = 30;

  List<CameraDescription> _cams = [];
  CameraController? _c;
  int _index = 0;
  bool _ready = false;
  bool _recording = false;
  bool _busy = false;
  int _secs = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _boot();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _c?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _timer?.cancel();
      _timer = null;
      _recording = false;
      final c = _c;
      _c = null;
      c?.dispose();
      if (mounted) setState(() => _ready = false);
    } else if (state == AppLifecycleState.resumed) {
      if (_c == null && _cams.isNotEmpty) _open(_index);
    }
  }

  Future<void> _boot() async {
    try {
      _cams = await availableCameras();
    } catch (_) {
      _cams = [];
    }
    if (_cams.isEmpty) {
      _fail('没找到摄像头，检查一下相机权限');
      return;
    }
    // 默认后置
    final back = _cams.indexWhere((c) => c.lensDirection == CameraLensDirection.back);
    await _open(back >= 0 ? back : 0);
  }

  Future<void> _open(int i) async {
    final old = _c;
    _c = null;
    if (mounted) setState(() => _ready = false);
    await old?.dispose();
    final c = CameraController(
      _cams[i],
      ResolutionPreset.high,
      enableAudio: true,
    );
    try {
      await c.initialize();
    } catch (e) {
      _fail('相机打不开，可能没给权限');
      return;
    }
    if (!mounted) {
      await c.dispose();
      return;
    }
    setState(() {
      _c = c;
      _ready = true;
      _index = i;
    });
  }

  void _fail(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    Navigator.pop(context);
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _shot() async {
    final c = _c;
    if (c == null || !c.value.isInitialized || _busy || _recording) return;
    setState(() => _busy = true);
    try {
      final f = await c.takePicture();
      if (!mounted) return;
      Navigator.pop(context, CameraResult(f.path, false));
    } catch (_) {
      _toast('拍照失败，再试一次');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startRec() async {
    final c = _c;
    if (c == null || !c.value.isInitialized || _recording || _busy) return;
    try {
      await c.startVideoRecording();
    } catch (_) {
      _toast('录像启动失败');
      return;
    }
    if (!mounted) return;
    setState(() {
      _recording = true;
      _secs = 0;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _secs++);
      if (_secs >= maxSeconds) _stopRec();
    });
  }

  Future<void> _stopRec() async {
    if (!_recording) return;
    _timer?.cancel();
    _timer = null;
    setState(() => _recording = false);
    final c = _c;
    if (c == null) return;
    try {
      final f = await c.stopVideoRecording();
      if (!mounted) return;
      Navigator.pop(context, CameraResult(f.path, true));
    } catch (_) {
      _toast('视频没存下来，再试一次');
    }
  }

  Future<void> _flip() async {
    if (_cams.length < 2 || _recording) return;
    await _open(_index == 0 ? 1 : 0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(child: _preview()),
          // 顶部操作
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () {
                      if (_recording) {
                        _stopRec();
                      } else {
                        Navigator.pop(context);
                      }
                    },
                    icon: const Icon(Icons.close_rounded, color: Colors.white, size: 26),
                  ),
                  const Spacer(),
                  if (_recording)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: Color(0xFFFF4D4F),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${_secs}s / ${maxSeconds}s',
                            style: const TextStyle(color: Colors.white, fontSize: 12.5),
                          ),
                        ],
                      ),
                    ),
                  const Spacer(),
                  IconButton(
                    onPressed: _flip,
                    icon: const Icon(Icons.cameraswitch_rounded, color: Colors.white, size: 24),
                  ),
                ],
              ),
            ),
          ),
          // 底部快门
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 26, top: 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      onTap: _shot,
                      onLongPressStart: (_) => _startRec(),
                      onLongPressEnd: (_) => _stopRec(),
                      child: _shutter(),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _recording ? '松手结束' : '轻点拍照 · 按住录像',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.7),
                        fontSize: 12,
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

  Widget _preview() {
    final c = _c;
    if (c == null || !_ready) {
      return const Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
        ),
      );
    }
    return Center(
      child: ClipRect(
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: c.value.previewSize?.height ?? 720,
            height: c.value.previewSize?.width ?? 1280,
            child: CameraPreview(c),
          ),
        ),
      ),
    );
  }

  Widget _shutter() {
    final progress = _recording ? (_secs / maxSeconds).clamp(0.0, 1.0) : 0.0;
    return SizedBox(
      width: 84,
      height: 84,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 录像进度环
          SizedBox(
            width: 80,
            height: 80,
            child: CircularProgressIndicator(
              value: _recording ? progress : 0,
              strokeWidth: 4,
              backgroundColor: Colors.white.withValues(alpha: 0.22),
              valueColor: const AlwaysStoppedAnimation(kBrand),
            ),
          ),
          Container(
            width: _recording ? 46 : 66,
            height: _recording ? 46 : 66,
            decoration: BoxDecoration(
              color: _recording ? const Color(0xFFFF4D4F) : Colors.white,
              borderRadius: BorderRadius.circular(_recording ? 12 : 33),
              border: Border.all(color: Colors.white, width: 3),
            ),
          ),
        ],
      ),
    );
  }
}