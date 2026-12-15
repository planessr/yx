import 'dart:async';

import 'package:flutter/material.dart';

import '../core/account_book.dart';
import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/user_avatar.dart';
import 'forgot_password_page.dart';

/// 登录页三种玩法：密码登录、邮箱验证码登录、注册
enum _Mode { password, code, register }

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
  final _email = TextEditingController();
  final _code = TextEditingController();

  _Mode _mode = _Mode.password;
  bool _busy = false;
  bool _obscure = true;
  bool _sending = false;
  int _countdown = 0;
  Timer? _timer;
  String? _error;

  /// 邀请码是不是必须填，从服务端读；读不到就按必须填处理
  bool _inviteRequired = true;
  bool _mailReady = true;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    try {
      final c = await widget.app.authConfig();
      if (!mounted) return;
      setState(() {
        _inviteRequired = c['invite_required'] != false;
        _mailReady = c['mail_ready'] != false;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer?.cancel();
    _user.dispose();
    _pass.dispose();
    _nick.dispose();
    _invite.dispose();
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  bool get _isRegister => _mode == _Mode.register;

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
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = '先填邮箱，验证码要发到这个邮箱');
      return;
    }
    if (_sending || _countdown > 0) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.app.api.sendEmailCode(
        email,
        _isRegister ? 'register' : 'login',
      );
      if (!mounted) return;
      _startCountdown();
    } catch (e) {
      if (mounted)
        setState(() => _error = e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (_mode == _Mode.code || _isRegister) {
      if (_email.text.trim().isEmpty || !_email.text.contains('@')) {
        setState(() => _error = '请填写邮箱地址');
        return;
      }
      if (_code.text.trim().isEmpty) {
        setState(() => _error = '请填写邮箱验证码');
        return;
      }
    }
    if (_mode == _Mode.password &&
        (_user.text.trim().isEmpty || _pass.text.isEmpty)) {
      setState(() => _error = '请填写账号和密码');
      return;
    }
    if (_isRegister) {
      if (_user.text.trim().isEmpty || _pass.text.length < 6) {
        setState(() => _error = '用户名必填，密码至少 6 位');
        return;
      }
      if (_inviteRequired && _invite.text.trim().isEmpty) {
        setState(() => _error = '请填写邀请码');
        return;
      }
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_isRegister) {
        await widget.app.register(
          _user.text,
          _pass.text,
          _nick.text.trim().isEmpty ? _user.text : _nick.text,
          invite: _invite.text,
          email: _email.text,
          emailCode: _code.text,
        );
      } else if (_mode == _Mode.code) {
        await widget.app.loginWithEmail(_email.text, _code.text);
      } else {
        try {
          await widget.app.login(_user.text, _pass.text);
        } on NeedVerifyException catch (e) {
          if (!mounted) return;
          setState(() => _busy = false);
          await _verifyNewDevice(e);
          return;
        }
      }
    } catch (e) {
      if (mounted)
        setState(() => _error = e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 新设备：密码对了还要补一次邮箱验证码
  Future<void> _verifyNewDevice(NeedVerifyException e) async {
    final ctl = TextEditingController();
    final go = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: Container(
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF16202B) : Colors.white,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '新设备验证',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Yx.fg(ctx),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '验证码已发到 ${e.email}，填上就能登录。之后这台设备不用再验。',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.7,
                    color: Yx.dim(ctx),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: ctl,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    hintText: '6 位验证码',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: FilledButton.styleFrom(
                    backgroundColor: kBrand,
                    foregroundColor: const Color(0xFF0E1621),
                    minimumSize: const Size.fromHeight(46),
                  ),
                  child: const Text('验证并登录'),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (go != true) return;
    setState(() => _busy = true);
    try {
      await widget.app.loginVerify(e.ticket, ctl.text);
    } catch (err) {
      if (mounted)
        setState(
          () => _error = err.toString().replaceAll('ApiException: ', ''),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _switchMode(_Mode m) {
    setState(() {
      _mode = m;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final needCode = _mode == _Mode.code || _isRegister;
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
                    _isRegister ? '创建账号，开始聊天' : '萤讯 APP，让你连接属于自己的光',
                    style: TextStyle(
                      color: Yx.dim(context),
                      fontSize: 13,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                const SizedBox(height: 24),

                if (widget.app.savedAccounts.isNotEmpty &&
                    _mode == _Mode.password) ...[
                  _savedAccounts(dark),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: Divider(
                          color: dark ? Colors.white12 : Colors.black12,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Text(
                          '其他账号登录',
                          style: TextStyle(
                            color: Yx.dim(context),
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Divider(
                          color: dark ? Colors.white12 : Colors.black12,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                ],

                if (!_isRegister) _modeSwitch(dark),

                if (_mode == _Mode.password) ...[
                  _field(
                    controller: _user,
                    hint: '用户名或邮箱',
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
                        _obscure
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        color: dark ? Colors.white38 : Colors.black38,
                        size: 20,
                      ),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ),
                ],

                if (needCode) ...[
                  _field(
                    controller: _email,
                    hint: '邮箱地址',
                    icon: Icons.alternate_email_rounded,
                    dark: dark,
                    keyboard: TextInputType.emailAddress,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _field(
                          controller: _code,
                          hint: '邮箱验证码',
                          icon: Icons.pin_outlined,
                          dark: dark,
                          keyboard: TextInputType.number,
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        height: 54,
                        child: OutlinedButton(
                          onPressed: (_sending || _countdown > 0)
                              ? null
                              : _sendCode,
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(
                              color: dark ? Colors.white12 : Colors.black12,
                            ),
                          ),
                          child: Text(
                            _countdown > 0 ? '${_countdown}s' : '获取验证码',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_isRegister && !_mailReady) ...[
                    const SizedBox(height: 8),
                    const Text(
                      '管理员还没配邮局，验证码可能收不到',
                      style: TextStyle(fontSize: 12, color: Color(0xFFE0A26A)),
                    ),
                  ],
                ],

                if (_isRegister) ...[
                  const SizedBox(height: 12),
                  _field(
                    controller: _user,
                    hint: '用户名（字母数字下划线，3-32 位）',
                    icon: Icons.badge_outlined,
                    dark: dark,
                  ),
                  const SizedBox(height: 12),
                  _field(
                    controller: _pass,
                    hint: '密码（至少 6 位）',
                    icon: Icons.lock_outline_rounded,
                    dark: dark,
                    obscure: _obscure,
                  ),
                  const SizedBox(height: 12),
                  _field(
                    controller: _nick,
                    hint: '昵称（别人看到的名字，可留空）',
                    icon: Icons.face_outlined,
                    dark: dark,
                  ),
                  if (_inviteRequired) ...[
                    const SizedBox(height: 12),
                    _field(
                      controller: _invite,
                      hint: '邀请码（找管理员要）',
                      icon: Icons.confirmation_number_outlined,
                      dark: dark,
                    ),
                  ],
                ],

                if (_mode == _Mode.password)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _busy
                          ? null
                          : () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) =>
                                    ForgotPasswordPage(app: widget.app),
                              ),
                            ),
                      child: Text(
                        '忘记密码？',
                        style: TextStyle(
                          fontSize: 13,
                          color: Yx.accent(context),
                        ),
                      ),
                    ),
                  ),

                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: dark
                          ? const Color(0xFF3A1D24)
                          : const Color(0xFFFDECEC),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline,
                          color: Color(0xFFFF7A7A),
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _error!,
                            style: TextStyle(
                              color: dark
                                  ? const Color(0xFFFF9B9B)
                                  : const Color(0xFFC0392B),
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 20),
                SizedBox(
                  height: 48,
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: kBrand,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: kBrandInk,
                            ),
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
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _switchMode(
                          _isRegister ? _Mode.password : _Mode.register,
                        ),
                  child: Text(
                    _isRegister ? '已有账号？直接登录' : '没有账号？注册一个',
                    style: TextStyle(color: Yx.accent(context), fontSize: 14),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 密码登录 / 邮箱验证码登录 两个小页签
  Widget _modeSwitch(bool dark) {
    Widget tab(_Mode m, String label) {
      final on = _mode == m;
      return Expanded(
        child: GestureDetector(
          onTap: () => _switchMode(m),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 9),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on
                  ? (dark ? const Color(0xFF22303D) : const Color(0xFFEDF2F7))
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                color: on ? Yx.fg(context) : Yx.dim(context),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF141E28) : const Color(0xFFF6F8FA),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [tab(_Mode.password, '密码登录'), tab(_Mode.code, '邮箱验证码登录')],
        ),
      ),
    );
  }

  /// 本机记住的账号：点头像直接进，往左滑移除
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
                    Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    SizedBox(width: 6),
                    Text(
                      '移除',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              confirmDismiss: (_) => _confirmForget(a),
              onDismissed: (_) {},
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _busy ? null : () => _enter(a),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: dark
                        ? const Color(0xFF1B2733)
                        : const Color(0xFFF3F5F8),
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
                                color: a.ready
                                    ? Yx.accent(context)
                                    : Yx.dim(context),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: dark ? Colors.white24 : Colors.black26,
                      ),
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
      setState(() {
        _user.text = a.username;
        _pass.clear();
        _mode = _Mode.password;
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
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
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
        hintStyle: TextStyle(
          color: dark ? Colors.white30 : Colors.black38,
          fontSize: 14,
        ),
        prefixIcon: Icon(
          icon,
          color: dark ? Colors.white38 : Colors.black38,
          size: 20,
        ),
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
