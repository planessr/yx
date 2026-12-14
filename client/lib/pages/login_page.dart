import 'package:flutter/material.dart';

import '../core/account_book.dart';
import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/user_avatar.dart';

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
                    _isRegister ? '创建账号，开始聊天' : '总有属于自己的光在等你',
                    style: TextStyle(
                      color: Yx.dim(context),
                      fontSize: 13.5,
                      letterSpacing: _isRegister ? 0 : 0.6,
                    ),
                  ),
                ),
                const SizedBox(height: 28),

                // 本机记着的账号：点头像直接进，不用再敲密码
                if (widget.app.savedAccounts.isNotEmpty) ...[
                  _savedAccounts(dark),
                  const SizedBox(height: 22),
                  Row(children: [
                    Expanded(child: Divider(color: dark ? Colors.white12 : Colors.black12)),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Text('其他账号登录',
                          style: TextStyle(color: Yx.dim(context), fontSize: 12)),
                    ),
                    Expanded(child: Divider(color: dark ? Colors.white12 : Colors.black12)),
                  ]),
                  const SizedBox(height: 18),
                ],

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
              ],
            ),
          ),
        ),
      ),
    );
  }



  /// 本机记住的账号：头像一排，点一下就用存着的凭证登录；
  /// 不想留了就往左滑，滑块上写着「移除」，比长按好发现
  Widget _savedAccounts(bool dark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final a in widget.app.savedAccounts)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Dismissible(
              key: ValueKey('account_${a.id}'),
              direction: DismissDirection.endToStart,
              dismissThresholds: const {DismissDirection.endToStart: 0.32},
              background: Container(
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.only(right: 18),
                decoration: BoxDecoration(
                  color: const Color(0xFFE05B5B),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.delete_outline_rounded,
                        color: Colors.white, size: 20),
                    SizedBox(width: 6),
                    Text('移除',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              confirmDismiss: (_) => _confirmForget(a),
              onDismissed: (_) {},
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _busy ? null : () => _enter(a),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: dark ? const Color(0xFF1B2733) : const Color(0xFFF3F5F8),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      _avatarOf(a, dark),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              a.shownName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Yx.fg(context),
                                fontSize: 15.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              a.ready ? '点一下直接进入' : '需要重新输入密码',
                              style: TextStyle(
                                color: a.ready ? Yx.accent(context) : Yx.dim(context),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded,
                          color: dark ? Colors.white24 : Colors.black26),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (widget.app.savedAccounts.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '不想留的账号，向左滑动就能移除',
              style: TextStyle(fontSize: 11.5, color: Yx.dim(context)),
            ),
          ),
      ],
    );
  }

  Widget _avatarOf(SavedAccount a, bool dark) {
    // 没设头像的账号就不占位置，设了的照真实头像显示
    if (a.avatar.trim().isEmpty) return const SizedBox(width: 0);
    return UserAvatar(
      name: a.shownName,
      id: a.id,
      size: 44,
      avatar: a.avatar,
      blankWhenNoAvatar: true,
    );
  }

  Future<void> _enter(SavedAccount a) async {
    FocusScope.of(context).unfocus();
    if (!a.ready) {
      // 凭证没了：把用户名填好，让他补个密码
      setState(() {
        _user.text = a.username;
        _pass.clear();
        _error = '这个账号需要重新输入密码';
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.app.loginWithSaved(a);
      if (!ok && mounted) {
        setState(() {
          _busy = false;
          _user.text = a.username;
          _error = '登录已失效，请输入密码重新登录';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted && widget.app.loggedIn) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmForget(SavedAccount a) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从这台手机移除？'),
        content: Text('「${a.shownName}」的登录信息会一起清掉，下次要重新输密码。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除', style: TextStyle(color: Color(0xFFE05B5B))),
          ),
        ],
      ),
    );
    if (sure == true) {
      await widget.app.forgetAccount(a.id);
      if (mounted) setState(() {});
    }
    return sure == true;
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