import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';

/// 改密码：先验旧密码
class PasswordPage extends StatefulWidget {
  final AppState app;
  const PasswordPage({super.key, required this.app});

  @override
  State<PasswordPage> createState() => _PasswordPageState();
}

class _PasswordPageState extends State<PasswordPage> {
  final _old = TextEditingController();
  final _new1 = TextEditingController();
  final _new2 = TextEditingController();
  bool _busy = false;
  bool _obscure = true;

  @override
  void dispose() {
    _old.dispose();
    _new1.dispose();
    _new2.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (_old.text.isEmpty || _new1.text.isEmpty) {
      _toast('旧密码和新密码都要填');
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
      await widget.app.api.changePassword(_old.text, _new1.text);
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
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('修改密码')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 30),
        children: [
          _field(_old, '旧密码', false),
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
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('确认修改'),
          ),
        ],
      ),
    );
  }

  Widget _field(TextEditingController c, String hint, bool first) {
    return TextField(
      controller: c,
      obscureText: first ? _obscure : true,
      decoration: InputDecoration(
        hintText: hint,
        border: const OutlineInputBorder(),
        isDense: true,
        suffixIcon: first
            ? IconButton(
                icon: Icon(_obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
                onPressed: () => setState(() => _obscure = !_obscure),
              )
            : null,
      ),
    );
  }
}
