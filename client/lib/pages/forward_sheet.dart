import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/team_avatar.dart';
import '../widgets/user_avatar.dart';
import '../widgets/yx_toast.dart';

/// 转发面板：上面搜人，下面列出最近聊过的对话，点谁就发给谁
Future<void> showForwardSheet(
  BuildContext context,
  AppState app,
  Message message,
) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _ForwardSheet(app: app, message: message),
  );
}

class _ForwardSheet extends StatefulWidget {
  final AppState app;
  final Message message;
  const _ForwardSheet({required this.app, required this.message});

  @override
  State<_ForwardSheet> createState() => _ForwardSheetState();
}

class _ForwardSheetState extends State<_ForwardSheet> {
  final _search = TextEditingController();
  bool _sending = false;
  int? _sendingTo;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Chat> _list() {
    final kw = _search.text.trim().toLowerCase();
    final all = widget.app.chats.where((c) => c.id != 0).toList();
    if (kw.isEmpty) return all;
    return all
        .where((c) =>
            c.title.toLowerCase().contains(kw) ||
            (c.peer?.nickname ?? '').toLowerCase().contains(kw) ||
            (c.peer?.username ?? '').toLowerCase().contains(kw))
        .toList();
  }

  Future<void> _forward(Chat chat) async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _sendingTo = chat.id;
    });
    try {
      final n = await widget.app.forwardMessage(widget.message, [chat.id]);
      if (!mounted) return;
      Navigator.pop(context);
      if (n > 0) {
        yxToast(context, '已转发给「${chat.title}」');
      } else {
        yxToast(context, '转发失败，稍后再试');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sendingTo = null;
      });
      yxToast(context, '转发失败，稍后再试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    final list = _list();
    final insets = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: insets),
      child: Container(
        height: MediaQuery.of(context).size.height * 0.68,
        decoration: BoxDecoration(
          color: Yx.dark(context) ? const Color(0xFF0E1621) : kChatBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Yx.line(context),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
                child: Row(
                  children: [
                    Text(
                      '转发给',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: Yx.fg(context),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(Icons.close_rounded,
                          size: 20, color: Yx.dim(context)),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: Yx.chip(context),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search_rounded,
                          size: 18, color: Yx.dim(context)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _search,
                          style: TextStyle(
                            fontSize: 14,
                            color: Yx.fg(context),
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '搜索好友或群聊',
                            hintStyle: TextStyle(
                              fontSize: 14,
                              color: Yx.dim(context),
                            ),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      if (_search.text.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            _search.clear();
                            setState(() {});
                          },
                          child: Icon(Icons.cancel_rounded,
                              size: 17, color: Yx.dim(context)),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Text(
                          _search.text.trim().isEmpty
                              ? '还没有可以转发的对话'
                              : '没找到这个名字',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: Yx.dim(context),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(10, 2, 10, 12),
                        itemCount: list.length,
                        itemBuilder: (_, i) {
                          final c = list[i];
                          final busy = _sendingTo == c.id;
                          return Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: _sending ? null : () => _forward(c),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 9),
                                child: Row(
                                  children: [
                                    if (c.type == 'broadcast')
                                      const TeamAvatar(size: 42)
                                    else
                                      UserAvatar(
                                        name: c.title,
                                        id: c.peer?.id ?? c.id,
                                        size: 42,
                                        online: c.peer?.online ?? false,
                                        showOnlineDot: false,
                                        avatar: c.peer?.avatar ?? '',
                                      ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            c.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w500,
                                              color: Yx.fg(context),
                                            ),
                                          ),
                                          if (c.type == 'broadcast')
                                            Text(
                                              '公告频道',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: Yx.dim(context),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (busy)
                                      SizedBox(
                                        width: 17,
                                        height: 17,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: dark ? kBrand : kBrandDeep,
                                        ),
                                      )
                                    else
                                      Icon(
                                        Icons.send_rounded,
                                        size: 18,
                                        color: Yx.dim(context)
                                            .withValues(alpha: 0.55),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}