import 'dart:async';
import 'dart:math' as math;

/// 麦克风电平（0..1），100ms 刷新一次，供 5 根波形使用。
///
/// flutter_webrtc 的 `getStats()` 在不同版本返回结构不同（StatsReport / Map），
/// 这里全部用 dynamic + try/catch 兜底：取不到就返回 0，绝不让 UI 崩。
class AudioMeter {
  AudioMeter({this.interval = const Duration(milliseconds: 100)});

  final Duration interval;
  final StreamController<double> _levels = StreamController<double>.broadcast();
  Timer? _timer;
  dynamic _connection;
  double _last = 0;

  Stream<double> get levels => _levels.stream;
  double get level => _last;

  void attach(dynamic connection) {
    _connection = connection;
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => _poll());
  }

  void detach() {
    _timer?.cancel();
    _timer = null;
    _connection = null;
    _emit(0);
  }

  Future<void> _poll() async {
    final connection = _connection;
    if (connection == null) {
      _emit(0);
      return;
    }
    try {
      final dynamic stats = await connection.getStats() as dynamic;
      double level = 0;
      for (final dynamic entry in _entriesOf(stats)) {
        final dynamic values = _valuesOf(entry);
        if (values is! Map) continue;
        final type = values['type'];
        if (type != 'media-source' && type != 'audio' && type != 'inbound-rtp') continue;
        final audioLevel = values['audioLevel'];
        if (audioLevel is num) {
          level = math.max(level, audioLevel.toDouble());
        }
        final totalEnergy = values['totalAudioEnergy'];
        if (totalEnergy is num) {
          // 能量归一化（经验系数），仅用于可视化
          level = math.max(level, (totalEnergy.toDouble() * 8).clamp(0.0, 1.0));
        }
      }
      _emit(level.clamp(0.0, 1.0));
    } catch (_) {
      _emit(0);
    }
  }

  Iterable<dynamic> _entriesOf(dynamic stats) {
    try {
      // 新版：Future<List<StatsReport>>；旧版/其它实现可能是 Map
      if (stats is Iterable) return stats.cast<dynamic>();
      if (stats is Map) return stats.values.cast<dynamic>();
      final dynamic values = stats.values;
      if (values is Iterable) return values.cast<dynamic>();
    } catch (_) {}
    return const <dynamic>[];
  }

  dynamic _valuesOf(dynamic entry) {
    try {
      if (entry is Map) return entry;
      return (entry as dynamic).values;
    } catch (_) {
      return null;
    }
  }

  void _emit(double value) {
    _last = value;
    if (!_levels.isClosed) _levels.add(value);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    if (!_levels.isClosed) _levels.close();
  }
}
