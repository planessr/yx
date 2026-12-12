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
  final _invite = TextEditingController();

  bool _isRegister = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _nick.dispose();
    _invite.dispose();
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
    if (_isRegister && _invite.text.trim().isEmpty) {
      setState(() => _error = '请填写邀请码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_isRegister) {
        await widget.app.register(_user.text, _pass.text, _nick.text,
            invite: _invite.text);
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
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: dark ? kNight : Colors.white,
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
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(24),
                    child: Image.asset(
                      'assets/logo.png',
                      width: 88,
                      height: 88,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Center(
                  child: Text(
                    '萤讯',
                    style: TextStyle(
                      color: Yx.fg(context),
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
                    style: TextStyle(color: Yx.dim(context), fontSize: 14),
                  ),
                ),
                const SizedBox(height: 32),

                _field(
                  controller: _user,
                  hint: '用户名',
                  icon: Icons.person_outline_rounded,
                  dark: dark,
                ),
                const SizedBox(height: 12),
                _field(
                  controller: _pass,
                  hint: '密码',
                  icon: Icons.lock_outline_rounded,
                  dark: dark,
                  obscure: _obscure,
                  suffix: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      color: dark ? Colors.white38 : Colors.black38,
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
                    dark: dark,
                  ),
                  const SizedBox(height: 12),
                  _field(
                    controller: _invite,
                    hint: '邀请码（找管理员要）',
                    icon: Icons.confirmation_number_outlined,
                    dark: dark,
                  ),
                ],

                if (_error != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: dark ? const Color(0xFF3A1D24) : const Color(0xFFFDECEC),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline, color: Color(0xFFFF7A7A), size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _error!,
                            style: TextStyle(
                              color: dark ? const Color(0xFFFF9B9B) : const Color(0xFFC0392B),
                              fontSize: 13,
                            ),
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
                            child: CircularProgressIndicator(strokeWidth: 2, color: kBrandInk),
                          )
                        : Text(
                            _isRegister ? '注册并登录' : '登录',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: kBrandInk,
                            ),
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
                    style: TextStyle(color: Yx.accent(context), fontSize: 14),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: TextButton.icon(
                    onPressed: _busy ? null : _showServerDialog,
                    icon: Icon(Icons.dns_outlined,
                        size: 15, color: Yx.dim(context).withValues(alpha: 0.9)),
                    label: Text(
                      AppState.currentServer.replaceFirst('http://', '').replaceFirst('https://', ''),
                      style: TextStyle(
                        fontSize: 12,
                        color: Yx.dim(context).withValues(alpha: 0.9),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 换服务器：搬到别的机器、换成 IP 直连，都在这里改
  Future<void> _showServerDialog() async {
    final c = TextEditingController(text: AppState.currentServer);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('服务器地址'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('填服务端地址，带端口。例如 http://1.2.3.4:8080',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 10),
            TextField(
              controller: c,
              keyboardType: TextInputType.url,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'http://IP:8080'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (ok != true) return;
    final url = c.text.trim();
    if (url.isEmpty) return;
    await widget.app.setCustomServerEnabled(true);
    await widget.app.setServer(url);
    if (!mounted) return;
    setState(() => _error = null);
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
      style: TextStyle(color: dark ? Colors.white : kBrandInk, fontSize: 15),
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