import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/yx_toast.dart';
import 'image_viewer_page.dart';
import 'video_player_page.dart';

/// 聊天记录：一处放两件事——搜历史消息，翻图片 / 视频 / 文件。
/// 入口在聊天右上角那张卡片里。
class ChatHistoryPage extends StatefulWidget {
  final AppState app;
  final Chat chat;
  const ChatHistoryPage({super.key, required this.app, required this.chat});

  @override
  State<ChatHistoryPage> createState() => _ChatHistoryPageState();
}

class _ChatHistoryPageState extends State<ChatHistoryPage> {
  final _q = TextEditingController();
  Timer? _debounce;

  bool _searching = false;
  bool _searched = false;
  List<Message> _hits = const [];

  static const _kinds = ['image', 'video', 'file'];
  static const _kindNames = {'image': '图片', 'video': '视频', 'file': '文件'};
  int _tab = 0;

  final Map<String, List<Message>> _media = {};
  final Map<String, bool> _more = {};
  final Map<String, bool> _loading = {};
  final Set<int> _opening = {};

  @override
  void initState() {
    super.initState();
    _q.addListener(_onQuery);
    _loadMedia(_kinds[_tab]);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _q.removeListener(_onQuery);
    _q.dispose();
    super.dispose();
  }

  String get _chatTitle => widget.chat.title;

  void _onQuery() {
    _debounce?.cancel();
    final text = _q.text.trim();
    if (text.isEmpty) {
      setState(() {
        _hits = const [];
        _searched = false;
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(text));
  }

  Future<void> _search(String text) async {
    try {
      final r = await widget.app.api.searchMessages(widget.chat.id, text);
      if (!mounted || _q.text.trim() != text) return;
      setState(() {
        _hits = r.messages;
        _searched = true;
        _searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _hits = const [];
        _searched = true;
        _searching = false;
      });
      yxToast(
        context,
        e.toString().replaceFirst('ApiException: ', ''),
        lift: 120,
      );
    }
  }

  Future<void> _loadMedia(String kind, {bool more = false}) async {
    if (_loading[kind] == true) return;
    if (more && _more[kind] != true) return;
    final list = _media[kind] ??= <Message>[];
    _loading[kind] = true;
    if (mounted) setState(() {});
    try {
      final r = await widget.app.api.chatMedia(
        widget.chat.id,
        kind: kind,
        beforeId: more && list.isNotEmpty ? list.last.id : 0,
      );
      if (!mounted) return;
      setState(() {
        if (more) {
          for (final m in r.messages) {
            if (!list.any((x) => x.id == m.id)) list.add(m);
          }
        } else {
          list
            ..clear()
            ..addAll(r.messages);
        }
        _more[kind] = r.hasMore;
      });
      // 图片先排队取缩略图，滚起来才不是一片灰块
      if (kind == 'image') {
        for (final m in r.messages) {
          widget.app.ensureThumb(m);
        }
      }
    } catch (e) {
      if (!mounted) return;
      yxToast(
        context,
        e.toString().replaceFirst('ApiException: ', ''),
        lift: 120,
      );
    } finally {
      _loading[kind] = false;
      if (mounted) setState(() {});
    }
  }

  // ===== 打开附件 =====

  Future<void> _openImage(Message m) async {
    final cached = widget.app.mediaPathOf(m.media);
    if (cached != null) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              ImageViewerPage(filePath: cached, heroTag: 'h_${m.id}'),
        ),
      );
      return;
    }
    if (widget.app.mediaGone(m.media)) {
      yxToast(context, '图片已过期，看不了了', lift: 120);
      return;
    }
    if (!_opening.add(m.id)) return;
    final p = await widget.app.ensureMedia(m, retry: true);
    _opening.remove(m.id);
    if (!mounted) return;
    if (p == null) {
      yxToast(context, '图片没取下来，稍后再点', lift: 120);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ImageViewerPage(filePath: p, heroTag: 'h_${m.id}'),
      ),
    );
  }

  Future<void> _openVideo(Message m) async {
    final cached = widget.app.mediaPathOf(m.media);
    if (cached != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => VideoPlayerPage(filePath: cached)),
      );
      return;
    }
    if (widget.app.mediaGone(m.media)) {
      yxToast(context, '视频已过期，只能看封面了', lift: 120);
      return;
    }
    if (!_opening.add(m.id)) return;
    final p = await widget.app.ensureMedia(m, retry: true);
    _opening.remove(m.id);
    if (!mounted) return;
    if (p == null) {
      yxToast(context, '视频没取下来，稍后再点', lift: 120);
      return;
    }
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => VideoPlayerPage(filePath: p)));
  }

  Future<void> _openFile(Message m) async {
    final media = m.media;
    if (media == null || media.id <= 0) return;
    var p = widget.app.mediaPathOf(media);
    if (p == null) {
      yxToast(context, '正在下载…', lift: 120);
      p = await widget.app.ensureMedia(m, retry: true);
      if (!mounted) return;
      if (p == null) {
        final why = widget.app.lastError;
        yxToast(
          context,
          why == null || why.isEmpty ? '下载失败，稍后再试' : why,
          lift: 120,
        );
        return;
      }
    }
    final name = media.name.isNotEmpty
        ? media.name
        : (widget.app.mediaMetaOf(media.id)?['name'] as String? ?? '');
    final ok = await NativeBridge.openFile(p, _mimeOf(name));
    if (!ok && mounted) yxToast(context, '这台手机打不开这种文件', lift: 120);
  }

  // ===== 小工具 =====

  static String _mimeOf(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    switch (ext) {
      case 'pdf':
        return 'application/pdf';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'gif':
        return 'image/gif';
      case 'mp4':
        return 'video/mp4';
      case 'mp3':
        return 'audio/mpeg';
      case 'm4a':
        return 'audio/mp4';
      case 'txt':
        return 'text/plain';
      case 'zip':
        return 'application/zip';
      case 'doc':
        return 'application/msword';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'xls':
        return 'application/vnd.ms-excel';
      case 'xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'ppt':
        return 'application/vnd.ms-powerpoint';
      case 'pptx':
        return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      case 'apk':
        return 'application/vnd.android.package-archive';
      default:
        return 'application/octet-stream';
    }
  }

  static String _size(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  static String _when(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hm =
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return '今天 $hm';
    }
    final y = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(const Duration(days: 1));
    if (d.year == y.year && d.month == y.month && d.day == y.day) {
      return '昨天 $hm';
    }
    if (d.year == now.year) {
      return '${d.month}月${d.day}日 $hm';
    }
    return '${d.year}/${d.month}/${d.day} $hm';
  }

  String _who(Message m) => m.senderId == widget.app.me?.id ? '我' : _chatTitle;

  IconData _fileIcon(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'].contains(ext)) {
      return Icons.image_rounded;
    }
    if (['mp4', 'mov', 'mkv', 'avi'].contains(ext)) {
      return Icons.movie_rounded;
    }
    if (['mp3', 'm4a', 'wav', 'amr', 'aac'].contains(ext)) {
      return Icons.audiotrack_rounded;
    }
    if (['zip', 'rar', '7z'].contains(ext)) return Icons.folder_zip_rounded;
    if (['pdf'].contains(ext)) return Icons.picture_as_pdf_rounded;
    if (['doc', 'docx'].contains(ext)) return Icons.description_rounded;
    if (['xls', 'xlsx'].contains(ext)) return Icons.table_chart_rounded;
    if (['ppt', 'pptx'].contains(ext)) return Icons.slideshow_rounded;
    if (ext == 'apk') return Icons.android_rounded;
    return Icons.insert_drive_file_rounded;
  }

  // ===== 界面 =====

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    final searching = _q.text.trim().isNotEmpty;
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF0B1119) : kChatBg,
      appBar: AppBar(
        title: const Text('聊天记录'),
        titleTextStyle: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: Yx.fg(context),
        ),
        iconTheme: IconThemeData(color: Yx.fg(context)),
        backgroundColor: dark ? const Color(0xFF0B1119) : kChatBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: Yx.chip(context),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, size: 19, color: Yx.dim(context)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _q,
                      style: TextStyle(fontSize: 14.5, color: Yx.fg(context)),
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: '搜索聊天记录',
                        hintStyle: TextStyle(
                          fontSize: 14.5,
                          color: Yx.dim(context),
                        ),
                      ),
                    ),
                  ),
                  if (searching) ...[
                    if (_searching)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Yx.accent(context),
                        ),
                      ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () => _q.clear(),
                      child: Icon(
                        Icons.cancel_rounded,
                        size: 17,
                        color: Yx.dim(context),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (searching)
            Expanded(child: _searchResult())
          else ...[
            _kindBar(),
            Expanded(child: _mediaBody()),
          ],
        ],
      ),
    );
  }

  Widget _kindBar() {
    final dark = Yx.dark(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      child: Container(
        height: 38,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: Yx.chip(context),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          children: [
            for (var i = 0; i < _kinds.length; i++)
              Expanded(
                child: GestureDetector(
                  onTap: () {
                    if (_tab == i) return;
                    setState(() => _tab = i);
                    if (_media[_kinds[i]] == null) _loadMedia(_kinds[i]);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    decoration: BoxDecoration(
                      color: _tab == i
                          ? (dark ? const Color(0xFF27351A) : Colors.white)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _kindNames[_kinds[i]]!,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: _tab == i
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: _tab == i ? Yx.accent(context) : Yx.dim(context),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _mediaBody() {
    final kind = _kinds[_tab];
    final list = _media[kind] ?? const <Message>[];
    final loading = _loading[kind] == true;
    if (list.isEmpty) {
      if (loading) {
        return const Center(child: CircularProgressIndicator(strokeWidth: 2));
      }
      return _empty('这个会话还没有${_kindNames[kind]}');
    }
    if (kind == 'image') {
      return NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.pixels > n.metrics.maxScrollExtent - 400) {
            _loadMedia('image', more: true);
          }
          return false;
        },
        child: GridView.builder(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
          ),
          itemCount: list.length + (loading && _more['image'] == true ? 3 : 0),
          itemBuilder: (c, i) {
            if (i >= list.length) return _gridSkeleton();
            final m = list[i];
            return GestureDetector(
              onTap: () => _openImage(m),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: _thumb(m),
              ),
            );
          },
        ),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels > n.metrics.maxScrollExtent - 300) {
          _loadMedia(kind, more: true);
        }
        return false;
      },
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 20),
        itemCount: list.length + (loading && _more[kind] == true ? 1 : 0),
        separatorBuilder: (_, _) => Divider(height: 1, color: Yx.line(context)),
        itemBuilder: (c, i) {
          if (i >= list.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
          final m = list[i];
          return kind == 'video' ? _videoTile(m) : _fileTile(m);
        },
      ),
    );
  }

  Widget _gridSkeleton() {
    return Container(
      decoration: BoxDecoration(
        color: Yx.chip(context),
        borderRadius: BorderRadius.circular(8),
      ),
    );
  }

  Widget _thumb(Message m) {
    final path = widget.app.thumbPathOf(m.media);
    if (path != null) {
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        errorBuilder: (c, e, s) => _thumbFallback(m),
      );
    }
    widget.app.ensureThumb(m);
    return _thumbFallback(m);
  }

  Widget _thumbFallback(Message m) {
    return Container(
      color: Yx.chip(context),
      alignment: Alignment.center,
      child: Icon(
        widget.app.mediaGone(m.media)
            ? Icons.timer_off_rounded
            : Icons.image_rounded,
        size: 22,
        color: Yx.dim(context),
      ),
    );
  }

  Widget _videoTile(Message m) {
    final media = m.media;
    final dur = media?.duration ?? 0;
    final thumb = widget.app.thumbPathOf(media);
    if (thumb == null && media != null) widget.app.ensureThumb(m);
    return InkWell(
      onTap: () => _openVideo(m),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 64,
                height: 48,
                child: thumb == null
                    ? Container(
                        color: Yx.chip(context),
                        child: Icon(
                          Icons.movie_rounded,
                          size: 20,
                          color: Yx.dim(context),
                        ),
                      )
                    : Image.file(
                        File(thumb),
                        fit: BoxFit.cover,
                        errorBuilder: (c, e, s) => Container(
                          color: Yx.chip(context),
                          child: Icon(
                            Icons.movie_rounded,
                            size: 20,
                            color: Yx.dim(context),
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '视频${dur > 0 ? ' · ${_dur(dur)}' : ''}',
                    style: TextStyle(fontSize: 14.5, color: Yx.fg(context)),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${_who(m)} · ${_when(m.createdAt)}',
                    style: TextStyle(fontSize: 12, color: Yx.dim(context)),
                  ),
                ],
              ),
            ),
            Icon(Icons.play_circle_outline_rounded, color: Yx.dim(context)),
          ],
        ),
      ),
    );
  }

  Widget _fileTile(Message m) {
    final media = m.media;
    var name = media?.name ?? '';
    final meta = media == null ? null : widget.app.mediaMetaOf(media.id);
    if (name.isEmpty) name = (meta?['name'] as String?) ?? '';
    if (name.isEmpty && media != null) widget.app.ensureMediaMeta(media);
    final size = (media?.size ?? 0) > 0
        ? media!.size
        : ((meta?['size'] as num?)?.toInt() ?? 0);
    final downloading = media != null && widget.app.isDownloading(media.id);
    return InkWell(
      onTap: () => _openFile(m),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: Yx.chip(context),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(_fileIcon(name), size: 21, color: Yx.accent(context)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name.isEmpty ? '文件' : name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, color: Yx.fg(context)),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      _who(m),
                      _when(m.createdAt),
                      _size(size),
                      if (downloading) '下载中',
                    ].where((e) => e.isNotEmpty).join(' · '),
                    style: TextStyle(fontSize: 12, color: Yx.dim(context)),
                  ),
                ],
              ),
            ),
            if (downloading)
              SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Yx.accent(context),
                ),
              )
            else
              Icon(Icons.download_rounded, size: 19, color: Yx.dim(context)),
          ],
        ),
      ),
    );
  }

  Widget _searchResult() {
    final q = _q.text.trim();
    if (_hits.isEmpty) {
      if (!_searched) {
        return const Center(child: CircularProgressIndicator(strokeWidth: 2));
      }
      return _empty('没找到「$q」');
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 24),
      itemCount: _hits.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: Yx.line(context)),
      itemBuilder: (c, i) {
        final m = _hits[i];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    _who(m),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Yx.accent(context),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _when(m.createdAt),
                    style: TextStyle(fontSize: 12, color: Yx.dim(context)),
                  ),
                  if (m.type == 'file') ...[
                    const SizedBox(width: 8),
                    Icon(
                      Icons.insert_drive_file_rounded,
                      size: 13,
                      color: Yx.dim(context),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              _highlight(
                m.type == 'file'
                    ? (m.media?.name.isNotEmpty == true ? m.media!.name : '文件')
                    : m.text,
                q,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _highlight(String text, String q) {
    final lower = text.toLowerCase();
    final key = q.toLowerCase();
    final spans = <TextSpan>[];
    var start = 0;
    while (true) {
      final i = lower.indexOf(key, start);
      if (i < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (i > start) spans.add(TextSpan(text: text.substring(start, i)));
      spans.add(
        TextSpan(
          text: text.substring(i, i + key.length),
          style: TextStyle(
            color: Yx.accent(context),
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      start = i + key.length;
    }
    return RichText(
      text: TextSpan(
        style: TextStyle(fontSize: 14.5, height: 1.4, color: Yx.fg(context)),
        children: spans,
      ),
    );
  }

  Widget _empty(String text) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off_rounded, size: 34, color: Yx.dim(context)),
          const SizedBox(height: 10),
          Text(text, style: TextStyle(fontSize: 13.5, color: Yx.dim(context))),
        ],
      ),
    );
  }

  static String _dur(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}
