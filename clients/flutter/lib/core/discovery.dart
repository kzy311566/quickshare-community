import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'models.dart';

/// 局域网发现与配对（docs/PROTOCOL.md §9）。
///
/// UDP 41234 广播，报文字段：
/// `{"v":1,"k":"probe|announce|pair|pair.ok","dev","role","name","mic","room","target"}`
/// - 手机进入发现页发 `probe`，设备每 3s `announce`；
/// - 手机选中 TV 后发 `pair(target=TV, room=配对码)`；
/// - TV 确认后回 `pair.ok(target=手机)`，手机据此 `/api/rooms/join` 并开启“手机当麦”。
class DiscoveryService {
  DiscoveryService({required this.role, required this.name, required this.deviceId});

  static const int port = 41234;
  static const Duration announceInterval = Duration(seconds: 3);
  static const int protocolVersion = 1;

  final String role; // tv | phone | windows
  final String name;
  final String deviceId;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _subscription;
  Timer? _announceTimer;
  final StreamController<LanDevice> _devices = StreamController<LanDevice>.broadcast();
  final StreamController<LanDevice> _pairRequests = StreamController<LanDevice>.broadcast();
  final StreamController<LanDevice> _paired = StreamController<LanDevice>.broadcast();
  final Map<String, LanDevice> _known = <String, LanDevice>{};
  bool _running = false;
  String? _roomCode;
  bool _micAvailable = true;
  List<InternetAddress> _targets = const <InternetAddress>[];

  Stream<LanDevice> get onDevice => _devices.stream;
  Stream<LanDevice> get onPairRequest => _pairRequests.stream;
  Stream<LanDevice> get onPaired => _paired.stream;
  bool get isRunning => _running;

  List<LanDevice> get devices {
    final list = _known.values.toList(growable: false);
    list.sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    return list;
  }

  List<LanDevice> get tvs => devices.where((d) => d.isTv).toList(growable: false);

  Future<void> start() async {
    if (_running) return;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;
      _socket = socket;
      _subscription = socket.listen(_onSocketEvent);
      _running = true;
      await _refreshTargets();
      sendProbe();
      _announceTimer = Timer.periodic(announceInterval, (_) => announce());
    } catch (_) {
      _running = false;
    }
  }

  void setRoomCode(String? code) {
    _roomCode = code;
    announce();
  }

  void setMicAvailable(bool available) {
    _micAvailable = available;
  }

  void sendProbe() {
    _send(<String, dynamic>{
      'v': protocolVersion,
      'k': 'probe',
      'dev': deviceId,
      'role': role,
      'name': name,
      'mic': _micAvailable,
    });
  }

  void announce() {
    _send(<String, dynamic>{
      'v': protocolVersion,
      'k': 'announce',
      'dev': deviceId,
      'role': role,
      'name': name,
      'mic': _micAvailable,
      'room': _roomCode ?? '',
    });
  }

  /// 手机 → TV：请求配对（携带配对码；TV 弹确认）
  void pair(String targetDeviceId, String roomCode) {
    _send(<String, dynamic>{
      'v': protocolVersion,
      'k': 'pair',
      'dev': deviceId,
      'role': role,
      'name': name,
      'target': targetDeviceId,
      'room': roomCode,
    });
  }

  /// TV → 手机：允许配对
  void approve(String targetDeviceId, String roomCode) {
    _send(<String, dynamic>{
      'v': protocolVersion,
      'k': 'pair.ok',
      'dev': deviceId,
      'role': role,
      'name': name,
      'mic': _micAvailable,
      'target': targetDeviceId,
      'room': roomCode,
    });
  }

  void reject(String targetDeviceId) {
    // 协议没有 pair.reject：不回包，对方超时；本地记录日志即可
    _known.remove(targetDeviceId);
  }

  void _onSocketEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final datagram = _socket?.receive();
    if (datagram == null) return;
    try {
      final text = utf8.decode(datagram.data, allowMalformed: true);
      final decoded = jsonDecode(text);
      if (decoded is! Map) return;
      _handle(Map<String, dynamic>.from(decoded));
    } catch (_) {}
  }

  void _handle(Map<String, dynamic> message) {
    final dev = (message['dev'] as String?) ?? '';
    if (dev.isEmpty || dev == deviceId) return;
    final kind = (message['k'] as String?) ?? '';
    switch (kind) {
      case 'probe':
        announce();
        break;
      case 'announce':
        _upsert(dev, message, mic: message['mic'] == true);
        break;
      case 'pair':
        if ((message['target'] as String?) != deviceId) return;
        final device = _upsert(dev, message, mic: true);
        if (!_pairRequests.isClosed) _pairRequests.add(device);
        break;
      case 'pair.ok':
        if ((message['target'] as String?) != deviceId) return;
        final device = _upsert(dev, message, mic: message['mic'] == true);
        if (!_paired.isClosed) _paired.add(device);
        break;
      default:
        break;
    }
  }

  LanDevice _upsert(String dev, Map<String, dynamic> message, {required bool mic}) {
    final room = (message['room'] as String?) ?? '';
    final device = LanDevice(
      deviceId: dev,
      role: (message['role'] as String?) ?? 'phone',
      name: (message['name'] as String?) ?? dev,
      mic: mic,
      roomCode: room.isEmpty ? null : room,
      lastSeen: DateTime.now().millisecondsSinceEpoch,
    );
    _known[dev] = device;
    if (!_devices.isClosed) _devices.add(device);
    return device;
  }

  Future<void> _refreshTargets() async {
    final list = <InternetAddress>[];
    try {
      list.add(InternetAddress('255.255.255.255'));
    } catch (_) {}
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final address in iface.addresses) {
          final raw = address.rawAddress;
          if (raw.length != 4) continue;
          final bytes = Uint8List.fromList(<int>[raw[0], raw[1], raw[2], 255]);
          try {
            list.add(InternetAddress.fromRawAddress(bytes));
          } catch (_) {}
        }
      }
    } catch (_) {}
    final seen = <String>{};
    _targets = list.where((e) => seen.add(e.address)).toList(growable: false);
  }

  void _send(Map<String, dynamic> message) {
    final socket = _socket;
    if (socket == null) return;
    final data = utf8.encode(jsonEncode(message));
    for (final address in _targets) {
      try {
        socket.send(data, address, port);
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    _running = false;
    _announceTimer?.cancel();
    _announceTimer = null;
    await _subscription?.cancel();
    _subscription = null;
    try {
      _socket?.close();
    } catch (_) {}
    _socket = null;
    if (!_devices.isClosed) await _devices.close();
    if (!_pairRequests.isClosed) await _pairRequests.close();
    if (!_paired.isClosed) await _paired.close();
  }
}
