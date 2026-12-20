import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/page_background.dart';
import '../widgets/squircle_card.dart';

class UsernameScreen extends StatefulWidget {
  const UsernameScreen({super.key});

  @override
  State<UsernameScreen> createState() => _UsernameScreenState();
}

class _UsernameScreenState extends State<UsernameScreen> {
  late final TextEditingController _controller;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: context.read<AppState>().username);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final AppState state = context.read<AppState>();
    final String name = _controller.text.trim();
    if (name.length < 2) {
      state.showToast('用户名至少 2 个字符');
      return;
    }
    setState(() => _saving = true);
    final bool ok = await state.rename(name);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    final String name = _controller.text.trim();
    final bool valid = name.length >= 2 && name.length <= 16;
    final String initial = name.isEmpty ? '?' : String.fromCharCode(name.runes.first);
    final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: PageBackground(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final EdgeInsets pad = Insets.pageFor(constraints.maxWidth);
              return SingleChildScrollView(
                padding: pad.add(EdgeInsets.only(bottom: 12 + bottomInset)),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 540,
                      minHeight: (constraints.maxHeight - pad.vertical - 12).clamp(0.0, 2000.0),
                    ),
                    child: IntrinsicHeight(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              _CircleBackButton(onTap: () => Navigator.of(context).maybePop()),
                              const SizedBox(width: 8),
                              const Text('个人资料', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                            ],
                          ),
                          const SizedBox(height: 30),
                          Center(
                            child: Container(
                              width: 86,
                              height: 86,
                              alignment: Alignment.center,
                              decoration: const BoxDecoration(
                                gradient: AppColors.brandVivid,
                                shape: BoxShape.circle,
                                boxShadow: AppTheme.blueShadow,
                              ),
                              child: Text(
                                initial,
                                style: const TextStyle(
                                  fontSize: 34,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 18),
                          const Center(
                            child: Text('怎么称呼你？', style: TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
                          ),
                          const SizedBox(height: 6),
                          const Center(
                            child: Text(
                              '这个名字会显示给房间里的房主和房客。',
                              style: TextStyle(fontSize: 13, color: AppColors.inkSoft),
                            ),
                          ),
                          const SizedBox(height: 26),
                          const Text(
                            '用户名',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.inkSoft),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            key: const ValueKey<String>('username-field'),
                            controller: _controller,
                            autofocus: true,
                            maxLength: 16,
                            textInputAction: TextInputAction.done,
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) => _save(),
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                            decoration: const InputDecoration(
                              hintText: '输入 2–16 个字符',
                              prefixIcon: Icon(Icons.person_outline_rounded),
                              counterText: '',
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: <Widget>[
                              const Icon(Icons.info_outline_rounded, size: 14, color: AppColors.inkFaint),
                              const SizedBox(width: 5),
                              const Expanded(
                                child: Text(
                                  '2–16 个字符，全服唯一（不区分大小写）。',
                                  style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
                                ),
                              ),
                              Text(
                                '${name.length}/16',
                                style: const TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
                              ),
                            ],
                          ),
                          const Spacer(),
                          const SizedBox(height: 28),
                          PillButton(
                            key: const ValueKey<String>('username-save'),
                            label: '保存',
                            icon: Icons.check_rounded,
                            expand: true,
                            busy: _saving,
                            onPressed: valid && !_saving ? _save : null,
                          ),
                          if (!valid)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Center(
                                child: Text(
                                  '还差 ${name.isEmpty ? 2 : (2 - name.length).clamp(0, 2)} 个字符',
                                  style: const TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
                                ),
                              ),
                            ),
                          if (state.username.isNotEmpty && state.username != '用户')
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Center(
                                child: Text(
                                  '当前：${state.username}',
                                  style: const TextStyle(fontSize: 12, color: AppColors.inkSoft),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _CircleBackButton extends StatelessWidget {
  const _CircleBackButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.paper,
      shape: const CircleBorder(side: BorderSide(color: AppColors.line)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: const SizedBox(
          width: 40,
          height: 40,
          child: Icon(Icons.arrow_back_rounded, size: 20, color: AppColors.ink),
        ),
      ),
    );
  }
}
