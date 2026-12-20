import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/brand.dart';
import '../widgets/page_background.dart';
import '../widgets/squircle_card.dart';
import 'join_screen.dart';

/// TV 首页（10-foot）：大卡片入口 + 附近手机列表；配对确认由根路由统一弹出。
class TvHomeScreen extends StatefulWidget {
  const TvHomeScreen({super.key});

  @override
  State<TvHomeScreen> createState() => _TvHomeScreenState();
}

class _TvHomeScreenState extends State<TvHomeScreen> {
  late final AppState _state = context.read<AppState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _state.startDiscovery());
  }

  @override
  void dispose() {
    _state.stopDiscovery();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    final List<LanDevice> phones = state.lanDevices
        .where((LanDevice device) => !device.isTv)
        .toList(growable: false);
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(48, 26, 48, 26),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const BrandLockup(markSize: 54),
                    const SizedBox(width: 22),
                    Container(width: 1, height: 34, color: AppColors.line),
                    const SizedBox(width: 22),
                    const Expanded(
                      child: Text(
                        '电视端 · 把客厅变成线上影院',
                        style: TextStyle(fontSize: 16, color: AppColors.inkSoft, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (state.discoveryRunning)
                      const StatusChip(label: '正在搜索附近设备', icon: Icons.radar_rounded)
                    else
                      const StatusChip(label: '未在搜索', color: AppColors.inkSoft),
                  ],
                ),
                const SizedBox(height: 24),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _BigAction(
                        key: const ValueKey<String>('tv-enter-code'),
                        icon: Icons.dialpad_rounded,
                        title: '输入配对码',
                        subtitle: '用遥控器输入 6 位数字，立即加入房间',
                        color: AppColors.primary,
                        gradient: AppColors.brandVivid,
                        autofocus: true,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => const JoinScreen()),
                        ),
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: _BigAction(
                        key: const ValueKey<String>('tv-phone-mic'),
                        icon: Icons.phone_iphone_rounded,
                        title: '手机当麦克风',
                        subtitle: phones.isEmpty ? '附近的手机（正在搜索…）' : '附近 ${phones.length} 台手机可配对',
                        color: AppColors.accent,
                        onTap: () {
                          _state.startDiscovery();
                          _state.showToast('请让手机在快享里选择本电视进行配对');
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                Row(
                  children: <Widget>[
                    const Text('附近的手机', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
                    const SizedBox(width: 10),
                    const Text(
                      '同一 Wi-Fi 下自动发现',
                      style: TextStyle(fontSize: 13, color: AppColors.inkFaint),
                    ),
                    const Spacer(),
                    if (phones.isNotEmpty)
                      StatusChip(label: '${phones.length} 台可用', color: AppColors.mint, dot: true),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: phones.isEmpty
                      ? _EmptyPhones(searching: state.discoveryRunning)
                      : ListView.separated(
                          itemCount: phones.length,
                          separatorBuilder: (BuildContext context, int index) => const SizedBox(height: 10),
                          itemBuilder: (BuildContext context, int index) {
                            final LanDevice device = phones[index];
                            return _PhoneCard(device: device);
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BigAction extends StatelessWidget {
  const _BigAction({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
    this.gradient,
    this.autofocus = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final Gradient? gradient;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final bool bright = gradient != null;
    final Color titleColor = bright ? Colors.white : AppColors.ink;
    final Color subColor = bright ? Colors.white.withValues(alpha: 0.84) : AppColors.inkSoft;
    return SquircleCard(
      onTap: onTap,
      autofocus: autofocus,
      gradient: gradient,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      child: Row(
        children: <Widget>[
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: bright ? Colors.white.withValues(alpha: 0.16) : color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Icon(icon, color: bright ? Colors.white : color, size: 30),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800, color: titleColor)),
                const SizedBox(height: 3),
                Text(subtitle, style: TextStyle(fontSize: 14, color: subColor, height: 1.4)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: bright ? Colors.white.withValues(alpha: 0.16) : AppColors.paperHi,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.arrow_forward_rounded,
              size: 19,
              color: bright ? Colors.white : AppColors.inkSoft,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyPhones extends StatelessWidget {
  const _EmptyPhones({required this.searching});

  final bool searching;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 74,
            height: 74,
            decoration: const BoxDecoration(color: AppColors.primarySoft, shape: BoxShape.circle),
            child: const Icon(Icons.phone_iphone_rounded, color: AppColors.primary, size: 34),
          ),
          const SizedBox(height: 14),
          Text(
            searching ? '正在搜索同一 Wi-Fi 下的手机…' : '未在搜索',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 5),
          const Text(
            '让手机打开快享 → 我是房客 → 选择「附近的电视」并选择本机。',
            style: TextStyle(fontSize: 13, color: AppColors.inkSoft),
          ),
        ],
      ),
    );
  }
}

class _PhoneCard extends StatelessWidget {
  const _PhoneCard({required this.device});

  final LanDevice device;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 15),
      radius: 20,
      child: Row(
        children: <Widget>[
          Container(
            width: 46,
            height: 46,
            decoration: const BoxDecoration(color: AppColors.mintSoft, shape: BoxShape.circle),
            child: const Icon(Icons.phone_iphone_rounded, color: AppColors.mint, size: 24),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(device.name, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  device.mic ? '支持麦克风 · 在手机上选择本电视即可配对' : '在手机上选择本电视即可配对',
                  style: const TextStyle(fontSize: 13, color: AppColors.inkSoft),
                ),
              ],
            ),
          ),
          if (device.roomCode != null && device.roomCode!.isNotEmpty)
            StatusChip(label: '房间 ${device.roomCode}', color: AppColors.primary)
          else if (device.mic)
            const StatusChip(label: '可作麦克风', icon: Icons.mic_rounded, color: AppColors.mint),
        ],
      ),
    );
  }
}
