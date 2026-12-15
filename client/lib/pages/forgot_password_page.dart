import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/yx_toast.dart';

/// 忘记密码：邮箱验证码 + 新密码，成功后所有设备都要重新登录
class ForgotPasswordPage extends StatefulWidget {
  final AppState app;
  const ForgotPasswordPage({super.key, required this.app});

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _pass = TextEditingController();
  final _pass2 = TextEditingController();
  bool _busy = false;
  bool _sending = false;
  bool _obscure = true;
  int _countdown = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _code.dispose();
    _pass.dispose();
    _pass2.dispose();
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

  Future<void> _send() async {
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      _toast('先填注册时用的邮箱');
      return;
    }
    if (_sending || _countdown > 0) return;
    setState(() => _sending = true);
    try {
      await widget.app.api.sendEmailCode(email, 'reset');
      _startCountdown();
      // 服务端故意不告诉这个邮箱有没有注册，这里也跟着统一话术
      _toast('如果这个邮箱注册过，验证码已经发出');
    } catch (e) {
      _toast(e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (_email.text.trim().isEmpty || _code.text.trim().isEmpty) {
      _toast('邮箱和验证码都要填');
      return;
    }
    if (_pass.text.length < 6) {
      _toast('新密码至少 6 位');
      return;
    }
    if (_pass.text != _pass2.text) {
      _toast('两次输入的新密码不一样');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.app.api.resetPassword(
        _email.text.trim(),
        _code.text.trim(),
        _pass.text,
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('密码已重置'),
          content: const Text('所有设备都已退出登录，用新密码重新登录就行。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      _toast(e.toString().replaceAll('ApiException: ', ''));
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
    return Scaffold(
      appBar: AppBar(title: const Text('找回密码')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 30),
        children: [
          Text(
            '填注册时绑定的邮箱，收验证码后设个新密码。没绑邮箱的老账号只能找管理员重置。',
            style: TextStyle(color: Yx.dim(context), fontSize: 13, height: 1.7),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              hintText: '注册邮箱',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _code,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    hintText: '验证码',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 46,
                child: OutlinedButton(
                  onPressed: (_sending || _countdown > 0) ? null : _send,
                  child: Text(
                    _countdown > 0 ? '${_countdown}s' : '获取验证码',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _pass,
            obscureText: _obscure,
            decoration: InputDecoration(
              hintText: '新密码（至少 6 位）',
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _pass2,
            obscureText: true,
            decoration: const InputDecoration(
              hintText: '再输一次新密码',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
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
                : const Text('重置密码'),
          ),
        ],
      ),
    );
  }
}
