import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/app_sheet.dart';
import '../widgets/chat_panel.dart';
import '../widgets/danmaku_layer.dart';
import '../widgets/digit_code.dart';
import '../widgets/desktop_room.dart';
import '../widgets/dock.dart';
import '../widgets/member_sheet.dart';
import '../widgets/page_background.dart';
import '../widgets/room_chip.dart';
import '../widgets/squircle_card.dart';
import '../widgets/video_view.dart';

/// 房主房间页：屏幕预览 + 房间信息 + 底部 Dock + 成员/聊天/邀请/设置弹层。
class HostRoomScreen extends StatelessWidget {
  const HostRoomScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    if (state.room == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && state.room == null) Navigator.of(context).popUntil((route) => route.isFirst);
      });
      return const Scaffold();
    }
    final String code = state.room?.code ?? '';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) _endRoom(context, state);
      },
      child: Scaffold(
        body: PageBackground(
          child: SafeArea(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final bool wide = constraints.maxWidth >= 900;
                if (constraints.maxWidth >= 1000 && constraints.maxHeight >= 490 && !state.isTv) {
                  return DesktopRoom(
                    leave: () => _endRoom(context, state),
                    stage: _HostStage(state: state),
                    tools: [
                      TextButton.icon(onPressed: () => _showInvite(context, state),
                        icon: const Icon(Icons.link), label: Text('邀请  $code')),
                      IconButton(tooltip: '共享设置', onPressed: () => _showSettings(context, state),
                        icon: const Icon(Icons.tune)),
                    ],
                  );
                }
                final double horizontal = wide ? 28 : 14;
                final double bottomReserve = wide ? 84 : 76;
                return Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 0),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1160),
                            child: Column(
                              children: <Widget>[
                                _HostTopBar(state: state),
                                const SizedBox(height: 8),
                                Expanded(child: _HostStage(state: state)),
                                const SizedBox(height: 10),
                                _RoomInfoBar(state: state, code: code),
                                SizedBox(height: bottomReserve),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 10,
                      child: Center(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Dock(
                            items: <DockItem>[
                              DockItem(
                                icon: Icons.people_alt_rounded,
                                label: '成员',
                                onTap: () => showMemberSheet(context, state),
                              ),
                              DockItem(
                                icon: Icons.chat_bubble_rounded,
                                label: '聊天',
                                onTap: () => _showChat(context, state),
                              ),
                              DockItem(
                                icon: Icons.person_add_alt_1_rounded,
                                label: '邀请',
                                onTap: () => _showInvite(context, state),
                              ),
                              DockItem(
                                icon: state.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                                label: '麦克风',
                                active: state.micOn,
                                onTap: () => state.setMic(!state.micOn),
                              ),
                              DockItem(
                                icon: Icons.settings_rounded,
                                label: '设置',
                                onTap: () => _showSettings(context, state),
                              ),
                              DockItem(
                                icon: Icons.call_end_rounded,
                                label: '结束',
                                danger: true,
                                onTap: () => _endRoom(context, state),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  void _showChat(BuildContext context, AppState state) {
    showAppSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SizedBox(
        height: 480,
        child: ChatPanel(
          messages: state.chat,
          myUserId: state.userId,
          onSend: (String text, {required bool danmaku}) =>
              state.sendChat(text, kind: danmaku ? ChatKind.danmaku : ChatKind.chat),
        ),
      ),
    );
  }

  void _showInvite(BuildContext context, AppState state) {
    final String code = state.room?.code ?? '';
    showAppSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const SheetTitle(
            title: '邀请朋友',
            subtitle: '朋友打开快享 → 我是房客 → 输入配对码即可加入。',
          ),
          const SizedBox(height: 18),
          Center(child: DigitCode(code: code, slot: 46, gap: 7)),
          const SizedBox(height: 18),
          PillButton(
            label: '复制配对码',
            icon: Icons.copy_rounded,
            expand: true,
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: code));
              state.showToast('已复制配对码');
            },
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: '我在用快享共享屏幕，打开快享输入配对码 $code 加入房间。'));
              state.showToast('已复制邀请文案');
            },
            icon: const Icon(Icons.chat_bubble_outline_rounded, size: 17),
            label: const Text('复制邀请文案'),
          ),
          const SizedBox(height: 8),
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(Icons.lock_outline_rounded, size: 13, color: AppColors.inkFaint),
              SizedBox(width: 4),
              Text('只有拿到配对码的人才能加入', style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint)),
            ],
          ),
        ],
      ),
    );
  }

  void _showSettings(BuildContext context, AppState state) {
    showAppSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => Consumer<AppState>(
        builder: (BuildContext innerContext, AppState s, Widget? child) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const SheetTitle(title: '房间设置', subtitle: '开关会立即生效'),
            const SizedBox(height: 8),
            _SettingSwitch(
              icon: s.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
              color: s.micOn ? AppColors.mint : AppColors.inkSoft,
              title: '我的麦克风',
              subtitle: s.micOn ? '正在采集并发送你的语音' : '已静音，房客听不到你',
              value: s.micOn,
              onChanged: (bool value) => s.setMic(value),
            ),
            const Divider(height: 20),
            _SettingSwitch(
              icon: Icons.subtitles_rounded,
              color: AppColors.accent,
              title: '显示弹幕',
              subtitle: '让聊天弹幕飘过屏幕预览',
              value: s.showDanmaku,
              onChanged: (_) => s.toggleDanmaku(),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.paperHi,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.lineSoft),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    s.systemAudioActive ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                    size: 18,
                    color: s.systemAudioActive ? AppColors.primary : AppColors.inkFaint,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      s.systemAudioActive ? '系统声音正在共享' : '系统声音未共享（仅画面与麦克风）',
                      style: const TextStyle(fontSize: 12, color: AppColors.inkSoft),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(sheetContext).pop();
                _endRoom(context, s);
              },
              icon: const Icon(Icons.call_end_rounded, size: 18),
              label: const Text('结束房间'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.danger,
                backgroundColor: AppColors.dangerSoft,
                side: BorderSide(color: AppColors.danger.withValues(alpha: 0.28)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _endRoom(BuildContext context, AppState state) async {
  if (state.room == null && state.rtc == null) {
    if (context.mounted) Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
    return;
  }
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: const Text('结束房间？'),
      content: const Text('房间会立即关闭，所有成员将断开连接，屏幕共享也会停止。'),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('继续共享'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('结束房间'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  await state.leaveRoom(closeRoom: true);
  if (!context.mounted) return;
  Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
}

Future<void> _copyRoomCode(BuildContext context, AppState state, String code) async {
  if (code.isEmpty) return;
  await Clipboard.setData(ClipboardData(text: code));
  if (context.mounted) state.showToast('已复制配对码 $code');
}

class _HostTopBar extends StatelessWidget {
  const _HostTopBar({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        RoundIconButton(
          icon: Icons.arrow_back_rounded,
          tooltip: '结束并返回',
          onTap: () => _endRoom(context, state),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text('我的房间', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 1),
              Text(
                state.connected ? '正在共享 · ${state.members.length} 人' : '正在连接房间…',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        if (state.connected)
          const StatusChip(label: '在线', color: AppColors.mint, dot: true)
        else
          const StatusChip(label: '连接中', color: AppColors.amber, dot: true),
      ],
    );
  }
}

class _HostStage extends StatelessWidget {
  const _HostStage({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: VideoView(
            renderer: state.rtc?.localVideo,
            placeholder: '等待屏幕共享授权…',
            hint: '请在系统弹窗中选择要共享的屏幕',
          ),
        ),
        Positioned.fill(
          child: DanmakuLayer(messages: state.danmaku, enabled: state.showDanmaku),
        ),
        Positioned(
          left: 12,
          top: 12,
          child: RoomOverlayChip(
            label: state.micOn ? '麦克风开' : '麦克风关',
            icon: state.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
            color: state.micOn ? const Color(0xFF71D6A7) : Colors.white70,
          ),
        ),
        if (state.hostMaxLayer != null)
          Positioned(
            right: 12,
            top: 12,
            child: RoomOverlayChip(
              label: '画质上限 · ${_layerLabel(state.hostMaxLayer!)}',
              icon: Icons.tune_rounded,
            ),
          ),
        if (state.isReconnecting)
          Positioned(
            left: 16,
            right: 16,
            bottom: 14,
            child: Center(child: ReconnectBanner(text: _reconnectText(state.connection))),
          ),
      ],
    );
  }
}

class _RoomInfoBar extends StatelessWidget {
  const _RoomInfoBar({required this.state, required this.code});

  final AppState state;
  final String code;

  @override
  Widget build(BuildContext context) {
    final String display = code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : (code.isEmpty ? '------' : code);
    return SquircleCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
      radius: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text('配对码', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.inkSoft)),
                    const SizedBox(height: 1),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        display,
                        style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: 2.4, height: 1.2),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const ValueKey<String>('room-copy-code'),
                onPressed: code.isEmpty ? null : () => _copyRoomCode(context, state, code),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              StatusChip(
                label: '${state.members.length} 人',
                icon: Icons.people_alt_outlined,
                color: AppColors.inkSoft,
              ),
              StatusChip(
                label: state.publishing ? '推流中' : '未推流',
                color: state.publishing ? AppColors.mint : AppColors.inkSoft,
                dot: true,
              ),
              if (state.systemAudioActive)
                const StatusChip(
                  label: '系统声音',
                  icon: Icons.volume_up_rounded,
                  color: AppColors.primary,
                ),
              if (state.hostMaxLayer != null)
                StatusChip(
                  label: '上限 ${_layerLabel(state.hostMaxLayer!)}',
                  icon: Icons.tune_rounded,
                  color: AppColors.primary,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.11),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Icon(icon, color: color, size: 21),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 1),
              Text(subtitle, style: const TextStyle(fontSize: 11.5, color: AppColors.inkSoft)),
            ],
          ),
        ),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}

String _layerLabel(QsLayer layer) => switch (layer) {
      QsLayer.q => '原画',
      QsLayer.hd => '高清',
      QsLayer.sd => '流畅',
      QsLayer.auto => '自动',
    };

String _reconnectText(QsConnectionState state) => switch (state) {
      QsConnectionState.connecting => '正在连接房间…',
      QsConnectionState.reconnecting => '连接中断，正在重连…',
      QsConnectionState.offline => '连接已断开，正在尝试重连…',
      QsConnectionState.idle => '正在连接房间…',
      QsConnectionState.online => '',
    };
