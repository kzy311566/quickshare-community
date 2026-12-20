import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/config.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/brand.dart';
import '../widgets/page_background.dart';
import '../widgets/squircle_card.dart';
import 'host_wizard_screen.dart';
import 'join_screen.dart';
import 'username_screen.dart';

/// 启动页：品牌 + 两个入口（发起共享 / 加入房间）。
class LaunchScreen extends StatelessWidget {
  const LaunchScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool wide = constraints.maxWidth >= 960;
              if (AppConfig.isWindows && constraints.maxWidth >= 740) {
                return Row(children: [
                  SizedBox(width: 224, child: Material(color: AppColors.wall,
                    child: Column(children: [
                      const Padding(padding: EdgeInsets.all(20), child: BrandLockup(markSize: 36)),
                      const Divider(),
                      const ListTile(selected: true, selectedTileColor: AppColors.primarySoft,
                        leading: Icon(Icons.meeting_room_outlined), title: Text('加入房间')),
                      const Spacer(),
                      Padding(padding: const EdgeInsets.all(12),
                        child: FilledButton.icon(
                          key: const ValueKey('entry-host'),
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46), shape: const StadiumBorder()),
                          onPressed: state.busy ? null : () => _push(context, const HostWizardScreen()),
                          icon: const Icon(Icons.cast), label: const Text('发起共享'))),
                      ListTile(key: const ValueKey('profile-button'),
                        leading: const Icon(Icons.person, color: AppColors.accent),
                        title: Text(state.username, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: const Icon(Icons.edit_outlined, size: 16),
                        onTap: () => _push(context, const UsernameScreen())),
                    ]))),
                  Expanded(child: Material(color: AppColors.paper, child: Column(children: [
                    ListTile(title: const Text('房间'), trailing: state.session != null
                      ? const Text('已连接', style: TextStyle(color: AppColors.mint))
                      : TextButton.icon(onPressed: state.bootstrap, icon: const Icon(Icons.refresh), label: const Text('重新连接'))),
                    const Divider(),
                    const Expanded(child: Center(child: SingleChildScrollView(
                      padding: EdgeInsets.all(24),
                      child: SizedBox(width: 438, child: JoinScreen(embedded: true)),
                    ))),
                  ]))),
                ]);
              }
              return SingleChildScrollView(
                padding: Insets.pageFor(constraints.maxWidth),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: Insets.maxContentWidth),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _Header(
                          username: state.username,
                          onTapName: () => _push(context, const UsernameScreen()),
                        ),
                        SizedBox(height: wide ? 30 : 22),
                        if (wide)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: <Widget>[
                              const Expanded(
                                flex: 11,
                                child: FadeSlideIn(
                                  child: _Hero(wide: true),
                                ),
                              ),
                              const SizedBox(width: 52),
                              Expanded(
                                flex: 10,
                                child: FadeSlideIn(
                                  delay: const Duration(milliseconds: 90),
                                  child: _Actions(state: state, wide: true),
                                ),
                              ),
                            ],
                          )
                        else ...<Widget>[
                          const FadeSlideIn(child: _Hero(wide: false)),
                          const SizedBox(height: 22),
                          FadeSlideIn(
                            delay: const Duration(milliseconds: 80),
                            child: _Actions(state: state, wide: false),
                          ),
                        ],
                        const SizedBox(height: 26),
                        const _Footer(),
                      ],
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

  void _push(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.username, required this.onTapName});

  final String username;
  final VoidCallback onTapName;

  @override
  Widget build(BuildContext context) {
    final String initial = username.isEmpty ? '我' : String.fromCharCode(username.runes.first);
    return Row(
      children: <Widget>[
        const BrandLockup(markSize: 42),
        const Spacer(),
        Material(
          color: AppColors.paper,
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            key: const ValueKey<String>('profile-button'),
            borderRadius: BorderRadius.circular(999),
            onTap: onTapName,
            child: Container(
              padding: const EdgeInsets.fromLTRB(5, 5, 12, 5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: AppColors.line),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 28,
                    height: 28,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(color: AppColors.primarySoft, shape: BoxShape.circle),
                    child: Text(
                      initial,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 110),
                    child: Text(
                      username,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.edit_rounded, size: 13, color: AppColors.inkFaint),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.wide});

  final bool wide;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.paper,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(color: AppColors.accent, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              const Text(
                '屏幕共享 · 线上客厅',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.inkSoft),
              ),
            ],
          ),
        ),
        SizedBox(height: wide ? 20 : 16),
        Text.rich(
          TextSpan(
            children: <InlineSpan>[
              const TextSpan(text: '把这一屏，\n'),
              TextSpan(
                text: '分享给每个人',
                style: TextStyle(color: AppColors.primary.withValues(alpha: 0.95)),
              ),
              const TextSpan(text: '。'),
            ],
          ),
          style: TextStyle(
            fontSize: wide ? 46 : 32,
            height: 1.22,
            fontWeight: FontWeight.w800,
            letterSpacing: wide ? -0.8 : -0.4,
            color: AppColors.ink,
          ),
        ),
        SizedBox(height: wide ? 18 : 12),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 470),
          child: Text(
            '共享屏幕、声音与灵感。朋友输入 6 位配对码就能加入，\n一起看、开麦聊，或把鼠标交给你信任的人。',
            style: TextStyle(
              fontSize: wide ? 15 : 13.5,
              height: 1.75,
              color: AppColors.inkSoft,
            ),
          ),
        ),
        const SizedBox(height: 18),
        const Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _FeaturePill(icon: Icons.high_quality_rounded, label: '高清低延迟'),
            _FeaturePill(icon: Icons.forum_outlined, label: '语音与弹幕'),
            _FeaturePill(icon: Icons.touch_app_rounded, label: '远程协助'),
          ],
        ),
        if (wide) ...<Widget>[
          const SizedBox(height: 28),
          const _ScreenPreview(),
        ],
      ],
    );
  }
}

class _FeaturePill extends StatelessWidget {
  const _FeaturePill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.paper.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 15, color: AppColors.primary),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.inkSoft)),
        ],
      ),
    );
  }
}

/// 桌面宽屏的装饰性「线上客厅」预览。
class _ScreenPreview extends StatelessWidget {
  const _ScreenPreview();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 214,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[Color(0xFFDCE9FF), Color(0xFFF8FAFF)],
        ),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: AppColors.line),
      ),
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: <Widget>[
          Positioned(
            right: -34,
            top: -44,
            child: Container(
              width: 150,
              height: 150,
              decoration: BoxDecoration(
                color: AppColors.warm.colors.first.withValues(alpha: 0.16),
                shape: BoxShape.circle,
              ),
            ),
          ),
          Positioned(
            left: -20,
            bottom: -50,
            child: Container(
              width: 150,
              height: 150,
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.10),
                shape: BoxShape.circle,
              ),
            ),
          ),
          Center(
            child: Container(
              width: 286,
              height: 162,
              decoration: BoxDecoration(
                color: AppColors.stage,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white, width: 4),
                boxShadow: const <BoxShadow>[
                  BoxShadow(color: Color(0x3324354E), blurRadius: 26, offset: Offset(0, 14)),
                ],
              ),
              child: Stack(
                children: <Widget>[
                  Positioned(
                    left: 14,
                    top: 12,
                    child: Row(
                      children: <Widget>[
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(color: Color(0xFFFF8A65), shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 5),
                        const Text(
                          'LIVE · 快享',
                          style: TextStyle(color: Colors.white70, fontSize: 9.5, fontWeight: FontWeight.w700, letterSpacing: 0.5),
                        ),
                      ],
                    ),
                  ),
                  const Center(
                    child: Icon(Icons.cast_rounded, color: Color(0xFFB9CEFF), size: 46),
                  ),
                  const Positioned(
                    left: 14,
                    right: 14,
                    bottom: 12,
                    child: Row(
                      children: <Widget>[
                        _MiniDot(color: Color(0xFF6EA8FF)),
                        _MiniDot(color: Color(0xFFFFB06B)),
                        _MiniDot(color: Color(0xFF71D6A7)),
                        SizedBox(width: 6),
                        Text('3 人正在观看', style: TextStyle(color: Colors.white60, fontSize: 9.5)),
                        Spacer(),
                        Icon(Icons.graphic_eq_rounded, color: Color(0xFF71D6A7), size: 14),
                        SizedBox(width: 3),
                        Icon(Icons.high_quality_rounded, color: Colors.white54, size: 14),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Positioned(
            right: 18,
            top: 34,
            child: _FloatBadge(
              icon: Icons.bolt_rounded,
              label: '低延迟',
              color: AppColors.accent,
            ),
          ),
          const Positioned(
            left: 16,
            bottom: 26,
            child: _FloatBadge(
              icon: Icons.mic_rounded,
              label: '麦克风已开',
              color: AppColors.mint,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniDot extends StatelessWidget {
  const _MiniDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 14,
      height: 14,
      margin: const EdgeInsets.only(right: 3),
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.stage, width: 1.5),
      ),
    );
  }
}

class _FloatBadge extends StatelessWidget {
  const _FloatBadge({required this.icon, required this.label, required this.color});

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.line),
        boxShadow: const <BoxShadow>[
          BoxShadow(color: Color(0x1424354E), blurRadius: 16, offset: Offset(0, 6)),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.ink)),
        ],
      ),
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({required this.state, required this.wide});

  final AppState state;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (state.canHost) ...<Widget>[
          _HostCard(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const HostWizardScreen()),
            ),
          ),
          const SizedBox(height: 14),
        ],
        _JoinCard(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const JoinScreen()),
          ),
        ),
        const SizedBox(height: 14),
        if (!state.isConfigured) ...<Widget>[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.amberSoft,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.amber.withValues(alpha: 0.3)),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.warning_amber_rounded, color: AppColors.amber, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '当前安装包未配置服务器，请用 --dart-define=QS_HOST / QS_API_PORT 重新构建。',
                    style: TextStyle(fontSize: 12, height: 1.5, color: AppColors.inkSoft),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(Icons.lock_outline_rounded, size: 13, color: AppColors.inkFaint),
            SizedBox(width: 4),
            Flexible(
              child: Text(
                '不用注册 · 6 位配对码进房 · 房主可随时收回控制权',
                style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _HostCard extends StatelessWidget {
  const _HostCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      key: const ValueKey<String>('entry-host'),
      onTap: onTap,
      autofocus: true,
      padding: EdgeInsets.zero,
      radius: 26,
      gradient: AppColors.brandVivid,
      borderColor: const Color(0x33245ED6),
      child: Stack(
        children: <Widget>[
          Positioned(
            right: -22,
            bottom: -28,
            child: Icon(
              Icons.cast_rounded,
              size: 154,
              color: Colors.white.withValues(alpha: 0.09),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: const Icon(Icons.screen_share_rounded, color: Colors.white, size: 23),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text(
                        '我是房主',
                        style: TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text(
                  '发起共享',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Colors.white, height: 1.2),
                ),
                const SizedBox(height: 6),
                Text(
                  '共享屏幕、系统声音与麦克风，\n生成 6 位配对码邀请朋友。',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: Colors.white.withValues(alpha: 0.86),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            '开始共享',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppColors.primary),
                          ),
                          SizedBox(width: 3),
                          Icon(Icons.arrow_forward_rounded, size: 15, color: AppColors.primary),
                        ],
                      ),
                    ),
                    const Spacer(),
                    Icon(Icons.arrow_circle_up_rounded, color: Colors.white.withValues(alpha: 0.85), size: 26),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _JoinCard extends StatelessWidget {
  const _JoinCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      key: const ValueKey<String>('entry-join'),
      onTap: onTap,
      padding: const EdgeInsets.all(18),
      color: AppColors.paper,
      child: Row(
        children: <Widget>[
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppColors.mintSoft,
              borderRadius: BorderRadius.circular(15),
            ),
            child: const Icon(Icons.meeting_room_rounded, color: AppColors.mint, size: 25),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '我是房客',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.inkFaint),
                ),
                SizedBox(height: 2),
                Text('加入房间', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                SizedBox(height: 3),
                Text(
                  '输入 6 位配对码，或选择同一 Wi-Fi 下的电视',
                  style: TextStyle(fontSize: 12, color: AppColors.inkSoft, height: 1.45),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 34,
            height: 34,
            decoration: const BoxDecoration(color: AppColors.paperHi, shape: BoxShape.circle),
            child: const Icon(Icons.arrow_forward_rounded, size: 18, color: AppColors.inkSoft),
          ),
        ],
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Text(
        'v${AppConfig.appVersion} · 局域网直连 / 6 位配对码',
        style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
      ),
    );
  }
}
