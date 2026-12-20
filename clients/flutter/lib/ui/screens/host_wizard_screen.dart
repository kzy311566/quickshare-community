import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/webrtc_service.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/digit_code.dart';
import '../widgets/page_background.dart';
import '../widgets/squircle_card.dart';
import 'host_room_screen.dart';

/// 房主向导：准备 → 性能检测 → 采集设置 → 画质上限 → 配对码。
class HostWizardScreen extends StatefulWidget {
  const HostWizardScreen({super.key});

  @override
  State<HostWizardScreen> createState() => _HostWizardScreenState();
}

class _HostWizardScreenState extends State<HostWizardScreen> {
  int _step = 0;
  bool _mic = false;
  bool _systemAudio = false;

  Future<String?> _chooseDisplay() async {
    try {
      final screens = await WebRtcService.displays().timeout(const Duration(seconds: 8));
      if (!mounted) return null;
      if (screens.isEmpty) throw StateError('no display');
      return await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('选择要共享的显示器'),
          children: [
            for (final entry in screens.entries)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, entry.key),
                child: Row(children: [
                  const Icon(Icons.desktop_windows_outlined),
                  const SizedBox(width: 12),
                  Expanded(child: Text(entry.value.isEmpty ? '显示器 ${entry.key}' : entry.value)),
                  const Text('开始共享', style: TextStyle(color: AppColors.primary)),
                ]),
              ),
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          ],
        ),
      );
    } catch (_) {
      if (mounted) context.read<AppState>().showToast('无法读取显示器，请检查显示设置后重试');
      return null;
    }
  }

  void _goTo(int step) {
    if (step == 1) {
      final AppState state = context.read<AppState>();
      if (state.recommendation == null && !state.diagnosing) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) state.diagnose();
        });
      }
    }
    setState(() => _step = step);
  }

  void _back() {
    final AppState state = context.read<AppState>();
    if (state.busy && _step == 3) return;
    if (_step == 0) {
      Navigator.of(context).maybePop();
    } else if (_step < 4) {
      _goTo(_step - 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        if (_step > 0 && _step < 4 && !(state.busy && _step == 3)) {
          _goTo(_step - 1);
        }
      },
      child: Scaffold(
        body: PageBackground(
          child: SafeArea(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final EdgeInsets pad = Insets.pageFor(constraints.maxWidth);
                return Column(
                  children: <Widget>[
                    Padding(
                      padding: EdgeInsets.fromLTRB(pad.left, pad.top, pad.right, 0),
                      child: _WizardTopBar(step: _step, onBack: _back, canBack: _step < 4),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(pad.left, 10, pad.right, 14),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 240),
                              switchInCurve: Curves.easeOutCubic,
                              transitionBuilder: (Widget child, Animation<double> animation) {
                                return FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0.03, 0),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                );
                              },
                              child: KeyedSubtree(
                                key: ValueKey<int>(_step),
                                child: _buildStep(context, state),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_step != 4)
                      Padding(
                        padding: EdgeInsets.fromLTRB(pad.left, 6, pad.right, pad.bottom),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: _buildNav(context, state),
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

  Widget _buildStep(BuildContext context, AppState state) {
    switch (_step) {
      case 0:
        return _StepPrepare();
      case 1:
        return _StepDiagnose(state: state);
      case 2:
        return _StepCapture(
          mic: _mic,
          systemAudio: _systemAudio,
          onMicChanged: (bool value) => setState(() => _mic = value),
          onSystemAudioChanged: (bool value) => setState(() => _systemAudio = value),
        );
      case 3:
        return _StepQuality(state: state);
      default:
        return _StepCreated(
          code: state.room?.code ?? '------',
          state: state,
        );
    }
  }

  Widget _buildNav(BuildContext context, AppState state) {
    final bool busy = state.busy;
    final bool canNext = _step == 1
        ? state.recommendation != null && !state.diagnosing && !busy
        : !busy;
    return Row(
      children: <Widget>[
        if (_step > 0) ...<Widget>[
          Expanded(
            child: OutlinedButton.icon(
              onPressed: busy ? null : () => _goTo(_step - 1),
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('上一步'),
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          flex: _step > 0 ? 2 : 1,
          child: PillButton(
            key: const ValueKey<String>('wizard-next'),
            label: _step == 3 ? '创建房间' : '下一步',
            icon: _step == 3 ? Icons.add_link_rounded : Icons.arrow_forward_rounded,
            expand: true,
            busy: _step == 3 && busy,
            onPressed: canNext
                ? () async {
                    if (_step == 3) {
                      final display = AppConfig.isWindows ? await _chooseDisplay() : null;
                      if (!mounted || state.busy || (AppConfig.isWindows && display == null)) return;
                      final bool ok = await state.hostRoom(
                        displayId: display,
                        systemAudio: _systemAudio,
                        mic: _mic,
                      );
                      if (!ok || !mounted) return;
                      setState(() => _step = 4);
                    } else {
                      _goTo(_step + 1);
                    }
                  }
                : null,
          ),
        ),
      ],
    );
  }
}

String _layerName(QsLayer layer) => switch (layer) {
      QsLayer.q => '原画',
      QsLayer.hd => '高清',
      QsLayer.sd => '流畅',
      QsLayer.auto => '自动',
    };

class _WizardTopBar extends StatelessWidget {
  const _WizardTopBar({required this.step, required this.onBack, required this.canBack});

  final int step;
  final VoidCallback onBack;
  final bool canBack;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Material(
          color: AppColors.paper,
          shape: const CircleBorder(side: BorderSide(color: AppColors.line)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: canBack ? onBack : null,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Icon(
                canBack ? Icons.arrow_back_rounded : Icons.check_rounded,
                size: 20,
                color: canBack ? AppColors.ink : AppColors.mint,
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    step == 4 ? '房间已创建' : '创建共享',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                  const Spacer(),
                  Text(
                    '${step + 1} / 5',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.inkSoft),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  for (int i = 0; i < 5; i++) ...<Widget>[
                    Expanded(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        height: 4,
                        decoration: BoxDecoration(
                          color: i <= step ? AppColors.primary : AppColors.line,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    if (i != 4) const SizedBox(width: 5),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Eyebrow extends StatelessWidget {
  const _Eyebrow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.1,
        color: AppColors.primary,
      ),
    );
  }
}

class _StepPrepare extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _Eyebrow('共享准备'),
        const SizedBox(height: 10),
        const Text(
          '把这一屏，\n分享给房间里的每个人',
          style: TextStyle(fontSize: 29, height: 1.28, fontWeight: FontWeight.w800, letterSpacing: -0.3),
        ),
        const SizedBox(height: 10),
        const Text(
          '开始时会弹出系统「屏幕录制」授权，请选择要共享的屏幕。',
          style: TextStyle(fontSize: 13.5, color: AppColors.inkSoft, height: 1.6),
        ),
        const SizedBox(height: 20),
        const _ShareArt(),
        const SizedBox(height: 18),
        const _InfoRow(
          icon: Icons.high_quality_rounded,
          color: AppColors.primary,
          title: '三档画质，按网络推荐',
          subtitle: '原画 / 高清 / 流畅，只发布选中档及以下，避免占满上行。',
        ),
        const _InfoRow(
          icon: Icons.mic_none_rounded,
          color: AppColors.mint,
          title: '麦克风进房即用',
          subtitle: '随时可在房间底部静音或重新打开。',
        ),
        _InfoRow(
          icon: Icons.volume_up_rounded,
          color: AppColors.accent,
          title: '系统声音',
          subtitle: AppConfig.isWindows
              ? 'Windows 支持采集系统声音；采集失败会自动降级，不中断共享。'
              : 'Android 需 10+ 且部分机型不支持；失败时自动降级，不中断共享。',
        ),
        const _InfoRow(
          icon: Icons.shield_outlined,
          color: AppColors.primary,
          title: '房间由你做主',
          subtitle: '6 位配对码进房；可随时踢人、禁言、授予或收回控制权。',
        ),
      ],
    );
  }
}

class _ShareArt extends StatelessWidget {
  const _ShareArt();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 150,
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[Color(0xFFDCE9FF), Color(0xFFF7FAFF)],
        ),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.line),
      ),
      child: Stack(
        children: <Widget>[
          Positioned(
            right: -30,
            top: -36,
            child: Container(
              width: 130,
              height: 130,
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.15),
                shape: BoxShape.circle,
              ),
            ),
          ),
          Center(
            child: Container(
              width: 216,
              height: 126,
              decoration: BoxDecoration(
                color: AppColors.stage,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: const <BoxShadow>[
                  BoxShadow(color: Color(0x3324354E), blurRadius: 22, offset: Offset(0, 12)),
                ],
              ),
              child: Stack(
                children: <Widget>[
                  const Center(
                    child: Icon(Icons.screen_share_rounded, color: Color(0xFFB9CEFF), size: 38),
                  ),
                  Positioned(
                    left: 10,
                    top: 9,
                    child: Row(
                      children: <Widget>[
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(color: Color(0xFFFF8A65), shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 4),
                        const Text(
                          'LIVE',
                          style: TextStyle(color: Colors.white70, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 0.6),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Positioned(
            right: 16,
            bottom: 18,
            child: _TinyBadge(icon: Icons.bolt_rounded, label: '低延迟', color: AppColors.accent),
          ),
        ],
      ),
    );
  }
}

class _TinyBadge extends StatelessWidget {
  const _TinyBadge({required this.icon, required this.label, required this.color});

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(label, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: AppColors.ink)),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(fontSize: 12, color: AppColors.inkSoft, height: 1.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StepDiagnose extends StatelessWidget {
  const _StepDiagnose({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final QualityRecommendation? rec = state.recommendation;
    if (state.diagnosing || (state.busy && rec == null)) {
      return _DiagnoseProgress(text: state.busyText ?? '正在检测屏幕与上行带宽…');
    }
    if (rec == null) {
      return _DiagnoseError(
        message: state.diagnoseError ?? '还没有完成检测。点击下方按钮重新检测。',
        onRetry: state.diagnose,
      );
    }
    final bool estimated = state.measuredUplinkMbps == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _Eyebrow('性能检测'),
        const SizedBox(height: 10),
        const Text(
          '画质已为你选好',
          style: TextStyle(fontSize: 29, height: 1.25, fontWeight: FontWeight.w800, letterSpacing: -0.3),
        ),
        const SizedBox(height: 10),
        Text(
          estimated
              ? '上行测速没有成功，暂时用保守值 20 Mbps 估算。你可以重试，或直接使用推荐结果。'
              : '根据屏幕信息与本次上行测速，推荐下面的画质档位。',
          style: TextStyle(
            fontSize: 13.5,
            height: 1.6,
            color: estimated ? AppColors.amber : AppColors.inkSoft,
          ),
        ),
        const SizedBox(height: 18),
        SquircleCard(
          padding: const EdgeInsets.all(20),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[Color(0xFFE7F0FF), Color(0xFFF9FBFF)],
          ),
          borderColor: const Color(0xFFC9DBF8),
          child: Row(
            children: <Widget>[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  gradient: AppColors.brandVivid,
                  borderRadius: BorderRadius.circular(17),
                  boxShadow: AppTheme.blueShadow,
                ),
                child: const Icon(Icons.hd_rounded, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            _layerName(rec.layer),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, height: 1.1),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: const Text(
                            '推荐',
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${rec.width}×${rec.height} @ ${rec.fps} fps',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.inkSoft),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Expanded(
              child: _StatTile(
                icon: Icons.upload_rounded,
                label: '上行',
                value: estimated ? '≈ 20.0 Mbps' : '${rec.uplinkMbps.toStringAsFixed(1)} Mbps',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatTile(
                icon: Icons.savings_outlined,
                label: '可用预算',
                value: '${rec.budgetKbps} kbps',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatTile(
                icon: Icons.speed_rounded,
                label: '码率',
                value: '${rec.bitrateKbps} kbps',
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.info_outline_rounded, size: 15, color: AppColors.inkFaint),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '${rec.reason}${estimated ? '（估算）' : ''}',
                style: const TextStyle(fontSize: 12, color: AppColors.inkSoft, height: 1.5),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: state.diagnosing ? null : state.diagnose,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('重新检测'),
          ),
        ),
        const SizedBox(height: 2),
        const Text(
          '下一步可以手动下调分辨率、帧率或码率上限，例如 Wi-Fi 不稳定时。',
          style: TextStyle(fontSize: 12, color: AppColors.inkFaint, height: 1.5),
        ),
      ],
    );
  }
}

class _DiagnoseProgress extends StatelessWidget {
  const _DiagnoseProgress({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 42),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 92,
              height: 92,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  const SizedBox(
                    width: 92,
                    height: 92,
                    child: CircularProgressIndicator(strokeWidth: 5, backgroundColor: AppColors.primarySoft),
                  ),
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: AppColors.paper,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: AppColors.lineSoft),
                    ),
                    child: const Icon(Icons.speed_rounded, color: AppColors.primary, size: 28),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            const Text(
              '正在读取屏幕信息并测试上传速度，约需几秒。',
              style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}

class _DiagnoseError extends StatelessWidget {
  const _DiagnoseError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 30),
      child: SquircleCard(
        child: Column(
          children: <Widget>[
            Container(
              width: 56,
              height: 56,
              decoration: const BoxDecoration(color: AppColors.amberSoft, shape: BoxShape.circle),
              child: const Icon(Icons.wifi_tethering_error_rounded, color: AppColors.amber, size: 28),
            ),
            const SizedBox(height: 14),
            const Text('检测没有完成', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: AppColors.inkSoft, height: 1.5),
            ),
            const SizedBox(height: 16),
            PillButton(
              label: '重新检测',
              icon: Icons.refresh_rounded,
              busy: false,
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.icon, required this.label, required this.value});

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.paper,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 13, color: AppColors.inkFaint),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: AppColors.inkSoft),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}

class _StepCapture extends StatelessWidget {
  const _StepCapture({
    required this.mic,
    required this.systemAudio,
    required this.onMicChanged,
    required this.onSystemAudioChanged,
  });

  final bool mic;
  final bool systemAudio;
  final ValueChanged<bool> onMicChanged;
  final ValueChanged<bool> onSystemAudioChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _Eyebrow('采集设置'),
        const SizedBox(height: 10),
        const Text(
          '想让大家听到什么？',
          style: TextStyle(fontSize: 29, height: 1.25, fontWeight: FontWeight.w800, letterSpacing: -0.3),
        ),
        const SizedBox(height: 10),
        const Text(
          '这些选项只影响本次共享，进入房间后仍可随时开关。',
          style: TextStyle(fontSize: 13.5, color: AppColors.inkSoft, height: 1.6),
        ),
        const SizedBox(height: 20),
        _ToggleTile(
          switchKey: const ValueKey<String>('wizard-mic-switch'),
          icon: Icons.mic_none_rounded,
          color: AppColors.mint,
          title: '共享麦克风',
          subtitle: mic ? '进房后自动开麦；你可以在房间底部随时静音' : '本次共享不开麦克风，只共享画面',
          value: mic,
          onChanged: onMicChanged,
        ),
        const SizedBox(height: 12),
        _ToggleTile(
          switchKey: const ValueKey<String>('wizard-system-audio-switch'),
          icon: Icons.volume_up_rounded,
          color: AppColors.primary,
          title: '共享系统声音',
          subtitle: systemAudio ? '采集电脑正在播放的声音' : '不采集电脑声音，只共享画面与麦克风',
          value: systemAudio,
          onChanged: onSystemAudioChanged,
          footnote: AppConfig.isWindows
              ? 'Windows 会尝试采集系统正在播放的声音。若设备不支持，会自动降级为仅画面 + 麦克风，不会中断共享。'
              : 'Android 需 10+ 且部分机型/应用不支持。采集失败会自动降级为仅画面 + 麦克风，不会中断共享。',
        ),
      ],
    );
  }
}

class _ToggleTile extends StatelessWidget {
  const _ToggleTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.footnote,
    this.switchKey,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? footnote;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: const TextStyle(fontSize: 12, color: AppColors.inkSoft, height: 1.45)),
                  ],
                ),
              ),
              Switch(key: switchKey, value: value, onChanged: onChanged),
            ],
          ),
          if (footnote != null) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
              decoration: BoxDecoration(
                color: AppColors.paperHi,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(Icons.info_outline_rounded, size: 15, color: AppColors.inkFaint),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      footnote!,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.inkSoft, height: 1.55),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StepQuality extends StatelessWidget {
  const _StepQuality({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final QualityCaps caps = state.caps;
    final QualityRecommendation? rec = state.recommendation;
    final int sliderValue = (caps.maxBitrateKbps ?? 30000).clamp(2500, 30000);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _Eyebrow('画质上限'),
        const SizedBox(height: 10),
        const Text(
          '在清晰与流畅之间，\n留一点余量。',
          style: TextStyle(fontSize: 29, height: 1.28, fontWeight: FontWeight.w800, letterSpacing: -0.3),
        ),
        const SizedBox(height: 10),
        const Text(
          '只发布下方所选档位及以下，避免三档 simulcast 同时占满上行带宽。',
          style: TextStyle(fontSize: 13.5, color: AppColors.inkSoft, height: 1.6),
        ),
        const SizedBox(height: 16),
        if (rec != null)
          SquircleCard(
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[Color(0xFFE7F0FF), Color(0xFFF8FBFF)],
            ),
            borderColor: const Color(0xFFC9DBF8),
            child: Row(
              children: <Widget>[
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.high_quality_rounded, color: Colors.white, size: 21),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '当前推荐：${_layerName(rec.layer)} · ${rec.width}×${rec.height} @ ${rec.fps} fps',
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, height: 1.4),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${rec.bitrateKbps} kbps${caps.isCustom ? ' · 自定义上限：${caps.summary}' : ' · 自动设置'}',
                        style: const TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 18),
        const _FieldLabel('分辨率上限'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _SelectPill(
              label: '自动',
              selected: caps.maxHeight == null,
              onTap: () => state.updateCaps(QualityCaps(
                maxFps: caps.maxFps,
                maxBitrateKbps: caps.maxBitrateKbps,
              )),
            ),
            for (final int height in <int>[2160, 1440, 1080, 720])
              _SelectPill(
                label: '${height}p',
                selected: caps.maxHeight == height,
                onTap: () => state.updateCaps(caps.copyWith(maxHeight: height)),
              ),
          ],
        ),
        const SizedBox(height: 18),
        const _FieldLabel('帧率上限'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _SelectPill(
              label: '自动',
              selected: caps.maxFps == null,
              onTap: () => state.updateCaps(QualityCaps(
                maxHeight: caps.maxHeight,
                maxBitrateKbps: caps.maxBitrateKbps,
              )),
            ),
            for (final int fps in <int>[30, 60, 90, 120])
              _SelectPill(
                label: '$fps fps',
                selected: caps.maxFps == fps,
                onTap: () => state.updateCaps(caps.copyWith(maxFps: fps)),
              ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          children: <Widget>[
            const _FieldLabel('码率上限'),
            const Spacer(),
            Text(
              caps.maxBitrateKbps == null
                  ? '自动'
                  : '${(caps.maxBitrateKbps! / 1000).toStringAsFixed(1)} Mbps',
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppColors.primary),
            ),
          ],
        ),
        Slider(
          value: sliderValue.toDouble(),
          min: 2500,
          max: 30000,
          divisions: 55,
          label: '${(sliderValue / 1000).toStringAsFixed(1)} Mbps',
          onChanged: (double value) => state.updateCaps(caps.copyWith(maxBitrateKbps: value.round())),
        ),
        Row(
          children: <Widget>[
            const Text('2.5 Mbps', style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint)),
            const Spacer(),
            InkWell(
              onTap: caps.maxBitrateKbps == null
                  ? null
                  : () => state.updateCaps(QualityCaps(
                        maxHeight: caps.maxHeight,
                        maxFps: caps.maxFps,
                      )),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Text(
                  caps.maxBitrateKbps == null ? '拖动滑块可自定义' : '恢复自动码率',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: caps.maxBitrateKbps == null ? AppColors.inkFaint : AppColors.primary,
                  ),
                ),
              ),
            ),
            const Spacer(),
            const Text('30 Mbps', style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint)),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            const Icon(Icons.tune_rounded, size: 15, color: AppColors.inkFaint),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                '帧率会自动跟随屏幕刷新率，不会超过上限。${caps.isCustom ? ' 当前为自定义上限。' : ''}',
                style: const TextStyle(fontSize: 11.5, color: AppColors.inkSoft, height: 1.5),
              ),
            ),
            if (caps.isCustom)
              TextButton(
                onPressed: state.resetCaps,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('恢复推荐', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
      ],
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.inkSoft),
    );
  }
}

class _SelectPill extends StatelessWidget {
  const _SelectPill({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? AppColors.primary : AppColors.paper,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: selected ? AppColors.primary : AppColors.line),
            boxShadow: selected ? AppTheme.blueShadow : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : AppColors.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _StepCreated extends StatelessWidget {
  const _StepCreated({required this.code, required this.state});

  final String code;
  final AppState state;

  Future<void> _copyCode(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (context.mounted) state.showToast('已复制配对码');
  }

  Future<void> _copyInvite(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: '我在用快享共享屏幕，打开快享输入配对码 $code 加入房间。'));
    if (context.mounted) state.showToast('已复制邀请文案');
  }

  @override
  Widget build(BuildContext context) {
    final String quality = state.hostMaxLayer == null ? '' : _layerName(state.hostMaxLayer!);
    return Column(
      children: <Widget>[
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: AppColors.mintSoft,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.mint.withValues(alpha: 0.25)),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.check_circle_rounded, size: 15, color: AppColors.mint),
              SizedBox(width: 5),
              Text('房间已创建', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.mint)),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const Text('把配对码发给朋友', style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800, height: 1.25)),
        const SizedBox(height: 8),
        const Text(
          '朋友打开快享 → 我是房客 → 输入下方 6 位数字。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: AppColors.inkSoft, height: 1.5),
        ),
        const SizedBox(height: 20),
        SquircleCard(
          padding: const EdgeInsets.fromLTRB(18, 24, 18, 20),
          child: Column(
            children: <Widget>[
              DigitCode(key: const ValueKey<String>('wizard-code'), code: code, slot: 48, gap: 7),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  StatusChip(
                    icon: Icons.hd_rounded,
                    label: '画质上限 ${quality.isEmpty ? '自动' : quality}',
                    color: AppColors.primary,
                  ),
                  const StatusChip(
                    icon: Icons.people_alt_outlined,
                    label: '最多 50 人',
                    color: AppColors.inkSoft,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 10,
          runSpacing: 10,
          children: <Widget>[
            OutlinedButton.icon(
              key: const ValueKey<String>('wizard-copy-code'),
              onPressed: code.length == 6 ? () => _copyCode(context) : null,
              icon: const Icon(Icons.copy_rounded, size: 17),
              label: const Text('复制配对码'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
            ),
            OutlinedButton.icon(
              onPressed: code.length == 6 ? () => _copyInvite(context) : null,
              icon: const Icon(Icons.chat_bubble_outline_rounded, size: 17),
              label: const Text('复制邀请文案'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
            ),
          ],
        ),
        const SizedBox(height: 20),
        PillButton(
          key: const ValueKey<String>('wizard-enter'),
          label: '进入房间',
          icon: Icons.meeting_room_rounded,
          expand: true,
          autofocus: true,
          onPressed: () {
            Navigator.of(context).pushReplacement(
              MaterialPageRoute<void>(builder: (_) => const HostRoomScreen()),
            );
          },
        ),
        const SizedBox(height: 8),
        const Text(
          '进入后可以看到自己的屏幕预览；朋友输入配对码即可加入。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
        ),
      ],
    );
  }
}
