import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/user_avatar.dart';
import '../widgets/yx_toast.dart';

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
  late final TextEditingController _age;
  late final TextEditingController _region;
  late final TextEditingController _poke;
  bool _savingNick = false;
  bool _savingUser = false;
  bool _savingExtra = false;
  bool _uploading = false;
  String? _avatarLocal;
  String _gender = '';

  @override
  void initState() {
    super.initState();
    _nick = TextEditingController(text: widget.app.me?.nickname ?? '');
    _user = TextEditingController(text: widget.app.me?.username ?? '');
    final me = widget.app.me;
    _age = TextEditingController(text: (me?.age ?? 0) > 0 ? '${me!.age}' : '');
    _region = TextEditingController(text: me?.region ?? '');
    _poke = TextEditingController(text: me?.pokeSuffix ?? '');
    _gender = me?.gender ?? '';
  }

  @override
  void dispose() {
    _nick.dispose();
    _user.dispose();
    _age.dispose();
    _region.dispose();
    _poke.dispose();
    super.dispose();
  }

  Widget _genderChip(String value, String label) {
    final on = _gender == value;
    return ChoiceChip(
      label: Text(label),
      selected: on,
      onSelected: (_) => setState(() => _gender = value),
      selectedColor: kBrand,
      labelStyle: TextStyle(
        fontSize: 13,
        color: on ? const Color(0xFF0E1621) : Yx.dim(context),
        fontWeight: on ? FontWeight.w600 : FontWeight.w400,
      ),
      showCheckmark: false,
    );
  }

  void _toast(String s) {
    if (!mounted) return;
    yxToast(context, s);
  }

  Future<void> _pickAvatar() async {
    if (_uploading) return;
    XFile? x;
    try {
      x = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
      );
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
      await widget.app.uploadAvatar(f);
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

  /// 年龄、地区、性别一起存：资料卡上就显示这几项，留空就是不展示
  Future<void> _saveExtra() async {
    final ageText = _age.text.trim();
    var age = 0;
    if (ageText.isNotEmpty) {
      age = int.tryParse(ageText) ?? -1;
      if (age < 1 || age > 120) {
        _toast('年龄填 1 到 120 之间的数字，不填就留空');
        return;
      }
    }
    final region = _region.text.trim();
    if (region.length > 40) {
      _toast('地区写短一点（40 字以内）');
      return;
    }
    setState(() => _savingExtra = true);
    try {
      await widget.app.updateProfile(
        age: age,
        region: region,
        pokeSuffix: _poke.text.trim(),
        gender: _gender,
      );
      _toast('资料卡已更新');
    } catch (e) {
      _toast('保存失败，稍后再试');
    } finally {
      if (mounted) setState(() => _savingExtra = false);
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
        content: const Text(
          '用户名一年只能改一次，改完要等满一年才能再改，确定吗？',
          style: TextStyle(fontSize: 14, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('再想想'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: const Color(0xFF0E1621),
            ),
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
                              child: Image.file(
                                File(_avatarLocal!),
                                width: 88,
                                height: 88,
                                fit: BoxFit.cover,
                              ),
                            )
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
                            color: Yx.accent(context),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                          child: _uploading
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Color(0xFF0E1621),
                                  ),
                                )
                              : const Icon(
                                  Icons.camera_alt_rounded,
                                  size: 14,
                                  color: Color(0xFF0E1621),
                                ),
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
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF9AA3AF),
                  ),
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
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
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
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('保存'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                '用户名是别人加你时要搜的那个，一年只能改一次。',
                style: TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFF9AA3AF),
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 26),
              const _Label('资料卡'),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
                decoration: BoxDecoration(
                  color: Yx.card(context),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Yx.line(context)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '性别',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF8A939F),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        _genderChip('', '不填'),
                        _genderChip('male', '男'),
                        _genderChip('female', '女'),
                        _genderChip('secret', '保密'),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '年龄',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF8A939F),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _age,
                      keyboardType: TextInputType.number,
                      maxLength: 3,
                      decoration: const InputDecoration(
                        hintText: '不填就不显示',
                        counterText: '',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '地区',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF8A939F),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _region,
                      maxLength: 40,
                      decoration: const InputDecoration(
                        hintText: '例如：四川 成都',
                        counterText: '',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '拍一拍',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF8A939F),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _poke,
                      maxLength: 20,
                      decoration: const InputDecoration(
                        hintText: '例如：萤火虫翅膀',
                        helperText: '别人双击你头像时显示「拍了拍 我的萤火虫翅膀」',
                        counterText: '',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _savingExtra ? null : _saveExtra,
                        style: FilledButton.styleFrom(
                          backgroundColor: kBrand,
                          foregroundColor: const Color(0xFF0E1621),
                          minimumSize: const Size(0, 46),
                        ),
                        child: _savingExtra
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('保存资料卡'),
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Text(
                        '这几项会显示在别人点开你资料时的卡片上，留空就不显示',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Color(0xFF9AA3AF),
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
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
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: Yx.dim(context),
      ),
    ),
  );
}
