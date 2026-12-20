import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/control.dart';
import '../../core/models.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/app_sheet.dart';
import '../widgets/chat_panel.dart';
import '../widgets/danmaku_layer.dart';
import '../widgets/dock.dart';
import '../widgets/desktop_room.dart';
import '../widgets/member_sheet.dart';
import '../widgets/mic_meter.dart';
import '../widgets/page_background.dart';
import '../widgets/quality_picker.dart';
import '../widgets/room_chip.dart';
import '../widgets/squircle_card.dart';
import '../widgets/video_view.dart';

/// 房客房间页：远端画面 + 底部 Dock + 画质/音量/麦克风/弹幕/聊天/控制。
class ViewerRoomScreen extends StatefulWidget {
  const ViewerRoomScreen({super.key});

  @override
  State<ViewerRoomScreen> createState() => _ViewerRoomScreenState();
}

class _ViewerRoomScreenState extends State<ViewerRoomScreen> {
  late final AppState _state = context.read<AppState>();
  bool _controlPadVisible = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _state.ensureControlSender());
  }

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    if (state.room == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && state.room == null) Navigator.of(context).popUntil((route) => route.isFirst);
      });
      return const Scaffold();
    }
    final List<QsLayer> layers = state.availableLayers.isNotEmpty
        ? state.availableLayers
        : const <QsLayer>[QsLayer.q, QsLayer.hd, QsLayer.sd];
    final bool showControl = state.hasControl && _controlPadVisible;
    final double bottomReserve = 78;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) _leave(context, state);
      },
      child: Scaffold(
        body: PageBackground(
          child: SafeArea(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final bool wide = constraints.maxWidth >= 900;
                if (constraints.maxWidth >= 1000 && constraints.maxHeight >= 490 && !state.isTv) {
                  return DesktopRoom(
                    leave: () => _leave(context, state),
                    stage: Column(children: [
                      Expanded(child: _ViewerStage(state: state)),
                      if (showControl) SizedBox(height: 206, child: _ControlPanel(
                        state: state, onKeyboard: () => _showRemoteKeyboard(context, state))),
                    ]),
                    tools: [
                      if (state.hasControl) TextButton(
                        onPressed: () => setState(() => _controlPadVisible = !_controlPadVisible),
                        child: const Text('控制')),
                      TextButton(onPressed: () => _showQuality(context, state, layers),
                        child: Text(_layerLabel(state.selectedQuality))),
                      IconButton(tooltip: '弹幕', onPressed: state.toggleDanmaku,
                        icon: Icon(state.showDanmaku ? Icons.subtitles : Icons.subtitles_off)),
                      IconButton(tooltip: state.speakerMuted ? '打开声音' : '静音',
                        onPressed: () => state.setSpeakerMuted(!state.speakerMuted),
                        icon: Icon(state.speakerMuted ? Icons.volume_off : Icons.volume_up)),
                    ],
                  );
                }
                final double horizontal = wide ? 28 : 14;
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
                                _ViewerTopBar(state: state),
                                const SizedBox(height: 8),
                                Expanded(child: _ViewerStage(state: state)),
                                if (showControl) ...<Widget>[
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    height: wide ? 206 : 188,
                                    child: _ControlPanel(
                                      state: state,
                                      onKeyboard: () => _showRemoteKeyboard(context, state),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 8),
                                _ViewerInfoBar(state: state),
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
                                icon: Icons.high_quality_rounded,
                                label: '画质',
                                autofocus: state.isTv,
                                onTap: () => _showQuality(context, state, layers),
                              ),
                              DockItem(
                                icon: state.showDanmaku
                                    ? Icons.subtitles_rounded
                                    : Icons.subtitles_off_rounded,
                                label: '弹幕',
                                active: state.showDanmaku,
                                onTap: state.toggleDanmaku,
                              ),
                              DockItem(
                                icon: state.speakerMuted
                                    ? Icons.volume_off_rounded
                                    : Icons.volume_up_rounded,
                                label: '声音',
                                active: !state.speakerMuted,
                                onTap: () => state.setSpeakerMuted(!state.speakerMuted),
                              ),
                              DockItem(
                                icon: state.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                                label: '麦克风',
                                active: state.micOn,
                                onTap: () => state.setMic(!state.micOn),
                              ),
                              DockItem(
                                icon: Icons.chat_bubble_rounded,
                                label: '聊天',
                                onTap: () => _showChat(context, state),
                              ),
                              DockItem(
                                icon: Icons.people_alt_rounded,
                                label: '成员',
                                onTap: () => showMemberSheet(context, state),
                              ),
                              if (state.hasControl)
                                DockItem(
                                  icon: Icons.touch_app_rounded,
                                  label: '控制',
                                  active: _controlPadVisible,
                                  onTap: () => setState(() => _controlPadVisible = !_controlPadVisible),
                                ),
                              DockItem(
                                icon: Icons.call_end_rounded,
                                label: '离开',
                                danger: true,
                                onTap: () => _leave(context, state),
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

  void _showQuality(BuildContext context, AppState state, List<QsLayer> layers) {
    showAppSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const SheetTitle(
            title: '选择画质',
            subtitle: '自动会跟随网络；可选档位受房主上限与已发布层限制。',
          ),
          const SizedBox(height: 14),
          QualityPicker(
            value: state.selectedQuality,
            available: layers,
            onChanged: (QsLayer layer) {
              state.setQuality(layer);
              Navigator.of(sheetContext).pop();
            },
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              const Icon(Icons.info_outline_rounded, size: 14, color: AppColors.inkFaint),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  state.selectedQuality == QsLayer.auto
                      ? '自动模式：当前生效档位 ${_layerLabel(state.effectiveQuality)}'
                      : '当前画质：${_layerLabel(state.effectiveQuality)}',
                  style: const TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showRemoteKeyboard(BuildContext context, AppState state) {
    showAppSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => _RemoteKeyboardSheet(state: state),
    );
  }

  Future<void> _leave(BuildContext context, AppState state) async {
    await state.leaveRoom();
    if (!context.mounted) return;
    Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
  }
}

class _ViewerTopBar extends StatelessWidget {
  const _ViewerTopBar({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final String title = state.room?.hostName.isNotEmpty == true
        ? '${state.room!.hostName} 的房间'
        : '房间';
    return Row(
      children: <Widget>[
        RoundIconButton(
          icon: Icons.arrow_back_rounded,
          tooltip: '离开房间',
          onTap: () async {
            await state.leaveRoom();
            if (context.mounted) {
              Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
            }
          },
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 1),
              Text(
                state.connected ? '正在观看 · ${state.members.length} 人' : '正在连接房间…',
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

class _ViewerStage extends StatelessWidget {
  const _ViewerStage({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: VideoView(
            renderer: state.rtc?.remoteVideo,
            placeholder: '等待房主画面…',
            hint: '房主开始共享后，画面会自动出现在这里',
          ),
        ),
        Positioned.fill(
          child: DanmakuLayer(messages: state.danmaku, enabled: state.showDanmaku),
        ),
        if (state.hasControl)
          const Positioned(
            left: 12,
            top: 12,
            child: RoomOverlayChip(
              label: '你正在控制房主电脑',
              icon: Icons.touch_app_rounded,
              color: Color(0xFFFFB06B),
            ),
          )
        else if (state.speakerMuted)
          const Positioned(
            left: 12,
            top: 12,
            child: RoomOverlayChip(
              label: '声音已静音',
              icon: Icons.volume_off_rounded,
              color: Colors.white70,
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

class _ViewerInfoBar extends StatelessWidget {
  const _ViewerInfoBar({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      radius: 20,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Wrap(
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
                  label: state.speakerMuted ? '已静音' : '声音开',
                  icon: state.speakerMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                  color: state.speakerMuted ? AppColors.inkSoft : AppColors.mint,
                ),
                StatusChip(
                  label: '画质 ${_layerLabel(state.selectedQuality == QsLayer.auto ? state.effectiveQuality : state.selectedQuality)}',
                  icon: Icons.high_quality_rounded,
                  color: AppColors.primary,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          MicMeter(level: state.micOn ? state.micLevel : 0, enabled: state.micOn),
          const SizedBox(width: 8),
          StatusChip(
            label: state.micOn ? '麦开' : (state.isMuted ? '已禁言' : '静音'),
            color: state.micOn ? AppColors.mint : AppColors.inkSoft,
            icon: state.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
          ),
        ],
      ),
    );
  }
}

/// 虚拟触控板 + 远程按键：把触控/点击/滚轮/键盘事件发给房主（Windows 端注入）。
class _ControlPanel extends StatelessWidget {
  const _ControlPanel({required this.state, required this.onKeyboard});

  final AppState state;
  final VoidCallback onKeyboard;

  void _click(int button) {
    final ControlSender? sender = state.control;
    if (sender == null) return;
    sender.button(button, true, _xFallback, _yFallback);
    sender.button(button, false, _xFallback, _yFallback);
  }

  static const double _xFallback = 0.5;
  static const double _yFallback = 0.5;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      padding: const EdgeInsets.all(9),
      radius: 20,
      shadow: false,
      child: Column(
        children: <Widget>[
          SizedBox(
            height: 34,
            child: Row(
              children: <Widget>[
                Expanded(child: _ToolButton(icon: Icons.mouse_rounded, label: '左键', onTap: () => _click(0))),
                const SizedBox(width: 6),
                Expanded(child: _ToolButton(icon: Icons.mouse_outlined, label: '右键', onTap: () => _click(2))),
                const SizedBox(width: 6),
                Expanded(
                  child: _ToolButton(
                    icon: Icons.unfold_more_rounded,
                    label: '滚轮↑',
                    onTap: () => state.sendControlWheel(120),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _ToolButton(
                    icon: Icons.unfold_less_rounded,
                    label: '滚轮↓',
                    onTap: () => state.sendControlWheel(-120),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(child: _ToolButton(icon: Icons.keyboard_rounded, label: '键盘', onTap: onKeyboard)),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Expanded(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                double nx(Offset local) => (local.dx / constraints.maxWidth).clamp(0.0, 1.0);
                double ny(Offset local) => (local.dy / constraints.maxHeight).clamp(0.0, 1.0);
                ControlSender? control() => state.control;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (DragUpdateDetails details) {
                    control()?.move(nx(details.localPosition), ny(details.localPosition));
                  },
                  onTapUp: (TapUpDetails details) {
                    final ControlSender? sender = control();
                    if (sender == null) return;
                    final double x = nx(details.localPosition);
                    final double y = ny(details.localPosition);
                    sender.button(0, true, x, y);
                    sender.button(0, false, x, y);
                  },
                  onLongPressStart: (LongPressStartDetails details) {
                    final ControlSender? sender = control();
                    if (sender == null) return;
                    final double x = nx(details.localPosition);
                    final double y = ny(details.localPosition);
                    sender.button(2, true, x, y);
                  },
                  onLongPressEnd: (LongPressEndDetails details) {
                    final ControlSender? sender = control();
                    if (sender == null) return;
                    final double x = nx(details.localPosition);
                    final double y = ny(details.localPosition);
                    sender.button(2, false, x, y);
                  },
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: AppColors.paperHi,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.lineSoft),
                    ),
                    child: const Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(Icons.touch_app_rounded, size: 16, color: AppColors.inkFaint),
                          SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '触控板：拖动移动指针 · 轻点左键 · 长按右键',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.paper,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 14, color: AppColors.inkSoft),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.inkSoft),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RemoteKeyboardSheet extends StatefulWidget {
  const _RemoteKeyboardSheet({required this.state});

  final AppState state;

  @override
  State<_RemoteKeyboardSheet> createState() => _RemoteKeyboardSheetState();
}

class _RemoteKeyboardSheetState extends State<_RemoteKeyboardSheet> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _sendText() {
    final String text = _controller.text;
    if (text.isEmpty) return;
    widget.state.sendControlText(text);
    _controller.clear();
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SheetTitle(
          title: '远程键盘',
          subtitle: '文字会发送到房主的电脑，请先让房主把光标放在输入框里。',
        ),
        const SizedBox(height: 14),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                autofocus: true,
                maxLength: 200,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _sendText(),
                decoration: const InputDecoration(
                  hintText: '输入要发送的文字…',
                  prefixIcon: Icon(Icons.keyboard_rounded, size: 19),
                  counterText: '',
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _sendText,
              style: FilledButton.styleFrom(minimumSize: const Size(0, 50), padding: const EdgeInsets.symmetric(horizontal: 16)),
              child: const Icon(Icons.send_rounded, size: 19),
            ),
          ],
        ),
        const SizedBox(height: 14),
        const Text('常用按键', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppColors.inkSoft)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final (String code, String label) in <(String, String)>[
              ('Enter', '回车'),
              ('Backspace', '退格'),
              ('Tab', 'Tab'),
              ('Escape', 'Esc'),
              ('Delete', '删除'),
              ('Space', '空格'),
              ('ArrowUp', '↑ 上'),
              ('ArrowDown', '↓ 下'),
              ('ArrowLeft', '← 左'),
              ('ArrowRight', '→ 右'),
            ])
              OutlinedButton(
                onPressed: () => widget.state.sendControlKey(code),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                  backgroundColor: AppColors.paperHi,
                  textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                ),
                child: Text(label),
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Row(
          children: <Widget>[
            Icon(Icons.info_outline_rounded, size: 14, color: AppColors.inkFaint),
            SizedBox(width: 5),
            Expanded(
              child: Text(
                '远程控制只在房主授权后生效；房主可以随时收回。',
                style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
              ),
            ),
          ],
        ),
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
