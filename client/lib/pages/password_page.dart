import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/yx_toast.dart';

/// 改密码：绑了邮箱就走邮箱验证码，没绑的老账号还是验旧密码
class PasswordPage extends StatefulWidget {
  final AppState app;
  const PasswordPage({super.key, required this.app});

  @override
  State<PasswordPage> createState() => _PasswordPageState();
}

class _PasswordPageState extends State<PasswordPage> {
  final _old = TextEditingController();
  final _code = TextEditingController();
  final _new1 = TextEditingController();
  final _new2 = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  bool _sending = false;
  int _countdown = 0;
  Timer? _timer;

  bool get _byEmail => widget.app.me?.emailBound == true;

  @override
  void dispose() {
    _timer?.cancel();
    _old.dispose();
    _code.dispose();
    _new1.dispose();
    _new2.dispose();
    super.dispose();
  }

  void _startCountdown() {
    setState(() => _countdown = 60);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_countdown <= 1) {
        t.cancel();
        setState(() => _countdown = 0);
      } else {
        setState(() => _countdown--);
      }
    });
  }

  Future<void> _sendCode() async {
    if (_sending || _countdown > 0) return;
    setState(() => _sending = true);
    try {
      await widget.app.api.sendMyEmailCode('password');
      _startCountdown();
      _toast('验证码已发到 ${widget.app.me?.email ?? '你的邮箱'}');
    } catch (e) {
      _toast(e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (_byEmail && _code.text.trim().isEmpty) {
      _toast('请填写邮箱验证码');
      return;
    }
    if (!_byEmail && _old.text.isEmpty) {
      _toast('请填写当前密码');
      return;
    }
    if (_new1.text.length < 6) {
      _toast('新密码至少 6 位');
      return;
    }
    if (_new1.text != _new2.text) {
      _toast('两次输入的新密码不一样');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.app.api.changePassword(
        code: _byEmail ? _code.text.trim() : '',
        oldPassword: _byEmail ? '' : _old.text,
        newPassword: _new1.text,
      );
      if (!mounted) return;
      _toast('密码已改，下次登录用新密码');
      Navigator.of(context).pop();
    } catch (e) {
      final s = e.toString().replaceAll('ApiException: ', '');
      _toast(s.isEmpty ? '改不了，稍后再试' : s);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String s) {
    if (!mounted || s.isEmpty) return;
    yxToast(context, s);
  }

  @override
  Widget build(BuildContext context) {
    final email = widget.app.me?.email ?? '';
    return Scaffold(
      appBar: AppBar(title: const Text('修改密码')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 30),
        children: [
          Text(
            _byEmail ? '为了确认是你本人，验证码会发到 $email' : '这个账号还没绑定邮箱，先用当前密码验证',
            style: TextStyle(color: Yx.dim(context), fontSize: 13, height: 1.6),
          ),
          const SizedBox(height: 18),
          if (_byEmail) ...[
            Row(
              children: [
                Expanded(
                  child: _field(
                    _code,
                    '邮箱验证码',
                    false,
                    keyboard: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  height: 46,
                  child: OutlinedButton(
                    onPressed: (_sending || _countdown > 0) ? null : _sendCode,
                    child: Text(
                      _countdown > 0 ? '${_countdown}s' : '获取验证码',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
              ],
            ),
          ] else ...[
            _field(_old, '当前密码', true),
          ],
          const SizedBox(height: 14),
          _field(_new1, '新密码（至少 6 位）', true),
          const SizedBox(height: 14),
          _field(_new2, '再输一次新密码', false),
          const SizedBox(height: 26),
          FilledButton(
            onPressed: _busy ? null : _submit,
            style: FilledButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: const Color(0xFF0E1621),
              minimumSize: const Size.fromHeight(48),
            ),
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('确认修改'),
          ),
        ],
      ),
    );
  }

  Widget _field(
    TextEditingController c,
    String hint,
    bool secret, {
    TextInputType? keyboard,
  }) {
    return TextField(
      controller: c,
      obscureText: secret ? _obscure : false,
      keyboardType: keyboard,
      decoration: InputDecoration(
        hintText: hint,
        border: const OutlineInputBorder(),
        isDense: true,
        suffixIcon: secret
            ? IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              )
            : null,
      ),
    );
  }
}
