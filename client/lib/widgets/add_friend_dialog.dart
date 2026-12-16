import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 加好友时填的那句附言：默认「我是」，最多 40 个字
Future<String?> showAddFriendDialog(BuildContext context, String name) {
  return showDialog<String>(
    context: context,
    builder: (_) => _MsgDialog(name: name),
  );
}

class _MsgDialog extends StatefulWidget {
  final String name;
  const _MsgDialog({required this.name});

  @override
  State<_MsgDialog> createState() => _MsgDialogState();
}

class _MsgDialogState extends State<_MsgDialog> {
  final _c = TextEditingController(text: '我是');

  @override
  void initState() {
    super.initState();
    _c.selection = TextSelection.collapsed(offset: _c.text.length);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('加 ${widget.name} 为好友', style: const TextStyle(fontSize: 17)),
      content: TextField(
        controller: _c,
        autofocus: true,
        maxLength: 40,
        maxLines: 2,
        minLines: 1,
        decoration: const InputDecoration(hintText: '说一句，让对方知道你是谁'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_c.text.trim()),
          style: FilledButton.styleFrom(
            backgroundColor: kBrand,
            foregroundColor: const Color(0xFF0E1621),
          ),
          child: const Text('发送'),
        ),
      ],
    );
  }
}
