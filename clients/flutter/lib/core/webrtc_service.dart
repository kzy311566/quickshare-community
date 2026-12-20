import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'config.dart';
import 'models.dart';

/// flutter_webrtc 封装（docs/PROTOCOL.md §5）。
///
/// 拓扑：与服务器 SFU 之间最多两条 PeerConnection
///  - `pub`：客户端 offer → 服务端 answer（房主推 屏幕+系统声音+麦克风；房客只推 mic）；
///  - `sub`：服务端 offer → 客户端 answer（只收）。
/// 轨道命名：stream id = 发布者 userId；label = video / system / mic（由采集轨自然带出）。
class WebRtcService {
  static Future<Map<String, String>> displays() async {
    final screens = await desktopCapturer.getSources(types: [SourceType.Screen]);
    return {for (final screen in screens) screen.id: screen.name};
  }

  WebRtcService({required this.onSignal, required this.iceServers});

  /// 把信令交给 WsClient.sendSignal（`rtc.signal`）
  final void Function(Map<String, dynamic> signal) onSignal;
  final List<Map<String, dynamic>> iceServers;

  /// 媒体轨/渲染器发生变化时通知 UI 重建（例如远端画面首次到达）。
  void Function()? onMediaChanged;

  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();

  RTCPeerConnection? _pub;
  RTCPeerConnection? _sub;
  MediaStream? _screenStream;
  MediaStream? _micStream;
  bool _renderersReady = false;
  bool _micMuted = false;
  bool _speakerMuted = false;
  bool _micAttached = false;
  bool hasMicStream = false;
  bool hasSystemAudio = false;

  // 远端描述设置之前到达的 ICE 候选要先排队，否则 addCandidate 在某些平台会抛错。
  bool _pubRemoteSet = false;
  bool _subRemoteSet = false;
  final List<RTCIceCandidate> _pendingPubIce = <RTCIceCandidate>[];
  final List<RTCIceCandidate> _pendingSubIce = <RTCIceCandidate>[];

  /// 供音频电平统计使用（优先发布端，其次订阅端）
  dynamic get primaryConnection => _pub ?? _sub;
  bool get isPublishing => _pub != null;
  bool get isSubscribed => _sub != null;
  RTCVideoRenderer get remoteVideo => remoteRenderer;
  RTCVideoRenderer get localVideo => localRenderer;

  Future<void> initRenderers() async {
    if (_renderersReady) return;
    await remoteRenderer.initialize();
    await localRenderer.initialize();
    _renderersReady = true;
  }

  Map<String, dynamic> _pcConfig() => <String, dynamic>{
        'iceServers': iceServers,
        'sdpSemantics': 'unified-plan',
        'bundlePolicy': 'max-bundle',
        'rtcpMuxPolicy': 'require',
        'iceTransportPolicy': 'all',
      };

  Future<RTCPeerConnection> _ensurePub() async {
    final existing = _pub;
    if (existing != null) return existing;
    final pc = await createPeerConnection(_pcConfig());
    pc.onIceCandidate = (RTCIceCandidate candidate) {
      onSignal(<String, dynamic>{
        'peer': 'pub',
        'kind': 'ice',
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
    };
    _pub = pc;
    return pc;
  }

  Future<RTCPeerConnection> _ensureSub() async {
    final existing = _sub;
    if (existing != null) return existing;
    final pc = await createPeerConnection(_pcConfig());
    pc.onIceCandidate = (RTCIceCandidate candidate) {
      onSignal(<String, dynamic>{
        'peer': 'sub',
        'kind': 'ice',
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
    };
    pc.onTrack = (RTCTrackEvent event) {
      if (event.track.kind == 'audio') {
        event.track.enabled = !_speakerMuted;
      } else if (event.track.kind == 'video' && event.streams.isNotEmpty) {
        remoteRenderer.srcObject = event.streams.first;
      }
      onMediaChanged?.call();
    };
    _sub = pc;
    return pc;
  }

  // ------------------------------------------------------------ 发布

  /// 房主：屏幕 + 可选系统声音 + 可选麦克风，按 [layers] 配 simulcast（只发选中档及以下）
  Future<void> publishScreen({
    String? displayId,
    required List<LayerSpec> layers,
    required ScreenInfo screen,
    required bool systemAudio,
    required bool mic,
    required String streamId,
  }) async {
    await initRenderers();
    final pc = await _ensurePub();
    final stream = await _captureScreen(screen: screen, systemAudio: systemAudio,
        displayId: displayId, fps: layers.isEmpty ? 30 : layers.first.maxFps);
    _screenStream = stream;
    localRenderer.srcObject = stream;

    final videoTracks = stream.getVideoTracks();
    if (videoTracks.isEmpty) {
      throw StateError('屏幕采集没有视频轨');
    }
    final localStream = await createLocalMediaStream(streamId);

    final useSimulcast = layers.isNotEmpty && layers.length > 1;
    var addedVideo = false;
    if (useSimulcast) {
      try {
        final encodings = layers
            .map((layer) => RTCRtpEncoding(
                  rid: layer.id.wire,
                  maxBitrate: layer.bitrateKbps * 1000,
                  maxFramerate: layer.maxFps,
                  scaleResolutionDownBy: _scaleFor(screen, layer),
                ))
            .toList(growable: false);
        await pc.addTransceiver(
          track: videoTracks.first,
          init: RTCRtpTransceiverInit(
            direction: TransceiverDirection.SendOnly,
            streams: <MediaStream>[localStream],
            sendEncodings: encodings,
          ),
        );
        addedVideo = true;
      } catch (_) {
        addedVideo = false;
      }
    }
    if (!addedVideo) {
      await pc.addTrack(videoTracks.first, localStream);
    }
    // 系统声音（若采集流带音频轨）
    for (final audioTrack in stream.getAudioTracks()) {
      await pc.addTrack(audioTrack, localStream);
    }
    if (mic) {
      // 麦克风不可用（权限被拒/设备无麦）时降级为仅画面，不中断共享
      try {
        await _attachMic(pc, localStream);
      } catch (_) {
        hasMicStream = false;
        _micAttached = false;
      }
    }
    await _sendOffer(pc);
  }

  /// 房客：只推麦克风（协议上即“房客 mic”）
  Future<void> publishMic({required String streamId}) async {
    await initRenderers();
    final pc = await _ensurePub();
    final localStream = await createLocalMediaStream(streamId);
    await _attachMic(pc, localStream);
    await _sendOffer(pc);
  }

  Future<void> _attachMic(RTCPeerConnection pc, MediaStream stream) async {
    if (_micAttached && _micStream != null) return;
    final micStream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
      'audio': <String, dynamic>{
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
      },
      'video': false,
    });
    _micStream = micStream;
    for (final track in micStream.getAudioTracks()) {
      track.enabled = !_micMuted;
      await pc.addTrack(track, stream);
    }
    hasMicStream = micStream.getAudioTracks().isNotEmpty;
    _micAttached = true;
  }

  Future<MediaStream> _captureScreen({
    String? displayId,
    required ScreenInfo screen,
    required bool systemAudio,
    required int fps,
  }) async {
    final Map<String, dynamic> video = <String, dynamic>{
      if (displayId != null) 'deviceId': {'exact': displayId},
      'width': screen.width,
      'height': screen.height,
      'frameRate': fps,
      if (AppConfig.isWindows) 'mandatory': <String, dynamic>{'frameRate': fps.toDouble()},
    };
    // Android 走 MediaProjection（flutter_webrtc 内部请求授权）；Windows 走桌面采集。
    // 系统声音在 Android 13+ 需要应用内音频捕获，插件能力不足时由 AppState 提示降级。
    Future<MediaStream> capture(bool audio) =>
        navigator.mediaDevices.getDisplayMedia(<String, dynamic>{
          'video': video,
          'audio': audio,
        });
    try {
      final MediaStream stream = await capture(systemAudio);
      hasSystemAudio = systemAudio && stream.getAudioTracks().isNotEmpty;
      return stream;
    } catch (error) {
      if (!systemAudio) rethrow;
      // 带系统声音采集失败时退回仅画面，避免整个共享失败。
      final MediaStream stream = await capture(false);
      hasSystemAudio = false;
      return stream;
    }
  }

  Future<void> _sendOffer(RTCPeerConnection pc) async {
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    onSignal(<String, dynamic>{
      'peer': 'pub',
      'kind': 'offer',
      'type': 'offer',
      'sdp': offer.sdp,
    });
  }

  // ------------------------------------------------------------ 订阅

  Future<void> prepareSubscriber() async {
    await initRenderers();
    await _ensureSub();
  }

  Future<void> _signals = Future<void>.value();
  bool _closed = false;

  Future<void> handleSignal(Signal signal) {
    final next = _signals.then((_) => _applySignal(signal));
    _signals = next.catchError((Object _) {});
    return next;
  }

  Future<void> _applySignal(Signal signal) async {
    if (_closed) return;
    if (signal.peer == 'sub') {
      await _handleSubSignal(signal);
    } else {
      await _handlePubSignal(signal);
    }
  }

  Future<void> _handlePubSignal(Signal signal) async {
    final pc = _pub;
    if (pc == null) return;
    switch (signal.kind) {
      case 'answer':
        final sdp = signal.sdp;
        if (sdp == null || sdp.isEmpty) return;
        await pc.setRemoteDescription(RTCSessionDescription(sdp, signal.type ?? 'answer'));
        _pubRemoteSet = true;
        await _flushIce(pc, _pendingPubIce);
        break;
      case 'ice':
        final candidate = signal.candidate;
        if (candidate == null || candidate.isEmpty) return;
        final RTCIceCandidate ice = RTCIceCandidate(
          candidate,
          signal.sdpMid ?? '0',
          signal.sdpMLineIndex ?? 0,
        );
        if (!_pubRemoteSet) {
          _pendingPubIce.add(ice);
          return;
        }
        await pc.addCandidate(ice);
        break;
      default:
        break;
    }
  }

  Future<void> _handleSubSignal(Signal signal) async {
    final pc = await _ensureSub();
    switch (signal.kind) {
      case 'offer':
        final sdp = signal.sdp;
        if (sdp == null || sdp.isEmpty) return;
        await pc.setRemoteDescription(RTCSessionDescription(sdp, signal.type ?? 'offer'));
        _subRemoteSet = true;
        await _flushIce(pc, _pendingSubIce);
        final answer = await pc.createAnswer();
        await pc.setLocalDescription(answer);
        onSignal(<String, dynamic>{
          'peer': 'sub',
          'kind': 'answer',
          'type': 'answer',
          'sdp': answer.sdp,
        });
        break;
      case 'answer':
        final sdp = signal.sdp;
        if (sdp == null || sdp.isEmpty) return;
        await pc.setRemoteDescription(RTCSessionDescription(sdp, signal.type ?? 'answer'));
        _subRemoteSet = true;
        await _flushIce(pc, _pendingSubIce);
        break;
      case 'ice':
        final candidate = signal.candidate;
        if (candidate == null || candidate.isEmpty) return;
        final RTCIceCandidate ice = RTCIceCandidate(
          candidate,
          signal.sdpMid ?? '0',
          signal.sdpMLineIndex ?? 0,
        );
        if (!_subRemoteSet) {
          _pendingSubIce.add(ice);
          return;
        }
        await pc.addCandidate(ice);
        break;
      default:
        break;
    }
  }

  Future<void> _flushIce(RTCPeerConnection pc, List<RTCIceCandidate> pending) async {
    if (pending.isEmpty) return;
    final List<RTCIceCandidate> queued = List<RTCIceCandidate>.of(pending);
    pending.clear();
    for (final RTCIceCandidate candidate in queued) {
      try {
        await pc.addCandidate(candidate);
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------ 音频控制

  void setMicMuted(bool muted) {
    _micMuted = muted;
    final tracks = _micStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      track.enabled = !muted;
    }
  }

  /// 远端声音：flutter_webrtc 自动播放；这里通过 track.enabled 做静音
  Future<void> setSpeakerMuted(bool muted) async {
    _speakerMuted = muted;
    final pc = _sub;
    if (pc == null) return;
    try {
      final receivers = await pc.getReceivers();
      for (final receiver in receivers) {
        final track = receiver.track;
        if (track != null && track.kind == 'audio') {
          track.enabled = !muted;
        }
      }
    } catch (_) {}
  }

  bool get speakerMuted => _speakerMuted;

  /// 本机是否具备可用麦克风（采集失败即视为没有）
  Future<bool> probeMic() async {
    try {
      if (AppConfig.isTv) return true;
      final stream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': true,
        'video': false,
      });
      final tracks = stream.getAudioTracks();
      final ok = tracks.isNotEmpty;
      for (final track in tracks) {
        await track.stop();
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  double _scaleFor(ScreenInfo screen, LayerSpec layer) {
    final targetHeight = layer.maxHeight <= 0 ? screen.height : layer.maxHeight;
    if (targetHeight <= 0) return 1;
    final scale = screen.height / targetHeight;
    return scale <= 1 ? 1 : scale;
  }

  Future<void> dispose() async {
    _closed = true;
    await _signals;
    try {
      for (final track in _screenStream?.getTracks() ?? const <MediaStreamTrack>[]) {
        await track.stop();
      }
      for (final track in _micStream?.getTracks() ?? const <MediaStreamTrack>[]) {
        await track.stop();
      }
    } catch (_) {}
    _screenStream = null;
    _micStream = null;
    try {
      await _pub?.close();
    } catch (_) {}
    try {
      await _sub?.close();
    } catch (_) {}
    _pub = null;
    _sub = null;
    _pubRemoteSet = false;
    _subRemoteSet = false;
    _pendingPubIce.clear();
    _pendingSubIce.clear();
    _micAttached = false;
    hasMicStream = false;
    _micMuted = false;
    _speakerMuted = false;
    hasSystemAudio = false;
    localRenderer.srcObject = null;
    remoteRenderer.srcObject = null;
    try {
      await localRenderer.dispose();
      await remoteRenderer.dispose();
    } catch (_) {}
    _renderersReady = false;
  }
}
