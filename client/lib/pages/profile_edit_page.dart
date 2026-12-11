import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/user_avatar.dart';

/// 编辑资料：换头像、改昵称、改用户名（一年只能改一次）
class ProfileEditPage extends StatefulWidget {
  final AppState app;
  const ProfileEditPage({super.key, required this.app});

  @override
  State<ProfileEditPage> createState() => _ProfileEditPageState();
}

class _ProfileEditPageState extends State<ProfileEditPage> {
  late final TextEditingController _nick;
  late final TextEditingController _user;
  bool _savingNick = false;
  bool _savingUser = false;
  bool _uploading = false;
  String? _avatarLocal;

  @override
  void initState() {
    super.initState();
    _nick = TextEditingController(text: widget.app.me?.nickname ?? '');
    _user = TextEditingController(text: widget.app.me?.username ?? '');
  }

  @override
  void dispose() {
    _nick.dispose();
    _user.dispose();
    super.dispose();
  }

  void _toast(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> _pickAvatar() async {
    if (_uploading) return;
    XFile? x;
    try {
      x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1024, maxHeight: 1024);
    } catch (_) {
      _toast('打不开相册');
      return;
    }
    if (x == null) return;

    setState(() {
      _uploading = true;
      _avatarLocal = x!.path;
    });
    try {
      File f = File(x.path);
      final small = await widget.app.prepareImage(f);
      if (small != null) f = small;
      final id = await widget.app.api.uploadFile(f);
      await widget.app.updateProfile(avatarMediaId: id);
      if (!mounted) return;
      setState(() => _avatarLocal = null);
      _toast('头像已更新');
    } catch (e) {
      if (!mounted) return;
      setState(() => _avatarLocal = null);
      _toast(e.toString().contains('上传') ? e.toString() : '头像保存失败，稍后再试');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _saveNick() async {
    final n = _nick.text.trim();
    if (n.isEmpty) {
      _toast('昵称不能空着');
      return;
    }
    if (n == widget.app.me?.nickname) {
      _toast('昵称没变');
      return;
    }
    setState(() => _savingNick = true);
    try {
      await widget.app.updateProfile(nickname: n);
      _toast('昵称已更新');
    } catch (e) {
      _toast('保存失败，稍后再试');
    } finally {
      if (mounted) setState(() => _savingNick = false);
    }
  }

  Future<void> _saveUsername() async {
    final u = _user.text.trim();
    if (u.isEmpty) {
      _toast('用户名不能空着');
      return;
    }
    if (u == widget.app.me?.username) {
      _toast('用户名没变');
      return;
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('改用户名？', style: TextStyle(fontSize: 17)),
        content: const Text('用户名一年只能改一次，改完要等满一年才能再改，确定吗？',
            style: TextStyle(fontSize: 14, height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('再想想')),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(backgroundColor: kBrand, foregroundColor: const Color(0xFF0E1621)),
            child: const Text('确定改'),
          ),
        ],
      ),
    );
    if (sure != true) return;

    setState(() => _savingUser = true);
    try {
      await widget.app.updateUsername(u);
      _toast('用户名已更新');
    } catch (e) {
      final s = e.toString().replaceAll('ApiException: ', '');
      _toast(s.isEmpty ? '改不了，稍后再试' : s);
    } finally {
      if (mounted) setState(() => _savingUser = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.app,
      builder: (context, _) {
    final me = widget.app.me;
    return Scaffold(
      appBar: AppBar(title: const Text('编辑资料')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 30),
        children: [
          Center(
            child: GestureDetector(
              onTap: _pickAvatar,
              child: Stack(
                children: [
                  _avatarLocal != null
                      ? ClipOval(
                          child: Image.file(File(_avatarLocal!),
                              width: 88, height: 88, fit: BoxFit.cover))
                      : UserAvatar(
                          name: me?.nickname ?? '?',
                          id: me?.id ?? 0,
                          size: 88,
                          avatar: me?.avatar ?? '',
                        ),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: kBrand,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                      child: _uploading
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0E1621)),
                            )
                          : const Icon(Icons.camera_alt_rounded, size: 14, color: Color(0xFF0E1621)),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Center(
            child: Text(
              _uploading ? '正在上传…' : '点头像换一张',
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF9AA3AF)),
            ),
          ),
          const SizedBox(height: 26),
          const _Label('昵称'),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _nick,
                  maxLength: 20,
                  decoration: const InputDecoration(
                    hintText: '别人看到的名字',
                    counterText: '',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _savingNick ? null : _saveNick,
                style: FilledButton.styleFrom(
                  backgroundColor: kBrand,
                  foregroundColor: const Color(0xFF0E1621),
                  minimumSize: const Size(0, 46),
                ),
                child: _savingNick
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('保存'),
              ),
            ],
          ),
          const SizedBox(height: 22),
          const _Label('用户名'),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _user,
                  maxLength: 32,
                  decoration: const InputDecoration(
                    hintText: '字母、数字、下划线',
                    counterText: '',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _savingUser ? null : _saveUsername,
                style: FilledButton.styleFrom(
                  backgroundColor: kBrand,
                  foregroundColor: const Color(0xFF0E1621),
                  minimumSize: const Size(0, 46),
                ),
                child: _savingUser
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('保存'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '用户名是别人加你时要搜的那个，一年只能改一次。',
            style: TextStyle(fontSize: 12.5, color: Color(0xFF9AA3AF), height: 1.5),
          ),
        ],
      ),
    );
      },
    );
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFF6B7280))),
      );
}