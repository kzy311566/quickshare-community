import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../theme.dart';

/// 远端/本地视频视图：深色舞台 + 圆角；没有流时给出明确的等待提示。
class VideoView extends StatelessWidget {
  const VideoView({
    super.key,
    required this.renderer,
    this.placeholder = '等待画面…',
    this.hint,
    this.radius = AppTheme.radius,
  });

  final RTCVideoRenderer? renderer;
  final String placeholder;
  final String? hint;
  final double radius;

  bool get _hasStream => renderer?.srcObject != null;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[AppColors.stage, AppColors.stageDeep],
          ),
        ),
        child: SizedBox.expand(
          child: _hasStream
              ? RTCVideoView(
                  renderer!,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                )
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.07),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
                          ),
                          child: const Icon(Icons.cast_rounded, color: Color(0xFFB9CEFF), size: 30),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          placeholder,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Color(0xFFEAF0FB),
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (hint != null) ...<Widget>[
                          const SizedBox(height: 6),
                          Text(
                            hint!,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.52),
                              fontSize: 12,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
