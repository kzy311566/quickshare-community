/// 协议数据模型（严格对齐 docs/PROTOCOL.md v1）。
///
/// 所有 JSON 解析都做空值/类型兜底：服务端字段只会新增可选字段，客户端不得因未知字段崩溃。
library;

enum QsLayer {
  q,
  hd,
  sd,
  auto;

  String get wire => name;

  static QsLayer parse(Object? value) {
    switch (value) {
      case 'q':
        return QsLayer.q;
      case 'hd':
        return QsLayer.hd;
      case 'sd':
        return QsLayer.sd;
      case 'auto':
        return QsLayer.auto;
      default:
        return QsLayer.auto;
    }
  }

  /// auto 之外的可用发布层，按画质从高到低
  static const List<QsLayer> publishable = <QsLayer>[QsLayer.q, QsLayer.hd, QsLayer.sd];

  int get order => switch (this) {
        QsLayer.q => 3,
        QsLayer.hd => 2,
        QsLayer.sd => 1,
        QsLayer.auto => 0,
      };

  bool atLeast(QsLayer other) => order >= other.order;
}

enum MemberRole {
  host,
  viewer;

  static MemberRole parse(Object? value) =>
      value == 'host' ? MemberRole.host : MemberRole.viewer;
}

enum DeviceKind {
  android,
  androidtv,
  windows,
  web;

  String get wire => name;

  static DeviceKind parse(Object? value) {
    switch (value) {
      case 'android':
        return DeviceKind.android;
      case 'androidtv':
        return DeviceKind.androidtv;
      case 'windows':
        return DeviceKind.windows;
      default:
        return DeviceKind.web;
    }
  }
}

enum ChatKind {
  chat,
  danmaku;

  static ChatKind parse(Object? value) =>
      value == 'danmaku' ? ChatKind.danmaku : ChatKind.chat;
}

/// WS 连接状态（不要直接用 Flutter 的 ConnectionState 枚举）
enum QsConnectionState { idle, connecting, online, reconnecting, offline }

class LayerSpec {
  const LayerSpec({
    required this.id,
    required this.name,
    required this.maxHeight,
    required this.maxFps,
    required this.bitrateKbps,
  });

  final QsLayer id;
  final String name;
  final int maxHeight;
  final int maxFps;
  final int bitrateKbps;

  factory LayerSpec.fromJson(Map<String, dynamic> json) => LayerSpec(
        id: QsLayer.parse(json['id']),
        name: (json['name'] as String?) ?? '原画',
        maxHeight: _asInt(json['maxHeight'], 1080),
        maxFps: _asInt(json['maxFps'], 60),
        bitrateKbps: _asInt(json['bitrateKbps'], 8000),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id.wire,
        'name': name,
        'maxHeight': maxHeight,
        'maxFps': maxFps,
        'bitrateKbps': bitrateKbps,
      };

  LayerSpec copyWith({int? maxHeight, int? maxFps, int? bitrateKbps}) => LayerSpec(
        id: id,
        name: name,
        maxHeight: maxHeight ?? this.maxHeight,
        maxFps: maxFps ?? this.maxFps,
        bitrateKbps: bitrateKbps ?? this.bitrateKbps,
      );

  /// 协议默认档位表（配置被服务端限制时的兜底）
  static const List<LayerSpec> defaults = <LayerSpec>[
    LayerSpec(id: QsLayer.q, name: '原画', maxHeight: 2160, maxFps: 120, bitrateKbps: 30000),
    LayerSpec(id: QsLayer.hd, name: '高清', maxHeight: 1080, maxFps: 60, bitrateKbps: 8000),
    LayerSpec(id: QsLayer.sd, name: '流畅', maxHeight: 720, maxFps: 30, bitrateKbps: 2500),
  ];
}

class ScreenInfo {
  const ScreenInfo({required this.width, required this.height, required this.refreshRate});

  final int width;
  final int height;
  final double refreshRate;

  factory ScreenInfo.fromJson(Map<String, dynamic> json) => ScreenInfo(
        width: _asInt(json['width'], 1920),
        height: _asInt(json['height'], 1080),
        refreshRate: _asDouble(json['refreshRate'], 60),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'width': width,
        'height': height,
        'refreshRate': refreshRate,
      };
}

class Session {
  const Session({required this.token, required this.userId, required this.username});

  final String token;
  final String userId;
  final String username;

  factory Session.fromJson(Map<String, dynamic> json) => Session(
        token: (json['token'] as String?) ?? '',
        userId: (json['userId'] as String?) ?? '',
        username: (json['username'] as String?) ?? '',
      );

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'token': token, 'userId': userId, 'username': username};
}

class RoomInfo {
  const RoomInfo({
    required this.roomId,
    required this.code,
    required this.role,
    required this.hostName,
    required this.maxOriginalLayer,
    this.createdAt = 0,
  });

  final String roomId;
  final String? code;
  final MemberRole role;
  final String hostName;
  final QsLayer maxOriginalLayer;
  final int createdAt;

  factory RoomInfo.fromJson(Map<String, dynamic> json) => RoomInfo(
        roomId: (json['roomId'] as String?) ?? '',
        code: json['code'] as String?,
        role: MemberRole.parse(json['role']),
        hostName: (json['hostName'] as String?) ?? '',
        maxOriginalLayer: QsLayer.parse(json['maxOriginalLayer']),
        createdAt: _asInt(json['createdAt'], 0),
      );
}

class Member {
  const Member({
    required this.userId,
    required this.username,
    required this.role,
    required this.micOn,
    required this.muted,
    required this.isController,
    required this.quality,
    required this.device,
  });

  final String userId;
  final String username;
  final MemberRole role;
  final bool micOn;
  final bool muted;
  final bool isController;
  final QsLayer quality;
  final DeviceKind device;

  bool get isHost => role == MemberRole.host;

  factory Member.fromJson(Map<String, dynamic> json) => Member(
        userId: (json['userId'] as String?) ?? '',
        username: (json['username'] as String?) ?? '',
        role: MemberRole.parse(json['role']),
        micOn: json['micOn'] == true,
        muted: json['muted'] == true,
        isController: json['isController'] == true,
        quality: QsLayer.parse(json['quality']),
        device: DeviceKind.parse(json['device']),
      );

  Member copyWith({
    String? username,
    bool? micOn,
    bool? muted,
    bool? isController,
    QsLayer? quality,
    DeviceKind? device,
  }) =>
      Member(
        userId: userId,
        username: username ?? this.username,
        role: role,
        micOn: micOn ?? this.micOn,
        muted: muted ?? this.muted,
        isController: isController ?? this.isController,
        quality: quality ?? this.quality,
        device: device ?? this.device,
      );
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.userId,
    required this.username,
    required this.text,
    required this.kind,
    required this.ts,
  });

  final String id;
  final String userId;
  final String username;
  final String text;
  final ChatKind kind;
  final int ts;

  bool get isDanmaku => kind == ChatKind.danmaku;

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        id: (json['id'] as String?) ?? '',
        userId: (json['userId'] as String?) ?? '',
        username: (json['username'] as String?) ?? '',
        text: (json['text'] as String?) ?? '',
        kind: ChatKind.parse(json['kind']),
        ts: _asInt(json['ts'], 0),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'userId': userId,
        'username': username,
        'text': text,
        'kind': kind.name,
        'ts': ts,
      };
}

/// WebRTC 信令（服务端只做中转，字段与 PROTOCOL §4.1 的 `rtc.signal` 一致）
class Signal {
  const Signal({
    required this.peer,
    required this.kind,
    this.sdp,
    this.type,
    this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  final String peer; // pub | sub
  final String kind; // offer | answer | ice
  final String? sdp;
  final String? type;
  final String? candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  factory Signal.fromJson(Map<String, dynamic> json) => Signal(
        peer: (json['peer'] as String?) ?? 'pub',
        kind: (json['kind'] as String?) ?? '',
        sdp: json['sdp'] as String?,
        type: json['type'] as String?,
        candidate: json['candidate'] as String?,
        sdpMid: json['sdpMid'] as String?,
        sdpMLineIndex: json['sdpMLineIndex'] is int ? json['sdpMLineIndex'] as int : null,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'peer': peer,
        'kind': kind,
        if (sdp != null) 'sdp': sdp,
        if (type != null) 'type': type,
        if (candidate != null) 'candidate': candidate,
        if (sdpMid != null) 'sdpMid': sdpMid,
        if (sdpMLineIndex != null) 'sdpMLineIndex': sdpMLineIndex,
      };
}

/// 控制事件（PROTOCOL §7）
class ControlEvent {
  const ControlEvent({
    required this.kind,
    this.x,
    this.y,
    this.button,
    this.down,
    this.dx,
    this.dy,
    this.code,
    this.text,
    this.mods,
    this.touchId,
    this.phase,
    this.gamepadButton,
    this.axis,
  });

  final String kind;
  final double? x;
  final double? y;
  final int? button;
  final bool? down;
  final double? dx;
  final double? dy;
  final String? code;
  final String? text;
  final Map<String, bool>? mods;
  final int? touchId;
  final String? phase;
  final String? gamepadButton;
  final Map<String, double>? axis;

  Map<String, dynamic> toJson(int seq) => <String, dynamic>{
        'kind': kind,
        if (x != null) 'x': x,
        if (y != null) 'y': y,
        if (button != null) 'button': button,
        if (down != null) 'down': down,
        if (dx != null) 'dx': dx,
        if (dy != null) 'dy': dy,
        if (code != null) 'code': code,
        if (text != null) 'text': text,
        if (mods != null) 'mods': mods,
        if (touchId != null) 'id': touchId,
        if (phase != null) 'phase': phase,
        if (gamepadButton != null) 'button': gamepadButton,
        if (axis != null) 'axis': axis,
        'seq': seq,
      };
}

class RoomSnapshot {
  const RoomSnapshot({
    required this.roomId,
    required this.code,
    required this.hostId,
    required this.hostName,
    required this.maxOriginalLayer,
    required this.members,
    required this.controllerId,
    required this.chatHistory,
    required this.layers,
    this.hostScreen,
  });

  final String roomId;
  final String? code;
  final String hostId;
  final String hostName;
  final QsLayer maxOriginalLayer;
  final List<Member> members;
  final String? controllerId;
  final List<ChatMessage> chatHistory;
  final List<QsLayer> layers;
  final ScreenInfo? hostScreen;

  factory RoomSnapshot.fromJson(Map<String, dynamic> json) {
    final room = _asMap(json['room']);
    final membersRaw = _asList(json['members']);
    final chatRaw = _asList(json['chatHistory']);
    final layersRaw = _asList(room['layers'] ?? json['layers']);
    return RoomSnapshot(
      roomId: (room['roomId'] as String?) ?? (json['roomId'] as String?) ?? '',
      code: room['code'] as String?,
      hostId: (room['hostId'] as String?) ?? (json['hostId'] as String?) ?? '',
      hostName: (room['hostName'] as String?) ?? (json['hostName'] as String?) ?? '',
      maxOriginalLayer: QsLayer.parse(room['maxOriginalLayer'] ?? json['maxOriginalLayer']),
      members: membersRaw.map((e) => Member.fromJson(_asMap(e))).toList(growable: false),
      controllerId: json['controllerId'] as String?,
      chatHistory:
          chatRaw.map((e) => ChatMessage.fromJson(_asMap(e))).toList(growable: false),
      layers: layersRaw.map((e) => QsLayer.parse(e)).toList(growable: false),
      hostScreen: json['hostScreen'] == null ? null : ScreenInfo.fromJson(_asMap(json['hostScreen'])),
    );
  }
}

/// 局域网设备（PROTOCOL §9 / SHARED-API LanDevice）
class LanDevice {
  const LanDevice({
    required this.deviceId,
    required this.role,
    required this.name,
    required this.mic,
    this.roomCode,
    this.lastSeen = 0,
  });

  final String deviceId;
  final String role; // tv | phone | windows
  final String name;
  final bool mic;
  final String? roomCode;
  final int lastSeen;

  bool get isTv => role == 'tv';

  factory LanDevice.fromJson(Map<String, dynamic> json) => LanDevice(
        deviceId: (json['deviceId'] ?? json['dev'] ?? '') as String,
        role: (json['role'] as String?) ?? 'phone',
        name: (json['name'] as String?) ?? '',
        mic: json['mic'] == true,
        roomCode: json['roomCode'] as String?,
        lastSeen: _asInt(json['lastSeen'], 0),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'deviceId': deviceId,
        'role': role,
        'name': name,
        'mic': mic,
        'roomCode': roomCode,
        'lastSeen': lastSeen,
      };
}

/// 画质推荐结果（PROTOCOL §6）
class QualityRecommendation {
  const QualityRecommendation({
    required this.layer,
    required this.width,
    required this.height,
    required this.fps,
    required this.bitrateKbps,
    required this.uplinkMbps,
    required this.budgetKbps,
    required this.reason,
  });

  final QsLayer layer;
  final int width;
  final int height;
  final int fps;
  final int bitrateKbps;
  final double uplinkMbps;
  final int budgetKbps;
  final String reason;
}

/// 用户自定义画质上限（房主向导里手动调整）
class QualityCaps {
  const QualityCaps({this.maxHeight, this.maxFps, this.maxBitrateKbps});

  final int? maxHeight;
  final int? maxFps;
  final int? maxBitrateKbps;

  static const QualityCaps none = QualityCaps();

  bool get isCustom =>
      maxHeight != null || maxFps != null || maxBitrateKbps != null;

  factory QualityCaps.fromJson(Map<String, dynamic> json) => QualityCaps(
        maxHeight: _asInt(json['maxHeight'], 0) > 0 ? _asInt(json['maxHeight'], 0) : null,
        maxFps: _asInt(json['maxFps'], 0) > 0 ? _asInt(json['maxFps'], 0) : null,
        maxBitrateKbps: _asInt(json['maxBitrateKbps'], 0) > 0
            ? _asInt(json['maxBitrateKbps'], 0)
            : null,
      );

  String get summary {
    if (!isCustom) return '自动（按屏幕与上行带宽）';
    final parts = <String>[
      if (maxHeight != null) '${maxHeight}p',
      if (maxFps != null) '${maxFps}fps',
      if (maxBitrateKbps != null) '${(maxBitrateKbps! / 1000).toStringAsFixed(1)} Mbps',
    ];
    return parts.join(' · ');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (maxHeight != null) 'maxHeight': maxHeight,
        if (maxFps != null) 'maxFps': maxFps,
        if (maxBitrateKbps != null) 'maxBitrateKbps': maxBitrateKbps,
      };

  QualityCaps copyWith({int? maxHeight, int? maxFps, int? maxBitrateKbps}) => QualityCaps(
        maxHeight: maxHeight ?? this.maxHeight,
        maxFps: maxFps ?? this.maxFps,
        maxBitrateKbps: maxBitrateKbps ?? this.maxBitrateKbps,
      );
}

int _asInt(Object? value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

double _asDouble(Object? value, double fallback) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? fallback;
  return fallback;
}

Map<String, dynamic> _asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.map((k, v) => MapEntry(k.toString(), v));
  return <String, dynamic>{};
}

List<dynamic> _asList(Object? value) => value is List ? value : const <dynamic>[];
