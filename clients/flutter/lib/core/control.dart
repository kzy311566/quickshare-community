import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';


/// 控制事件发送（本端作为「控制者」时使用）。
///
/// - 鼠标移动 ≥30Hz 节流合并，只发最新值；
/// - 所有事件带自增 `seq`；
/// - 坐标是**归一化 0..1**（相对房主主屏），由被控端换算物理像素。
class ControlSender {
  ControlSender({
    required this.send,
    this.throttle = const Duration(milliseconds: 33),
  });

  final void Function(Map<String, dynamic> event) send;
  final Duration throttle;

  String mode = 'absolute'; // absolute | trackpad | gamepad
  int _seq = 0;
  Timer? _moveTimer;
  Map<String, dynamic>? _pendingMove;

  void _emit(Map<String, dynamic> event) {
    _seq += 1;
    send(<String, dynamic>{...event, 'seq': _seq});
  }

  void move(double x, double y) {
    _pendingMove = <String, dynamic>{
      'kind': 'mouse.move',
      'x': x.clamp(0.0, 1.0),
      'y': y.clamp(0.0, 1.0),
    };
    _moveTimer ??= Timer.periodic(throttle, (_) {
      final pending = _pendingMove;
      _pendingMove = null;
      if (pending != null) _emit(pending);
    });
  }

  void button(int button, bool down, double x, double y) {
    _emit(<String, dynamic>{
      'kind': 'mouse.button',
      'button': button,
      'down': down,
      'x': x.clamp(0.0, 1.0),
      'y': y.clamp(0.0, 1.0),
    });
  }

  void wheel(double dx, double dy) {
    _emit(<String, dynamic>{'kind': 'mouse.wheel', 'dx': dx, 'dy': dy});
  }

  void key(String code, bool down, {Map<String, bool>? mods}) {
    _emit(<String, dynamic>{
      'kind': 'key',
      'code': code,
      'down': down,
      'mods': mods ??
          <String, bool>{'ctrl': false, 'alt': false, 'shift': false, 'meta': false},
    });
  }

  void text(String text) {
    _emit(<String, dynamic>{'kind': 'text', 'text': text});
  }

  void touch(int id, String phase, double x, double y) {
    _emit(<String, dynamic>{
      'kind': 'touch',
      'id': id,
      'phase': phase,
      'x': x.clamp(0.0, 1.0),
      'y': y.clamp(0.0, 1.0),
    });
  }

  void gamepad({String? button, bool? down, Map<String, double>? axis}) {
    _emit(<String, dynamic>{
      'kind': 'gamepad',
      if (button != null) 'button': button,
      if (down != null) 'down': down,
      if (axis != null) 'axis': axis,
    });
  }

  void dispose() {
    _moveTimer?.cancel();
    _moveTimer = null;
  }
}

/// Windows 被控端输入注入：常驻 PowerShell helper（injector.ps1）。
///
/// helper 协议：stdin/stdout 每行一个 JSON，命令见脚本头部注释
/// （ping/screen/move/button/wheel/key/text/quit）。脚本来自打包资源
/// `platform/windows/assets/injector.ps1`，运行时释放到临时目录再启动。
class WindowsInjector {
  WindowsInjector();

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  final List<Completer<Map<String, dynamic>>> _pending =
      <Completer<Map<String, dynamic>>>[];
  bool _started = false;
  String? lastError;

  bool get isRunning => _started;

  Future<bool> start() async {
    if (_started) return true;
    if (!Platform.isWindows) {
      lastError = '仅 Windows 支持输入注入';
      return false;
    }
    try {
      final scriptPath = await _extractInjector();
      final process = await Process.start(
        'powershell',
        <String>[
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          scriptPath,
        ],
        runInShell: false,
      );
      _process = process;
      _stdoutSub = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onLine);
      _stderrSub = process.stderr.transform(utf8.decoder).listen((_) {});
      process.exitCode.then((_) {
        _started = false;
        _completeAll(<String, dynamic>{'ok': false, 'error': 'injector exited'});
      });
      _started = true;
      await send(<String, dynamic>{'k': 'ping'}).timeout(const Duration(seconds: 5),
          onTimeout: () => <String, dynamic>{'ok': false});
      return true;
    } catch (error) {
      lastError = '$error';
      _started = false;
      return false;
    }
  }

  Future<String> _extractInjector() async {
    final content = await rootBundle.loadString('platform/windows/assets/injector.ps1');
    final dir = await Directory.systemTemp.createTemp('quickshare_injector');
    final file = File('${dir.path}${Platform.pathSeparator}injector.ps1');
    await file.writeAsString(content, flush: true);
    return file.path;
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    Map<String, dynamic> decoded;
    try {
      final raw = jsonDecode(line);
      decoded = raw is Map
          ? raw.map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{'ok': false};
    } catch (_) {
      decoded = <String, dynamic>{'ok': false, 'raw': line};
    }
    if (_pending.isEmpty) return;
    final completer = _pending.removeAt(0);
    if (!completer.isCompleted) completer.complete(decoded);
  }

  Future<Map<String, dynamic>> send(Map<String, dynamic> command) {
    final process = _process;
    if (process == null || !_started) {
      return Future<Map<String, dynamic>>.value(
        <String, dynamic>{'ok': false, 'error': 'injector 未启动'},
      );
    }
    final completer = Completer<Map<String, dynamic>>();
    _pending.add(completer);
    try {
      process.stdin.writeln(jsonEncode(command));
      process.stdin.flush();
    } catch (error) {
      _pending.remove(completer);
      return Future<Map<String, dynamic>>.value(
        <String, dynamic>{'ok': false, 'error': '$error'},
      );
    }
    return completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {
        _pending.remove(completer);
        return <String, dynamic>{'ok': false, 'error': 'timeout'};
      },
    );
  }

  /// 把控制事件转成 injector 命令（仅鼠标/键盘/文本；触摸由被控端自行映射）
  Future<Map<String, dynamic>?> inject(Map<String, dynamic> event) async {
    final kind = (event['kind'] as String?) ?? '';
    switch (kind) {
      case 'mouse.move':
        return send(<String, dynamic>{'k': 'move', 'x': event['x'], 'y': event['y']});
      case 'mouse.button':
        return send(<String, dynamic>{
          'k': 'button',
          'b': event['button'] ?? 0,
          'down': event['down'] == true,
        });
      case 'mouse.wheel':
        return send(<String, dynamic>{'k': 'wheel', 'dx': event['dx'] ?? 0, 'dy': event['dy'] ?? 0});
      case 'key':
        return send(<String, dynamic>{
          'k': 'key',
          'code': event['code'],
          'down': event['down'] == true,
          'mods': event['mods'] ?? <String, bool>{},
        });
      case 'text':
        return send(<String, dynamic>{'k': 'text', 't': event['text'] ?? ''});
      default:
        return null;
    }
  }

  void _completeAll(Map<String, dynamic> value) {
    for (final completer in _pending) {
      if (!completer.isCompleted) completer.complete(value);
    }
    _pending.clear();
  }

  Future<void> dispose() async {
    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();
    _stdoutSub = null;
    _stderrSub = null;
    try {
      _process?.stdin.writeln(jsonEncode(<String, dynamic>{'k': 'quit'}));
      await _process?.stdin.flush();
    } catch (_) {}
    try {
      _process?.kill();
    } catch (_) {}
    _process = null;
    _started = false;
    _completeAll(<String, dynamic>{'ok': false, 'error': 'disposed'});
  }
}
