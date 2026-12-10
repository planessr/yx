import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';

class LoginPage extends StatefulWidget {
  final AppState app;
  const LoginPage({super.key, required this.app});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _nick = TextEditingController();
  final _server = TextEditingController();

  bool _isRegister = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _server.text = widget.app.serverUrl;
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _nick.dispose();
    _server.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = '请填写用户名和密码');
      return;
    }
    if (_isRegister && _nick.text.trim().isEmpty) {
      setState(() => _error = '请填写昵称');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.app.setServer(_server.text);
      if (_isRegister) {
        await widget.app.register(_user.text, _pass.text, _nick.text);
      } else {
        await widget.app.login(_user.text, _pass.text);
      }
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0E1621),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 品牌
                Center(
                  child: Container(
                    width: 88,
                    height: 88,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF37BBFE), Color(0xFF007DBB)],
                      ),
                    ),
                    child: const Icon(Icons.send_rounded, color: Colors.white, size: 42),
                  ),
                ),
                const SizedBox(height: 18),
                const Center(
                  child: Text(
                    '萤讯',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 2,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: Text(
                    _isRegister ? '创建账号，开始聊天' : '欢迎回来',
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 14),
                  ),
                ),
                const SizedBox(height: 32),

                _field(
                  controller: _user,
                  hint: '用户名',
                  icon: Icons.person_outline_rounded,
                  dark: true,
                ),
                const SizedBox(height: 12),
                _field(
                  controller: _pass,
                  hint: '密码',
                  icon: Icons.lock_outline_rounded,
                  dark: true,
                  obscure: _obscure,
                  suffix: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      color: Colors.white38,
                      size: 20,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
                if (_isRegister) ...[
                  const SizedBox(height: 12),
                  _field(
                    controller: _nick,
                    hint: '昵称（别人看到的名字）',
                    icon: Icons.badge_outlined,
                    dark: true,
                  ),
                ],
                const SizedBox(height: 12),
                _field(
                  controller: _server,
                  hint: '服务器地址，如 http://192.168.1.10:8080',
                  icon: Icons.dns_outlined,
                  dark: true,
                  keyboard: TextInputType.url,
                ),

                if (_error != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3A1D24),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline, color: Color(0xFFFF7A7A), size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _error!,
                            style: const TextStyle(color: Color(0xFFFF9B9B), fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 22),
                SizedBox(
                  height: 48,
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: kBrand,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Text(
                            _isRegister ? '注册并登录' : '登录',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                  ),
                ),
                const SizedBox(height: 14),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                            _isRegister = !_isRegister;
                            _error = null;
                          }),
                  child: Text(
                    _isRegister ? '已有账号？直接登录' : '没有账号？注册一个',
                    style: const TextStyle(color: kBrand, fontSize: 14),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool dark = false,
    bool obscure = false,
    Widget? suffix,
    TextInputType? keyboard,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboard,
      style: TextStyle(color: dark ? Colors.white : Colors.black87, fontSize: 15),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: dark ? Colors.white30 : Colors.black38, fontSize: 14),
        prefixIcon: Icon(icon, color: dark ? Colors.white38 : Colors.black38, size: 20),
        suffixIcon: suffix,
        filled: true,
        fillColor: dark ? const Color(0xFF1B2733) : const Color(0xFFF3F5F8),
        contentPadding: const EdgeInsets.symmetric(vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
      ),
      onSubmitted: (_) => _submit(),
    );
  }
}