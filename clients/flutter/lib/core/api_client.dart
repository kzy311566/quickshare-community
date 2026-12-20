import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'models.dart';

class ApiException implements Exception {
  ApiException(this.code, this.message, [this.statusCode = 0]);

  final String code;
  final String message;
  final int statusCode;

  @override
  String toString() => 'ApiException($code: $message, status=$statusCode)';
}

/// HTTP 客户端（docs/PROTOCOL.md §3）。
///
/// - token 持久化在 shared_preferences（TV 每次启动也可重新分配）；
/// - 任何错误统一抛 [ApiException]，UI 只展示 `message`，不展示地址/端口。
class ApiClient {
  ApiClient({http.Client? client}) : _client = client ?? http.Client();

  String get _kToken => 'qs_token:${AppConfig.httpBase}';
  String get _kUserId => 'qs_user_id:${AppConfig.httpBase}';
  String get _kUsername => 'qs_username:${AppConfig.httpBase}';

  final http.Client _client;
  SharedPreferences? _prefs;
  Session? _session;

  Session? get session => _session;
  String? get token => _session?.token;

  Future<void> load() async {
    _session = null;
    _prefs ??= await SharedPreferences.getInstance();
    final token = _prefs!.getString(_kToken) ?? '';
    final userId = _prefs!.getString(_kUserId) ?? '';
    final username = _prefs!.getString(_kUsername) ?? '';
    if (token.isNotEmpty && userId.isNotEmpty) {
      _session = Session(token: token, userId: userId, username: username);
    }
  }

  Uri _uri(String path) {
    if (!AppConfig.isConfigured) {
      throw ApiException('NO_CONFIG', '未配置服务器，请使用 --dart-define 构建');
    }
    return Uri.parse('${AppConfig.httpBase}$path');
  }

  Map<String, String> get _headers => <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        if (_session != null) 'Authorization': 'Bearer ${_session!.token}',
      };

  Future<Map<String, dynamic>> _decode(http.Response response) async {
    final text = utf8.decode(response.bodyBytes, allowMalformed: true);
    Map<String, dynamic> body = <String, dynamic>{};
    if (text.isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) body = decoded.map((k, v) => MapEntry(k.toString(), v));
      } catch (_) {
        body = <String, dynamic>{};
      }
    }
    if (response.statusCode >= 400) {
      final error = body['error'];
      final errorMap = error is Map ? error : const <String, dynamic>{};
      throw ApiException(
        (errorMap['code'] as String?) ?? 'HTTP_${response.statusCode}',
        (errorMap['message'] as String?) ?? '请求失败（${response.statusCode}）',
        response.statusCode,
      );
    }
    return body;
  }

  Future<Session> ensureSession() async {
    final existing = _session;
    if (existing != null && existing.token.isNotEmpty) {
      final ok = await _validateToken(existing.token);
      if (ok) return existing;
    }
    final response = await _client
        .post(
          _uri('/api/session'),
          headers: <String, String>{'Content-Type': 'application/json; charset=utf-8'},
          body: jsonEncode(<String, dynamic>{'device': AppConfig.deviceKind}),
        )
        .timeout(const Duration(seconds: 12));
    final body = await _decode(response);
    final session = Session.fromJson(body);
    if (session.token.isEmpty) {
      throw ApiException('SESSION_FAILED', '创建会话失败');
    }
    await _saveSession(session);
    return session;
  }

  Future<bool> _validateToken(String token) async {
    try {
      final response = await _client.get(
        _uri('/api/me'),
        headers: <String, String>{'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 8));
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  Future<void> _saveSession(Session session) async {
    _session = session;
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    _prefs = prefs;
    await prefs.setString(_kToken, session.token);
    await prefs.setString(_kUserId, session.userId);
    await prefs.setString(_kUsername, session.username);
  }

  Future<String> rename(String username) async {
    final response = await _client.post(
      _uri('/api/username'),
      headers: _headers,
      body: jsonEncode(<String, dynamic>{'username': username}),
    ).timeout(const Duration(seconds: 10));
    final body = await _decode(response);
    final name = (body['username'] as String?) ?? username;
    final current = _session;
    if (current != null) {
      await _saveSession(Session(token: current.token, userId: current.userId, username: name));
    }
    return name;
  }

  Future<RoomInfo> createRoom({String? title, QsLayer? maxOriginalLayer}) async {
    final response = await _client.post(
      _uri('/api/rooms'),
      headers: _headers,
      body: jsonEncode(<String, dynamic>{
        if (title != null && title.isNotEmpty) 'title': title,
        if (maxOriginalLayer != null) 'maxOriginalLayer': maxOriginalLayer.wire,
      }),
    ).timeout(const Duration(seconds: 12));
    final body = await _decode(response);
    return RoomInfo(
      roomId: (body['roomId'] as String?) ?? '',
      code: body['code'] as String?,
      role: MemberRole.host,
      hostName: _session?.username ?? '',
      maxOriginalLayer: QsLayer.parse(body['maxOriginalLayer'] ?? 'q'),
      createdAt: (body['createdAt'] as int?) ?? 0,
    );
  }

  Future<RoomInfo> joinRoom(String code) async {
    final response = await _client.post(
      _uri('/api/rooms/join'),
      headers: _headers,
      body: jsonEncode(<String, dynamic>{'code': code, 'role': 'viewer'}),
    ).timeout(const Duration(seconds: 12));
    final body = await _decode(response);
    return RoomInfo(
      roomId: (body['roomId'] as String?) ?? '',
      code: code,
      role: MemberRole.viewer,
      hostName: (body['hostName'] as String?) ?? '',
      maxOriginalLayer: QsLayer.parse(body['maxOriginalLayer']),
    );
  }

  Future<Map<String, dynamic>> getRoom(String roomId) async {
    final response =
        await _client.get(_uri('/api/rooms/$roomId'), headers: _headers).timeout(const Duration(seconds: 10));
    return _decode(response);
  }

  Future<void> closeRoom(String roomId) async {
    final response = await _client
        .post(_uri('/api/rooms/$roomId/close'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    await _decode(response);
  }

  Future<void> kick(String roomId, String targetUserId) async {
    final response = await _client.post(
      _uri('/api/rooms/$roomId/kick'),
      headers: _headers,
      body: jsonEncode(<String, dynamic>{'targetUserId': targetUserId}),
    ).timeout(const Duration(seconds: 10));
    await _decode(response);
  }

  Future<void> mute(String roomId, String targetUserId, bool muted) async {
    final response = await _client.post(
      _uri('/api/rooms/$roomId/mute'),
      headers: _headers,
      body: jsonEncode(<String, dynamic>{'targetUserId': targetUserId, 'muted': muted}),
    ).timeout(const Duration(seconds: 10));
    await _decode(response);
  }

  Future<void> grantControl(String roomId, String? targetUserId) async {
    final response = await _client.post(
      _uri('/api/rooms/$roomId/control'),
      headers: _headers,
      body: jsonEncode(<String, dynamic>{'targetUserId': targetUserId}),
    ).timeout(const Duration(seconds: 10));
    await _decode(response);
  }

  Future<void> setQuality(String roomId, QsLayer layer) async {
    final response = await _client.post(
      _uri('/api/rooms/$roomId/quality'),
      headers: _headers,
      body: jsonEncode(<String, dynamic>{'layer': layer.wire}),
    ).timeout(const Duration(seconds: 10));
    await _decode(response);
  }

  /// GET /api/ice：STUN + TURN（HMAC 临时凭据）
  Future<List<Map<String, dynamic>>> iceServers() async {
    final response = await _client.get(_uri('/api/ice'), headers: _headers).timeout(const Duration(seconds: 10));
    final body = await _decode(response);
    final raw = body['iceServers'];
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
          .toList(growable: false);
    }
    return const <Map<String, dynamic>>[];
  }

  /// GET /api/diag/ping → RTT 毫秒
  Future<int> ping() async {
    final stopwatch = Stopwatch()..start();
    final response =
        await _client.get(_uri('/api/diag/ping'), headers: _headers).timeout(const Duration(seconds: 8));
    stopwatch.stop();
    if (response.statusCode >= 400) {
      throw ApiException('PING_FAILED', '连接测试失败', response.statusCode);
    }
    return stopwatch.elapsedMilliseconds;
  }

  /// POST /api/diag/upload（4 MiB 随机数据）→ 上行 Mbps
  Future<double> measureUplink() async {
    final random = Random.secure();
    final payload = Uint8List(4 * 1024 * 1024);
    for (var i = 0; i < payload.length; i++) {
      payload[i] = random.nextInt(256);
    }
    final stopwatch = Stopwatch()..start();
    final response = await _client.post(
      _uri('/api/diag/upload'),
      headers: <String, String>{
        ..._headers,
        'Content-Type': 'application/octet-stream',
      },
      body: payload,
    ).timeout(const Duration(seconds: 40));
    stopwatch.stop();
    final body = await _decode(response);
    final received = (body['received'] as num?)?.toDouble() ?? payload.length.toDouble();
    final ms = (body['ms'] as num?)?.toDouble() ?? stopwatch.elapsedMilliseconds.toDouble();
    if (ms <= 0) return 0;
    return received * 8 / 1000 / ms;
  }

  void close() {
    _client.close();
  }
}
