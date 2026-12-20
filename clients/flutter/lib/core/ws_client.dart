import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:web_socket_channel/web_socket_channel.dart';

import 'config.dart';
import 'models.dart';

class WsMessage {
  const WsMessage(this.type, this.data, this.ts);

  final String type;
  final Map<String, dynamic> data;
  final int ts;

  String get stringData => (data['message'] is String && type == 'error')
      ? (data['message'] as String)
      : '';
}

/// WebSocket 房间连接（docs/PROTOCOL.md §4）。
///
/// - 信封 `{t, d, ts}`；未知 `t` 忽略（向前兼容）；
/// - 15s 心跳 `ping`，45s 无 `pong` 视为掉线；
/// - 指数退避重连 0.5s → 8s，最多 30 次；重连成功后自动重新 `join`；
/// - 事件用 broadcast Stream 暴露，UI 通过 AppState 订阅。
class WsClient {
  WsClient({required this.token});

  static const Duration heartbeatInterval = Duration(seconds: 15);
  static const int heartbeatTimeoutMs = 45000;
  static const int maxReconnectAttempts = 30;

  final String token;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  final StreamController<WsMessage> _events = StreamController<WsMessage>.broadcast();
  final StreamController<QsConnectionState> _states = StreamController<QsConnectionState>.broadcast();
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  bool _manuallyClosed = false;
  int _attempts = 0;
  int _lastPongMs = 0;
  String? _roomId;
  QsConnectionState _state = QsConnectionState.idle;
  bool _connected = false;

  Stream<WsMessage> get events => _events.stream;
  Stream<QsConnectionState> get states => _states.stream;
  QsConnectionState get state => _state;
  bool get isConnected => _connected;

  void _setState(QsConnectionState next) {
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  Future<void> connect() async {
    _manuallyClosed = false;
    if (_connected) return;
    await _connectOnce();
  }

  Future<void> _connectOnce() async {
    if (_manuallyClosed) return;
    _setState(_attempts == 0 ? QsConnectionState.connecting : QsConnectionState.reconnecting);
    try {
      final channel = WebSocketChannel.connect(Uri.parse('${AppConfig.wsBase}?token=$token'));
      await channel.ready.timeout(const Duration(seconds: 10));
      _channel = channel;
      _connected = true;
      _attempts = 0;
      _lastPongMs = DateTime.now().millisecondsSinceEpoch;
      _setState(QsConnectionState.online);
      _subscription = channel.stream.listen(
        _onRawMessage,
        onDone: () => _onClosed(),
        onError: (Object error, StackTrace stack) => _onClosed(),
        cancelOnError: true,
      );
      _startHeartbeat();
      final roomId = _roomId;
      if (roomId != null && roomId.isNotEmpty) {
        join(roomId);
      }
    } catch (_) {
      _connected = false;
      _onClosed();
    }
  }

  void _onRawMessage(dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> envelope;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      envelope = decoded.map((k, v) => MapEntry(k.toString(), v));
    } catch (_) {
      return;
    }
    final type = (envelope['t'] as String?) ?? '';
    if (type.isEmpty) return;
    final data = envelope['d'];
    final map = data is Map ? data.map((k, v) => MapEntry(k.toString(), v)) : <String, dynamic>{};
    final ts = envelope['ts'] is int ? envelope['ts'] as int : 0;
    if (type == 'pong') {
      _lastPongMs = DateTime.now().millisecondsSinceEpoch;
      return;
    }
    if (type == 'ready') {
      _lastPongMs = DateTime.now().millisecondsSinceEpoch;
    }
    if (!_events.isClosed) _events.add(WsMessage(type, map, ts));
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (_connected && now - _lastPongMs > heartbeatTimeoutMs) {
        _onClosed();
        return;
      }
      _send('ping', <String, dynamic>{'t': now});
    });
  }

  void _onClosed() {
    _connected = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _subscription?.cancel();
    _subscription = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    if (_manuallyClosed) {
      _setState(QsConnectionState.offline);
      return;
    }
    _setState(QsConnectionState.offline);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_manuallyClosed) return;
    if (_attempts >= maxReconnectAttempts) return;
    _attempts += 1;
    final delayMs = math.min(8000, 500 * math.pow(2, math.min(_attempts - 1, 4)).toInt());
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!_manuallyClosed) _connectOnce();
    });
  }

  void _send(String type, Map<String, dynamic> data) {
    final channel = _channel;
    if (channel == null) return;
    try {
      channel.sink.add(jsonEncode(<String, dynamic>{
        't': type,
        'd': data,
        'ts': DateTime.now().millisecondsSinceEpoch,
      }));
    } catch (_) {}
  }

  // ------------------------------------------------------------ 房间

  Future<void> join(String roomId) async {
    _roomId = roomId;
    _send('join', <String, dynamic>{'roomId': roomId});
  }

  void leave() {
    _send('leave', <String, dynamic>{});
    _roomId = null;
  }

  void sendChat(String text, {ChatKind kind = ChatKind.chat}) {
    _send('chat.send', <String, dynamic>{'text': text, 'kind': kind.name});
  }

  void setMic(bool on) {
    _send('mic.state', <String, dynamic>{'on': on});
  }

  void setQuality(QsLayer layer) {
    _send('quality.set', <String, dynamic>{'layer': layer.wire});
  }

  void sendControl(Map<String, dynamic> event) {
    _send('control.event', event);
  }

  void sendSignal(Map<String, dynamic> signal) {
    _send('rtc.signal', signal);
  }

  /// 房主上报本机屏幕（供房客端预布局视频区域）
  void sendHostScreen(ScreenInfo screen) {
    _send('host.screen', screen.toJson());
  }

  void close() {
    _manuallyClosed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _leaveRoomOnly();
    _onClosed();
    if (!_events.isClosed) _events.close();
    if (!_states.isClosed) _states.close();
  }

  void _leaveRoomOnly() {
    _roomId = null;
  }
}
