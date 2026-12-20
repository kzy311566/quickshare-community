import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/api_client.dart';
import '../core/audio_meter.dart';
import '../core/config.dart';
import '../core/control.dart';
import '../core/discovery.dart';
import '../core/models.dart';
import '../core/platform_bridge.dart';
import '../core/quality.dart';
import '../core/screen_probe.dart';
import '../core/webrtc_service.dart';
import '../core/ws_client.dart';

/// 全局状态：会话、房间、媒体、发现、控制、画质、toast。
class AppState extends ChangeNotifier {
  AppState();

  final ApiClient api = ApiClient();
  final AudioMeter meter = AudioMeter();
  final String deviceId = const Uuid().v4().substring(0, 8);

  static const String _kDanmakuPref = 'qs_show_danmaku';
  static const String _kCapsPref = 'qs_quality_caps';

  Session? session;
  QsConnectionState connection = QsConnectionState.idle;
  RoomInfo? room;
  RoomSnapshot? snapshot;
  List<Member> members = <Member>[];
  List<ChatMessage> chat = <ChatMessage>[];
  List<ChatMessage> danmaku = <ChatMessage>[];
  List<QsLayer> availableLayers = <QsLayer>[];

  /// 用户选择的画质偏好（含 auto）。
  QsLayer selectedQuality = QsLayer.auto;

  /// 服务端确认后实际生效的档位（quality.changed）。
  QsLayer effectiveQuality = QsLayer.auto;

  QsLayer? hostMaxLayer;
  ScreenInfo? hostScreen;
  QualityRecommendation? recommendation;
  QualityCaps caps = QualityCaps.none;
  bool micOn = false;
  bool speakerMuted = false;
  double micLevel = 0;
  bool publishing = false;
  bool systemAudioActive = false;
  bool busy = false;
  String? busyText;
  String? toast;
  bool showDanmaku = true;
  String? controllerId;
  LanDevice? pendingPairRequest;

  // 房主向导的检测状态对 UI 可见，便于失败重试与如实显示测速结果。
  bool diagnosing = false;
  String? diagnoseError;
  double? measuredUplinkMbps;

  DiscoveryService? _discovery;
  WsClient? _ws;
  WebRtcService? _rtc;
  WindowsInjector? _injector;
  ControlSender? _controlSender;
  Completer<bool>? _joined;
  StreamSubscription<WsMessage>? _wsSub;
  StreamSubscription<QsConnectionState>? _wsStateSub;
  StreamSubscription<double>? _meterSub;
  StreamSubscription<LanDevice>? _deviceSub;
  StreamSubscription<LanDevice>? _pairRequestSub;
  StreamSubscription<LanDevice>? _pairedSub;
  SharedPreferences? _prefs;
  Future<void>? _bootstrapFuture;
  Timer? _toastTimer;
  bool _disposed = false;

  // ------------------------------------------------------------ 派生状态

  String get username => session?.username ?? '用户';
  String get userId => session?.userId ?? '';
  bool get isTv => AppConfig.isTv;
  bool get isHost => room?.role == MemberRole.host;
  bool get canHost => !AppConfig.isTv;
  bool get connected => connection == QsConnectionState.online;
  bool get isConfigured => AppConfig.isConfigured;
  bool get isReconnecting => room != null && connection != QsConnectionState.online;

  Member? get myMember {
    final String id = userId;
    for (final Member member in members) {
      if (member.userId == id) return member;
    }
    return null;
  }

  bool get isMuted => myMember?.muted == true;
  bool get hasControl => controllerId != null && controllerId == userId;
  List<LanDevice> get lanDevices => _discovery?.devices ?? const <LanDevice>[];
  bool get discoveryRunning => _discovery?.isRunning ?? false;
  WebRtcService? get rtc => _rtc;
  ControlSender? get control => _controlSender;

  // ------------------------------------------------------------ 启动

  Future<void> bootstrap() => _bootstrapFuture ??= _bootstrap();

  Future<void> _bootstrap() async {
    try {
      await api.load();
      await _loadPrefs();
      if (!AppConfig.isConfigured) {
        showToast('构建时未配置服务器地址（--dart-define=QS_HOST）');
        return;
      }
      session = await api.ensureSession();
      _meterSub ??= meter.levels.listen(_onMicLevel);
      notifyListeners();
    } catch (error) {
      // 允许用户稍后再次尝试（例如网络恢复后点重试）。
      _bootstrapFuture = null;
      showToast(_friendly(error));
    }
  }

  Future<void> _loadPrefs() async {
    try {
      final SharedPreferences prefs = _prefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      showDanmaku = prefs.getBool(_kDanmakuPref) ?? true;
      final String? raw = prefs.getString(_kCapsPref);
      if (raw != null && raw.isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          caps = QualityCaps.fromJson(decoded.map((Object? k, Object? v) => MapEntry(k.toString(), v)));
        }
      }
    } catch (_) {
      // 本地偏好损坏或无存储权限时使用默认值，不阻塞启动。
    }
  }

  Future<void> _persistCaps() async {
    try {
      final SharedPreferences prefs = _prefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      if (caps.isCustom) {
        await prefs.setString(_kCapsPref, jsonEncode(caps.toJson()));
      } else {
        await prefs.remove(_kCapsPref);
      }
    } catch (_) {}
  }

  Future<void> _persistDanmaku() async {
    try {
      final SharedPreferences prefs = _prefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      await prefs.setBool(_kDanmakuPref, showDanmaku);
    } catch (_) {}
  }

  Future<bool> rename(String name) async {
    final String trimmed = name.trim();
    if (trimmed.length < 2) {
      showToast('用户名至少 2 个字符');
      return false;
    }
    try {
      final String updated = await api.rename(trimmed);
      final Session? current = session;
      if (current != null) {
        session = Session(token: current.token, userId: current.userId, username: updated);
      }
      notifyListeners();
      showToast('已改名为 $updated');
      return true;
    } catch (error) {
      showToast(_friendly(error));
      return false;
    }
  }

  /// 检测屏幕 + 测上行 + 算推荐档位（房主向导用）。
  Future<void> diagnose() async {
    if (diagnosing) return;
    diagnosing = true;
    diagnoseError = null;
    _setBusy(true, '正在检测屏幕与上行带宽…');
    try {
      final ScreenInfo screen = await detectScreen();
      hostScreen = screen;
      double best = 0.0;
      for (int i = 0; i < 2; i++) {
        try {
          final double mbps = await api.measureUplink();
          if (mbps > best) best = mbps;
        } catch (_) {
          // 单次上行测量失败不阻塞；两次都失败时如实标记为未测到。
        }
      }
      measuredUplinkMbps = best > 0 ? best : null;
      // 测速失败时用保守值参与推荐，但 UI 会明确提示这是估算值。
      final double uplink = best > 0 ? best : 20.0;
      recommendation = QualityAdvisor.recommend(
        screen: screen,
        uplinkMbps: uplink,
        caps: caps,
      );
      notifyListeners();
    } catch (error) {
      diagnoseError = _friendly(error);
      showToast(diagnoseError!);
    } finally {
      diagnosing = false;
      _setBusy(false, null);
    }
  }

  void updateCaps(QualityCaps next) {
    caps = next;
    final ScreenInfo? screen = hostScreen;
    if (screen != null) {
      recommendation = QualityAdvisor.recommend(
        screen: screen,
        uplinkMbps: measuredUplinkMbps ?? recommendation?.uplinkMbps ?? 0,
        caps: caps,
      );
    }
    unawaited(_persistCaps());
    notifyListeners();
  }

  void resetCaps() => updateCaps(QualityCaps.none);

  Future<ScreenInfo> detectScreen() => detectScreenInfo();

  // ------------------------------------------------------------ 房主

  /// 创建房间并开始共享屏幕。把向导里选择的麦克风/系统声音真正用上。
  Future<bool> hostRoom({bool systemAudio = false, bool mic = true, String? displayId}) async {
    if (AppConfig.isWindows && displayId == null) {
      showToast('请选择要共享的显示器');
      return false;
    }
    if (!canHost) {
      showToast('电视端只能作为房客');
      return false;
    }
    if (session == null) await bootstrap();
    if (session == null) return false;
    _setBusy(true, '正在创建房间…');
    String? createdRoomId;
    try {
      final ScreenInfo screen = hostScreen ?? await detectScreen();
      hostScreen = screen;
      final QualityRecommendation rec = recommendation ??
          QualityAdvisor.recommend(
            screen: screen,
            uplinkMbps: measuredUplinkMbps ?? 20.0,
            caps: caps,
          );
      recommendation = rec;
      final RoomInfo info = await api.createRoom(maxOriginalLayer: rec.layer);
      createdRoomId = info.roomId;
      if (!await _connectWs()) {
        throw ApiException('WS_FAILED', '无法连接房间通道，请稍后重试');
      }
      final WsClient ws = _ws!;
      await _joinChannel(ws, info.roomId);
      ws.sendHostScreen(screen);
      final WebRtcService service = _rtc!;
      final List<LayerSpec> layers = QualityAdvisor.publishLayers(
        recommendation: rec,
        screen: screen,
        caps: caps,
      );
      await service.publishScreen(
        displayId: displayId,
        layers: layers,
        screen: screen,
        systemAudio: systemAudio,
        mic: mic,
        streamId: userId,
      );
      room = info;
      hostMaxLayer = info.maxOriginalLayer;
      publishing = true;
      micOn = service.hasMicStream;
      systemAudioActive = service.hasSystemAudio;
      if (mic && !micOn) showToast('麦克风不可用（权限或设备限制），已仅共享画面');
      if (systemAudio && !systemAudioActive) showToast('未采集到系统声音，已仅共享画面与麦克风');
      ws.setMic(micOn);
      meter.attach(service.primaryConnection);
      await PlatformBridge.startSession('正在共享', screenCapture: true);
      if (!mic) micOn = false;
      _setBusy(false, null);
      notifyListeners();
      return true;
    } catch (error) {
      if (createdRoomId != null) {
        try {
          await api.closeRoom(createdRoomId);
        } catch (_) {}
      }
      await _disconnectMedia();
      await PlatformBridge.stopSession();
      _resetRoomState();
      showToast(_friendly(error));
      _setBusy(false, null);
      return false;
    }
  }

  // ------------------------------------------------------------ 房客

  Future<bool> join(String code, {bool autoMic = false}) async {
    final String cleaned = code.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(cleaned)) {
      showToast('请输入 6 位数字配对码');
      return false;
    }
    if (session == null) await bootstrap();
    if (session == null) return false;
    _setBusy(true, '正在加入房间…');
    try {
      final RoomInfo info = await api.joinRoom(cleaned);
      if (!await _connectWs()) {
        throw ApiException('WS_FAILED', '无法连接房间通道，请稍后重试');
      }
      final WsClient ws = _ws!;
      final WebRtcService service = _rtc!;
      await service.prepareSubscriber();
      await _joinChannel(ws, info.roomId);
      room = info;
      hostMaxLayer = snapshot?.maxOriginalLayer ?? info.maxOriginalLayer;
      selectedQuality = QsLayer.auto;
      publishing = false;
      speakerMuted = false;
      meter.attach(service.primaryConnection);
      _discovery?.setRoomCode(info.code);
      _setBusy(false, null);
      notifyListeners();
      await PlatformBridge.startSession('正在观看');
      if (autoMic) unawaited(setMic(true));
      return true;
    } catch (error) {
      await _disconnectMedia();
      await PlatformBridge.stopSession();
      _resetRoomState();
      showToast(_friendly(error));
      _setBusy(false, null);
      return false;
    }
  }

  /// 手机当 TV 麦克风：TV 同意配对后，手机带着房间码进房并开麦。
  Future<bool> joinFromPairing(LanDevice tv) async {
    final String? code = tv.roomCode;
    if (code == null || code.isEmpty) {
      showToast('电视还没有房间码，请先在电视上进入房间');
      return false;
    }
    final bool ok = await join(code, autoMic: false);
    if (ok) {
      await setMic(true);
      showToast('已作为「手机麦克风」加入电视房间');
    }
    return ok;
  }

  // ------------------------------------------------------------ 媒体控制

  Future<void> setMic(bool on) async {
    final WsClient? ws = _ws;
    final WebRtcService? service = _rtc;
    if (ws == null || service == null) return;
    if (on && isMuted) {
      showToast('你已被房主禁言');
      return;
    }
    if (on == micOn) return;
    if (on) {
      try {
        if (service.hasMicStream) {
          service.setMicMuted(false);
        } else {
          await service.publishMic(streamId: userId);
        }
        ws.setMic(true);
        micOn = true;
        meter.attach(service.primaryConnection);
      } catch (error) {
        micOn = false;
        ws.setMic(false);
        showToast('麦克风不可用：请检查系统麦克风权限');
      }
    } else {
      service.setMicMuted(true);
      ws.setMic(false);
      micOn = false;
    }
    notifyListeners();
  }

  Future<void> setSpeakerMuted(bool muted) async {
    speakerMuted = muted;
    await _rtc?.setSpeakerMuted(muted);
    notifyListeners();
  }

  Future<void> setQuality(QsLayer layer) async {
    selectedQuality = layer;
    effectiveQuality = layer;
    notifyListeners();
    _ws?.setQuality(layer);
  }

  void toggleDanmaku() {
    showDanmaku = !showDanmaku;
    unawaited(_persistDanmaku());
    notifyListeners();
  }

  Future<void> sendChat(String text, {ChatKind kind = ChatKind.chat}) async {
    final String value = text.trim();
    if (value.isEmpty) return;
    _ws?.sendChat(value, kind: kind);
  }

  Future<void> kick(String targetUserId) async {
    final String? roomId = room?.roomId;
    if (roomId == null) return;
    try {
      await api.kick(roomId, targetUserId);
      showToast('已移出成员');
    } catch (error) {
      showToast(_friendly(error));
    }
  }

  Future<void> muteMember(String targetUserId, bool muted) async {
    final String? roomId = room?.roomId;
    if (roomId == null) return;
    try {
      await api.mute(roomId, targetUserId, muted);
    } catch (error) {
      showToast(_friendly(error));
    }
  }

  Future<void> grantControl(String? targetUserId) async {
    final String? roomId = room?.roomId;
    if (roomId == null) return;
    try {
      await api.grantControl(roomId, targetUserId);
      showToast(targetUserId == null ? '已收回控制权' : '已授予控制权');
    } catch (error) {
      showToast(_friendly(error));
    }
  }

  // ------------------------------------------------------------ 离开

  Future<void> _disconnectMedia() async {
    await _wsStateSub?.cancel();
    _wsStateSub = null;
    await _wsSub?.cancel();
    _wsSub = null;
    _ws?.leave();
    _ws?.close();
    _ws = null;
    _finishJoin(false);
    meter.detach();
    final WebRtcService? rtc = _rtc;
    _rtc = null;
    await rtc?.dispose();
    _controlSender?.dispose();
    _controlSender = null;
    final WindowsInjector? injector = _injector;
    _injector = null;
    if (injector != null) await injector.dispose();
  }

  void _resetRoomState() {
    room = null;
    snapshot = null;
    members = <Member>[];
    chat = <ChatMessage>[];
    danmaku = <ChatMessage>[];
    availableLayers = <QsLayer>[];
    hostMaxLayer = null;
    selectedQuality = QsLayer.auto;
    effectiveQuality = QsLayer.auto;
    controllerId = null;
    publishing = false;
    systemAudioActive = false;
    micOn = false;
    speakerMuted = false;
    connection = QsConnectionState.idle;
    pendingPairRequest = null;
    busy = false;
    busyText = null;
  }

  Future<void> leaveRoom({bool closeRoom = false}) async {
    if (room == null && _ws == null && _rtc == null) return;
    final String? roomId = room?.roomId;
    final bool wasHost = isHost;
    await _disconnectMedia();
    if (closeRoom && roomId != null && wasHost) {
      try {
        await api.closeRoom(roomId);
      } catch (_) {}
    }
    await PlatformBridge.stopSession();
    _discovery?.setRoomCode(null);
    _resetRoomState();
    notifyListeners();
  }

  // ------------------------------------------------------------ 局域网发现

  Future<void> _cancelDiscoverySubscriptions() async {
    await _deviceSub?.cancel();
    _deviceSub = null;
    await _pairRequestSub?.cancel();
    _pairRequestSub = null;
    await _pairedSub?.cancel();
    _pairedSub = null;
  }

  Future<void> startDiscovery() async {
    if (_discovery?.isRunning == true) return;
    // 每次开始都重新订阅：DiscoveryService.stop() 会关闭自己的 stream，
    // 旧订阅不能复用到新的 service 上。
    await _cancelDiscoverySubscriptions();
    await _discovery?.stop();
    _discovery = null;
    final DiscoveryService service = DiscoveryService(
      role: AppConfig.isTv ? 'tv' : 'phone',
      name: '$username的${AppConfig.isTv ? '电视' : '手机'}',
      deviceId: deviceId,
    );
    _discovery = service;
    _deviceSub = service.onDevice.listen((_) => _safeNotify());
    _pairRequestSub = service.onPairRequest.listen((LanDevice device) {
      pendingPairRequest = device;
      _safeNotify();
    });
    _pairedSub = service.onPaired.listen((LanDevice device) {
      pendingPairRequest = null;
      _safeNotify();
      if (!AppConfig.isTv && (device.roomCode?.isNotEmpty ?? false)) {
        unawaited(joinFromPairing(device));
      }
    });
    await service.start();
    final String? code = room?.code;
    if (code != null && code.isNotEmpty) service.setRoomCode(code);
    _safeNotify();
  }

  Future<void> stopDiscovery() async {
    await _cancelDiscoverySubscriptions();
    final DiscoveryService? service = _discovery;
    _discovery = null;
    pendingPairRequest = null;
    await service?.stop();
    _safeNotify();
  }

  /// 手机：选择附近电视 → 发配对请求（携带当前房间码，若有）。
  void pairWithTv(LanDevice device) {
    final String code = (device.roomCode?.isNotEmpty ?? false)
        ? device.roomCode!
        : (room?.code ?? '');
    if (code.isEmpty) {
      showToast('电视还没有房间码，请先在电视上进入房间');
      return;
    }
    _discovery?.pair(device.deviceId, code);
    showToast('已向「${device.name}」发送配对请求');
  }

  /// TV：确认配对（允许手机当麦克风）。
  Future<void> approvePair(LanDevice device) async {
    final String code = room?.code ?? '';
    pendingPairRequest = null;
    if (code.isEmpty) {
      _discovery?.reject(device.deviceId);
      notifyListeners();
      showToast('请先在电视上输入配对码进入房间，再允许手机加入');
      return;
    }
    _discovery?.approve(device.deviceId, code);
    notifyListeners();
    showToast('已允许「${device.name}」加入');
  }

  void rejectPair(LanDevice device) {
    _discovery?.reject(device.deviceId);
    pendingPairRequest = null;
    notifyListeners();
  }

  void setDiscoveryRoomCode(String? code) {
    _discovery?.setRoomCode(code);
  }

  // ------------------------------------------------------------ 控制（被授权时）

  /// 本端被授予控制权时：创建控制事件发送器（事件经 WS 转发给房主，由房主端注入）。
  void ensureControlSender() {
    _controlSender ??= ControlSender(send: (Map<String, dynamic> event) => _ws?.sendControl(event));
  }

  /// 本端作为被控端（Windows 房主）时：启动 PowerShell 注入器。
  Future<void> ensureController(WindowsInjector injector) async {
    final bool ok = await injector.start();
    if (ok) {
      _injector = injector;
      ensureControlSender();
    } else {
      await injector.dispose();
      showToast('远程控制暂不可用：无法启动输入注入组件');
    }
    _safeNotify();
  }

  Future<void> _startInjector() async {
    if (_injector != null || !isHost || !AppConfig.isWindows) return;
    final WindowsInjector injector = WindowsInjector();
    final bool ok = await injector.start();
    if (_disposed || !isHost) {
      await injector.dispose();
      return;
    }
    if (ok) {
      _injector = injector;
      _safeNotify();
    } else {
      await injector.dispose();
      showToast('远程控制暂不可用：无法启动输入注入组件');
    }
  }

  Future<void> injectLocal(Map<String, dynamic> event) async {
    await _injector?.inject(event);
  }

  /// 房客端：发送一段文字到房主电脑（远程键盘）。
  void sendControlText(String text) {
    if (text.isEmpty) return;
    _controlSender?.text(text);
  }

  /// 房客端：按一下某个键（Enter / Backspace / Escape …）。
  void sendControlKey(String code) {
    final ControlSender? sender = _controlSender;
    if (sender == null) return;
    sender.key(code, true);
    sender.key(code, false);
  }

  /// 房客端：滚轮（正值向上）。
  void sendControlWheel(double delta) {
    _controlSender?.wheel(0, delta);
  }

  // ------------------------------------------------------------ WS 内部

  void _finishJoin(bool success) {
    final pending = _joined;
    _joined = null;
    pending?.complete(success);
  }

  Future<void> _joinChannel(WsClient ws, String id) async {
    final pending = _joined = Completer<bool>();
    await ws.join(id);
    if (!await pending.future.timeout(const Duration(seconds: 10), onTimeout: () => false)) {
      throw ApiException('JOIN_FAILED', '未能进入房间，请检查配对码和网络');
    }
  }

  Future<bool> _connectWs() async {
    final Session? current = session;
    if (current == null) return false;
    final WsClient? previous = _ws;
    if (previous != null) {
      await _wsStateSub?.cancel();
      _wsStateSub = null;
      await _wsSub?.cancel();
      _wsSub = null;
      previous.close();
      _ws = null;
    }
    final WsClient ws = WsClient(token: current.token);
    _ws = ws;
    _wsSub = ws.events.listen(_handleWsMessage);
    _wsStateSub = ws.states.listen((QsConnectionState state) {
      connection = state;
      if (state == QsConnectionState.offline) _finishJoin(false);
      _safeNotify();
    });
    await ws.connect();
    if (!ws.isConnected) {
      throw ApiException('WS_FAILED', '无法连接房间通道，请检查网络后重试');
    }
    // ready 只在 join 后发送，订阅 offer 可能比 ready 更早到达。
    final ice = await api.iceServers();
    final WebRtcService rtc = WebRtcService(
      onSignal: (Map<String, dynamic> signal) => ws.sendSignal(signal),
      iceServers: ice,
    );
    rtc.onMediaChanged = _safeNotify;
    _rtc = rtc;
    await rtc.initRenderers();
    return true;
  }

  void _handleWsMessage(WsMessage message) {
    try {
      switch (message.type) {
        case 'room.snapshot':
          final RoomSnapshot snap = RoomSnapshot.fromJson(message.data);
          snapshot = snap;
          members = List<Member>.from(snap.members);
          chat = List<ChatMessage>.from(snap.chatHistory);
          danmaku = chat.where((ChatMessage m) => m.isDanmaku).toList(growable: false);
          controllerId = snap.controllerId;
          hostScreen = snap.hostScreen ?? hostScreen;
          hostMaxLayer = snap.maxOriginalLayer;
          availableLayers = List<QsLayer>.from(snap.layers);
          final Member? me = myMember;
          if (me != null && me.micOn) micOn = true;
          if (me != null && me.quality != QsLayer.auto) effectiveQuality = me.quality;
          _finishJoin(true);
          notifyListeners();
          break;
        case 'member.joined':
          final Member member = Member.fromJson(_map(message.data['member']));
          members = <Member>[
            ...members.where((Member m) => m.userId != member.userId),
            member,
          ];
          notifyListeners();
          break;
        case 'member.left':
          final String leftId = (message.data['userId'] as String?) ?? '';
          members = members.where((Member m) => m.userId != leftId).toList(growable: false);
          if (controllerId == leftId) controllerId = null;
          notifyListeners();
          break;
        case 'member.updated':
          final String id = (message.data['userId'] as String?) ?? '';
          final Map<String, dynamic> patch = _map(message.data['patch']);
          members = members.map((Member m) {
            if (m.userId != id) return m;
            return m.copyWith(
              micOn: patch['micOn'] is bool ? patch['micOn'] as bool : null,
              muted: patch['muted'] is bool ? patch['muted'] as bool : null,
              isController:
                  patch['isController'] is bool ? patch['isController'] as bool : null,
              quality: patch.containsKey('quality') ? QsLayer.parse(patch['quality']) : null,
            );
          }).toList(growable: false);
          notifyListeners();
          break;
        case 'chat.message':
          final ChatMessage chatMessage = ChatMessage.fromJson(_map(message.data['message']));
          chat = <ChatMessage>[...chat, chatMessage];
          if (chat.length > 240) chat = chat.sublist(chat.length - 240);
          if (chatMessage.isDanmaku) {
            danmaku = <ChatMessage>[...danmaku, chatMessage];
            if (danmaku.length > 120) danmaku = danmaku.sublist(danmaku.length - 120);
          }
          notifyListeners();
          break;
        case 'moderation.muted':
          final bool muted = message.data['muted'] == true;
          if (muted) {
            micOn = false;
            _rtc?.setMicMuted(true);
            showToast('你已被禁言');
          } else {
            showToast('已被解除禁言');
          }
          notifyListeners();
          break;
        case 'moderation.kicked':
          showToast('你已被移出房间');
          unawaited(leaveRoom());
          break;
        case 'control.granted':
          final String next = (message.data['controllerId'] as String?) ?? '';
          controllerId = next.isEmpty ? null : next;
          if (controllerId == userId) {
            ensureControlSender();
            showToast('房主已授予你控制权，打开底部「控制」即可操作');
          } else if (isHost && controllerId != null) {
            // 房主（被控端）在真正有人获得控制权时才启动注入器。
            unawaited(_startInjector());
          }
          notifyListeners();
          break;
        case 'control.revoked':
          if (hasControl) showToast('控制权已被收回');
          controllerId = null;
          if (isHost) {
            final WindowsInjector? injector = _injector;
            _injector = null;
            if (injector != null) unawaited(injector.dispose());
          }
          notifyListeners();
          break;
        case 'quality.changed':
          final String target = (message.data['userId'] as String?) ?? '';
          if (target != userId) break;
          final QsLayer layer = QsLayer.parse(message.data['layer']);
          effectiveQuality = layer;
          // 用户选择“自动”时保留 auto 偏好；手动选择却被上限裁剪时回显服务端结果。
          if (selectedQuality != QsLayer.auto && selectedQuality != layer) {
            selectedQuality = layer;
          }
          notifyListeners();
          break;
        case 'host.state':
          hostMaxLayer = QsLayer.parse(message.data['maxOriginalLayer']);
          if (message.data['layers'] is List) {
            availableLayers = (message.data['layers'] as List<dynamic>)
                .map((Object? e) => QsLayer.parse(e))
                .toList(growable: false);
          }
          if (message.data['screen'] is Map) {
            hostScreen = ScreenInfo.fromJson(_map(message.data['screen']));
          }
          notifyListeners();
          break;
        case 'room.closed':
          showToast('房间已关闭');
          unawaited(leaveRoom());
          break;
        case 'error':
          _finishJoin(false);
          final String text = (message.data['message'] as String?) ?? '房间操作失败';
          showToast(text);
          break;
        case 'rtc.signal':
          final Signal signal = Signal.fromJson(message.data);
          unawaited(_rtc?.handleSignal(signal).catchError((Object _) {
            if (!_disposed && room != null) showToast('音视频协商失败，请重新进入房间');
          }));
          break;
        case 'control.event':
          if (isHost) {
            final WindowsInjector? injector = _injector;
            if (injector != null) unawaited(injector.inject(message.data));
          }
          break;
        default:
          break;
      }
    } catch (error) {
      debugPrint('ws message error: $error');
    }
  }

  Map<String, dynamic> _map(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.map((Object? k, Object? v) => MapEntry(k.toString(), v));
    return <String, dynamic>{};
  }

  void _onMicLevel(double level) {
    final double next = level.clamp(0.0, 1.0);
    if ((next - micLevel).abs() < 0.008) return;
    micLevel = next;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  // ------------------------------------------------------------ toast / busy

  void showToast(String message) {
    if (_disposed) return;
    toast = message;
    notifyListeners();
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (_disposed) return;
      toast = null;
      notifyListeners();
    });
  }

  void clearToast() {
    toast = null;
    notifyListeners();
  }

  void _setBusy(bool value, String? text) {
    busy = value;
    busyText = text;
    _safeNotify();
  }

  String _friendly(Object error) {
    if (error is ApiException) return error.message;
    if (error is TimeoutException) return '操作超时，请检查网络后重试';
    final String raw = error.toString();
    // 不把底层异常里的地址/端口带进 UI 文案。
    if (raw.contains('SocketException') || raw.contains('Connection')) {
      return '网络连接失败，请检查网络后重试';
    }
    return '操作失败：$raw';
  }

  @override
  void dispose() {
    _disposed = true;
    _toastTimer?.cancel();
    _wsSub?.cancel();
    _wsStateSub?.cancel();
    _meterSub?.cancel();
    _deviceSub?.cancel();
    _pairRequestSub?.cancel();
    _pairedSub?.cancel();
    meter.dispose();
    _controlSender?.dispose();
    _injector?.dispose();
    _discovery?.stop();
    _rtc?.dispose();
    _ws?.close();
    api.close();
    super.dispose();
  }
}
