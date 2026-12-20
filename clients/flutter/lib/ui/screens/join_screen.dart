import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/config.dart';
import '../../core/models.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/page_background.dart';
import '../widgets/pair_code_field.dart';
import '../widgets/pin_pad.dart';
import '../widgets/squircle_card.dart';
import 'viewer_room_screen.dart';

/// 房客加入页：6 位配对码（TV 配大号数字键盘）+ 手机端附近电视列表。
class JoinScreen extends StatefulWidget {
  const JoinScreen({super.key, this.embedded = false});
  final bool embedded;

  @override
  State<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends State<JoinScreen> {
  late final AppState _state = context.read<AppState>();
  final TextEditingController _controller = TextEditingController();
  final FocusNode _codeFocus = FocusNode();
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onCodeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && AppConfig.isAndroid && !_state.isTv) _state.startDiscovery();
    });
  }

  void _onCodeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onCodeChanged);
    if (AppConfig.isAndroid && !_state.isTv) _state.stopDiscovery();
    _controller.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  void _goRoom() {
    if (_navigated || !mounted) return;
    _navigated = true;
    if (widget.embedded) {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ViewerRoomScreen()))
          .whenComplete(() => _navigated = false);
      return;
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(builder: (_) => const ViewerRoomScreen()),
    );
  }

  Future<void> _join() async {
    if (_state.busy || _navigated) return;
    final String code = _controller.text.trim();
    if (code.length != 6) {
      _state.showToast('请输入 6 位数字配对码');
      return;
    }
    final bool ok = await _state.join(code);
    if (!ok) return;
    _goRoom();
  }

  void _onDigit(String digit) {
    if (_controller.text.length >= 6) return;
    _controller.text = '${_controller.text}$digit';
  }

  void _onBackspace() {
    final String text = _controller.text;
    if (text.isEmpty) return;
    _controller.text = text.substring(0, text.length - 1);
  }

  Future<void> _paste() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    final String digits = (data?.text ?? '').replaceAll(RegExp(r'[^0-9]'), '');
    if (!mounted) return;
    if (digits.isEmpty) {
      _state.showToast('剪贴板里没有数字');
      return;
    }
    _controller.text = digits.substring(0, digits.length > 6 ? 6 : digits.length);
    _codeFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    // 手机当电视麦克风：电视同意配对后 AppState 会自动 join，这里跟着进房间。
    if (!widget.embedded && !_navigated && state.room != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _goRoom());
    }
    final List<LanDevice> tvs = state.lanDevices
        .where((LanDevice device) => device.isTv)
        .toList(growable: false);
    final bool ready = _controller.text.length == 6;
    if (widget.embedded) {
      return _CodeCard(controller: _controller, focusNode: _codeFocus,
        ready: ready, busy: state.busy, onJoin: _join, onPaste: _paste,
        onSubmitted: (_) => _join());
    }
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final EdgeInsets pad = Insets.pageFor(constraints.maxWidth);
              return SingleChildScrollView(
                padding: pad,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _TopBar(onBack: () => Navigator.of(context).maybePop()),
                        const SizedBox(height: 22),
                        if (state.isTv)
                          _TvJoinBody(
                            controller: _controller,
                            focusNode: _codeFocus,
                            ready: ready,
                            busy: state.busy,
                            onJoin: _join,
                            onDigit: _onDigit,
                            onBackspace: _onBackspace,
                            onClear: () => _controller.clear(),
                          )
                        else ...<Widget>[
                          SizedBox(
                            width: double.infinity,
                            child: _CodeCard(
                              controller: _controller,
                              focusNode: _codeFocus,
                              ready: ready,
                              busy: state.busy,
                              onJoin: _join,
                              onPaste: _paste,
                              onSubmitted: (_) {
                                if (ready) _join();
                              },
                            ),
                          ),
                          if (AppConfig.isAndroid) ...[
                          const SizedBox(height: 28),
                          _NearbyHeader(searching: state.discoveryRunning),
                          const SizedBox(height: 10),
                          if (tvs.isEmpty)
                            const _EmptyTvCard()
                          else
                            for (final LanDevice device in tvs) ...<Widget>[
                              _TvDeviceCard(
                                device: device,
                                onTap: () => _pairWithTv(device),
                              ),
                              const SizedBox(height: 10),
                            ],
                          ],
                        ],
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

  void _pairWithTv(LanDevice device) {
    _state.pairWithTv(device);
    _state.showToast('已请求配对，请在电视上确认');
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Material(
          color: AppColors.paper,
          shape: const CircleBorder(side: BorderSide(color: AppColors.line)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onBack,
            child: const SizedBox(
              width: 40,
              height: 40,
              child: Icon(Icons.arrow_back_rounded, size: 20, color: AppColors.ink),
            ),
          ),
        ),
        const SizedBox(width: 12),
        const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('加入房间', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            SizedBox(height: 1),
            Text('输入房主给你的配对码', style: TextStyle(fontSize: 12, color: AppColors.inkSoft)),
          ],
        ),
      ],
    );
  }
}

class _CodeCard extends StatelessWidget {
  const _CodeCard({
    required this.controller,
    required this.focusNode,
    required this.ready,
    required this.busy,
    required this.onJoin,
    required this.onPaste,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool ready;
  final bool busy;
  final VoidCallback onJoin;
  final VoidCallback onPaste;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: AppColors.primarySoft,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(Icons.dialpad_rounded, color: AppColors.primary, size: 18),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('6 位配对码', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                    SizedBox(height: 1),
                    Text('向房主要配对码，输入后即可观看', style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft)),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: onPaste,
                icon: const Icon(Icons.content_paste_rounded, size: 15),
                label: const Text('粘贴'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: AppColors.inkSoft,
                  textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          PairCodeField(
            key: const ValueKey<String>('join-code-field'),
            controller: controller,
            focusNode: focusNode,
            autofocus: true,
            onSubmitted: onSubmitted,
          ),
          const SizedBox(height: 16),
          PillButton(
            key: const ValueKey<String>('join-submit'),
            label: '加入房间',
            icon: Icons.login_rounded,
            expand: true,
            busy: busy,
            onPressed: ready && !busy ? onJoin : null,
          ),
        ],
      ),
    );
  }
}

class _TvJoinBody extends StatelessWidget {
  const _TvJoinBody({
    required this.controller,
    required this.focusNode,
    required this.ready,
    required this.busy,
    required this.onJoin,
    required this.onDigit,
    required this.onBackspace,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool ready;
  final bool busy;
  final VoidCallback onJoin;
  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          flex: 5,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                '输入配对码',
                style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800, height: 1.2),
              ),
              const SizedBox(height: 10),
              const Text(
                '用遥控器方向键选择右侧数字，按 OK 输入。\n输满 6 位后选择「加入房间」。',
                style: TextStyle(fontSize: 15, color: AppColors.inkSoft, height: 1.6),
              ),
              const SizedBox(height: 26),
              PairCodeField(
                controller: controller,
                focusNode: focusNode,
                readOnly: true,
                large: true,
              ),
              const SizedBox(height: 24),
              PillButton(
                key: const ValueKey<String>('join-submit'),
                label: '加入房间',
                icon: Icons.login_rounded,
                expand: true,
                busy: busy,
                onPressed: ready && !busy ? onJoin : null,
              ),
            ],
          ),
        ),
        const SizedBox(width: 56),
        Expanded(
          flex: 6,
          child: Column(
            children: <Widget>[
              PinPad(onDigit: onDigit, onBackspace: onBackspace, onClear: onClear),
              const SizedBox(height: 14),
              const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(Icons.keyboard_rounded, size: 15, color: AppColors.inkFaint),
                  SizedBox(width: 5),
                  Text('方向键移动 · OK 选择', style: TextStyle(fontSize: 13, color: AppColors.inkFaint)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _NearbyHeader extends StatelessWidget {
  const _NearbyHeader({required this.searching});

  final bool searching;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        const Icon(Icons.tv_rounded, size: 18, color: AppColors.inkSoft),
        const SizedBox(width: 6),
        const Text('附近的电视', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        const Spacer(),
        if (searching) const StatusChip(label: '搜索中', icon: Icons.radar_rounded),
      ],
    );
  }
}

class _EmptyTvCard extends StatelessWidget {
  const _EmptyTvCard();

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.paperHi,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.lineSoft),
            ),
            child: const Icon(Icons.tv_off_rounded, color: AppColors.inkFaint, size: 20),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('暂未发现附近的电视', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                SizedBox(height: 3),
                Text(
                  '确认电视已打开快享并连接同一 Wi-Fi，或直接使用上方的 6 位配对码。',
                  style: TextStyle(fontSize: 12, color: AppColors.inkSoft, height: 1.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TvDeviceCard extends StatelessWidget {
  const _TvDeviceCard({required this.device, required this.onTap});

  final LanDevice device;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool hasCode = device.roomCode?.isNotEmpty ?? false;
    return SquircleCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      radius: 20,
      child: Row(
        children: <Widget>[
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.tv_rounded, color: AppColors.primary, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  device.name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                ),
                const SizedBox(height: 2),
                Text(
                  hasCode ? '房间 ${device.roomCode} · 可把手机当电视麦克风' : '电视还没有进入房间',
                  style: const TextStyle(fontSize: 12, color: AppColors.inkSoft),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (hasCode)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.mintSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                '配对',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.mint),
              ),
            ),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right_rounded, color: AppColors.inkFaint),
        ],
      ),
    );
  }
}
