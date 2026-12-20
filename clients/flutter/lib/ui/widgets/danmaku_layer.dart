import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/models.dart';

class _DmItem {
  _DmItem({
    required this.id,
    required this.text,
    required this.born,
    required this.lane,
  });

  final String id;
  final String text;
  final double born;
  final int lane;
}

/// 弹幕层：从右向左滚动，最多 5 条轨道，8s 生命周期。
///
/// 只有存在弹幕时才运行 ticker，静止时零重绘；[enabled] 关闭时不显示。
class DanmakuLayer extends StatefulWidget {
  const DanmakuLayer({
    super.key,
    required this.messages,
    this.enabled = true,
    this.maxLanes = 5,
  });

  final List<ChatMessage> messages;
  final bool enabled;
  final int maxLanes;

  @override
  State<DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<DanmakuLayer> with SingleTickerProviderStateMixin {
  static const double _lifeSeconds = 8;
  static const int _maxSeen = 240;

  final Stopwatch _clock = Stopwatch()..start();
  late final Ticker _ticker;
  final List<_DmItem> _items = <_DmItem>[];
  final Set<String> _seen = <String>{};
  double _now = 0;
  int _laneCursor = 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _ingest();
  }

  void _onTick(Duration _) {
    if (!mounted) return;
    if (_items.isEmpty) {
      if (_ticker.isActive) _ticker.stop();
      return;
    }
    setState(() {
      _now = _clock.elapsedMicroseconds / 1000000.0;
      _items.removeWhere((_DmItem item) => _now - item.born > _lifeSeconds);
    });
    if (_items.isEmpty && _ticker.isActive) _ticker.stop();
  }

  void _ingest() {
    _now = _clock.elapsedMicroseconds / 1000000.0;
    for (final ChatMessage message in widget.messages) {
      if (!_seen.add(message.id)) continue;
      final int lane = _laneCursor % widget.maxLanes;
      _laneCursor += 1;
      _items.add(_DmItem(
        id: message.id,
        text: message.text,
        born: _now,
        lane: lane,
      ));
    }
    if (_seen.length > _maxSeen) {
      _seen.removeAll(_seen.take(_seen.length - _maxSeen).toList());
    }
    if (widget.enabled && _items.isNotEmpty && !_ticker.isActive) {
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(covariant DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.messages.length != oldWidget.messages.length) _ingest();
    if (!widget.enabled && _ticker.isActive) _ticker.stop();
    if (widget.enabled && !oldWidget.enabled && _items.isNotEmpty && !_ticker.isActive) {
      _ticker.start();
    }
  }

  @override
  void dispose() {
    _clock.stop();
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return const SizedBox.shrink();
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth;
          return ClipRect(
            child: Stack(
              children: <Widget>[
                for (final _DmItem item in _items)
                  Positioned(
                    left: width * (1.05 - 2.1 * ((_now - item.born) / _lifeSeconds).clamp(0.0, 1.0)),
                    top: 8.0 + item.lane * 32.0,
                    child: _DanmakuBubble(text: item.text),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _DanmakuBubble extends StatelessWidget {
  const _DanmakuBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xD9202E46),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        boxShadow: const <BoxShadow>[
          BoxShadow(color: Color(0x33000000), blurRadius: 10, offset: Offset(0, 3)),
        ],
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
      ),
    );
  }
}
