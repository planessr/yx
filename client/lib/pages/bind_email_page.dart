import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/yx_toast.dart';

/// 绑定 / 换绑邮箱：老账号只验新邮箱，已绑过的要先把旧邮箱验一遍
class BindEmailPage extends StatefulWidget {
  final AppState app;
  const BindEmailPage({super.key, required this.app});

  @override
  State<BindEmailPage> createState() => _BindEmailPageState();
}

class _BindEmailPageState extends State<BindEmailPage> {
  final _newEmail = TextEditingController();
  final _oldCode = TextEditingController();
  final _newCode = TextEditingController();
  bool _busy = false;
  bool _sendingOld = false;
  bool _sendingNew = false;
  int _oldCd = 0;
  int _newCd = 0;
  Timer? _t1, _t2;

  AppState get app => widget.app;
  bool get _hasOld => app.me?.emailBound == true;

  @override
  void dispose() {
    _t1?.cancel();
    _t2?.cancel();
    _newEmail.dispose();
    _oldCode.dispose();
    _newCode.dispose();
    super.dispose();
  }

  void _countdown({required bool old}) {
    setState(() => old ? _oldCd = 60 : _newCd = 60);
    final timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() {
        if (old) {
          _oldCd = _oldCd > 1 ? _oldCd - 1 : 0;
        } else {
          _newCd = _newCd > 1 ? _newCd - 1 : 0;
        }
      });
      if ((old && _oldCd == 0) || (!old && _newCd == 0)) t.cancel();
    });
    if (old) {
      _t1?.cancel();
      _t1 = timer;
    } else {
      _t2?.cancel();
      _t2 = timer;
    }
  }

  Future<void> _sendOld() async {
    if (_sendingOld || _oldCd > 0) return;
    setState(() => _sendingOld = true);
    try {
      await app.api.sendMyEmailCode('bind_old');
      _countdown(old: true);
      _toast('验证码已发到 ${app.me?.email ?? '当前邮箱'}');
    } catch (e) {
      _toast(e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _sendingOld = false);
    }
  }

  Future<void> _sendNew() async {
    final email = _newEmail.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      _toast('先填要绑定的新邮箱');
      return;
    }
    if (_sendingNew || _newCd > 0) return;
    setState(() => _sendingNew = true);
    try {
      await app.api.sendMyEmailCode('bind_new', email: email);
      _countdown(old: false);
      _toast('验证码已发到 $email');
    } catch (e) {
      _toast(e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _sendingNew = false);
    }
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final email = _newEmail.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      _toast('请填写正确的新邮箱');
      return;
    }
    if (_hasOld && _oldCode.text.trim().isEmpty) {
      _toast('请填写旧邮箱验证码');
      return;
    }
    if (_newCode.text.trim().isEmpty) {
      _toast('请填写新邮箱验证码');
      return;
    }
    setState(() => _busy = true);
    try {
      await app.api.bindEmail(
        oldCode: _hasOld ? _oldCode.text.trim() : '',
        newEmail: email,
        newCode: _newCode.text.trim(),
      );
      await app.refreshMe();
      if (!mounted) return;
      _toast(_hasOld ? '邮箱已换绑' : '邮箱已绑定');
      Navigator.of(context).pop();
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
      appBar: AppBar(title: Text(_hasOld ? '更换邮箱' : '绑定邮箱')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 30),
        children: [
          Text(
            _hasOld
                ? '当前绑定 ${app.me?.email ?? ''}。换邮箱要先把旧邮箱和新邮箱各验证一次，两边的验证码都要填。'
                : '绑定后可以用邮箱登录、找回密码，新设备登录也能多一道验证。',
            style: TextStyle(color: Yx.dim(context), fontSize: 13, height: 1.7),
          ),
          const SizedBox(height: 20),
          if (_hasOld) ...[
            _codeRow(
              controller: _oldCode,
              hint: '旧邮箱验证码',
              seconds: _oldCd,
              busy: _sendingOld,
              onSend: _sendOld,
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            controller: _newEmail,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              hintText: '新邮箱地址',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 14),
          _codeRow(
            controller: _newCode,
            hint: '新邮箱验证码',
            seconds: _newCd,
            busy: _sendingNew,
            onSend: _sendNew,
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
                : Text(_hasOld ? '确认换绑' : '确认绑定'),
          ),
          const SizedBox(height: 14),
          Text(
            _hasOld ? '换绑成功后，旧邮箱立刻作废，其它设备会掉线。' : '绑定成功后，这个邮箱就能用来登录了。',
            style: TextStyle(fontSize: 12, height: 1.7, color: Yx.dim(context)),
          ),
        ],
      ),
    );
  }

  Widget _codeRow({
    required TextEditingController controller,
    required String hint,
    required int seconds,
    required bool busy,
    required VoidCallback onSend,
  }) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              hintText: hint,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          height: 46,
          child: OutlinedButton(
            onPressed: (busy || seconds > 0) ? null : onSend,
            child: Text(
              seconds > 0 ? '${seconds}s' : '获取验证码',
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ),
      ],
    );
  }
}
