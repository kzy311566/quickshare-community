import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/config.dart';
import 'core/models.dart';
import 'state/app_state.dart';
import 'ui/screens/launch_screen.dart';
import 'ui/screens/tv_home_screen.dart';
import 'ui/theme.dart';
import 'ui/widgets/toast.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
    systemNavigationBarColor: AppColors.wall,
    systemNavigationBarIconBrightness: Brightness.dark,
  ));
  if (AppConfig.isTv) {
    await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }
  final prefs = await SharedPreferences.getInstance();
  AppConfig.endpoint = AppConfig.parseOrigin(prefs.getString('serverOrigin') ?? '');
  runApp(const QuickShareApp());
}

class QuickShareApp extends StatelessWidget {
  const QuickShareApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppState>(
      create: (_) => AppState(),
      child: MaterialApp(
        title: '快享',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        builder: (BuildContext context, Widget? child) => Stack(
          children: <Widget>[
            if (child != null) child,
            const ToastHost(),
          ],
        ),
        home: const ServerGate(),
      ),
    );
  }
}

class ServerGate extends StatefulWidget {
  const ServerGate({super.key});
  @override
  State<ServerGate> createState() => _ServerGateState();
}

class _ServerGateState extends State<ServerGate> {
  final address = TextEditingController();
  String? error;
  bool ready = false;
  bool loading = false;

  @override
  void initState() {
    super.initState();
    if (AppConfig.isConfigured) {
      address.text = AppConfig.httpBase;
      WidgetsBinding.instance.addPostFrameCallback((_) => connect());
    }
  }

  Future<void> connect() async {
    if (!mounted || loading) return;
    final origin = AppConfig.parseOrigin(address.text);
    if (origin == null) {
      setState(() => error = '请输入有效的 HTTP 或 HTTPS 地址');
      return;
    }
    setState(() { loading = true; error = null; });
    AppConfig.endpoint = origin;
    try {
      final state = context.read<AppState>();
      await state.bootstrap();
      if (state.session == null) {
        if (mounted) setState(() => error = '连接失败，请检查服务地址和网络');
        return;
      }
      await (await SharedPreferences.getInstance()).setString('serverOrigin', origin);
      if (mounted) setState(() => ready = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void restart() {
    AppConfig.endpoint = null;
    runApp(QuickShareApp(key: UniqueKey()));
  }

  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ready) {
      return Scaffold(
        appBar: AppBar(toolbarHeight: 40, actions: [
          IconButton(tooltip: '切换服务器', icon: const Icon(Icons.dns_outlined),
            onPressed: () async {
              await (await SharedPreferences.getInstance()).remove('serverOrigin');
              if (mounted) restart();
            }),
        ]),
        body: const RootGate(),
      );
    }
    return Scaffold(body: Center(child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: SizedBox(width: 420, child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('快享 · 连接服务器', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 24),
        TextField(controller: address, autofocus: true, enabled: !loading,
          decoration: InputDecoration(labelText: '服务器地址', hintText: 'https://share.example.com', errorText: error),
          onSubmitted: (_) => connect()),
        const SizedBox(height: 16),
        FilledButton(onPressed: loading ? null : connect, child: Text(loading ? '连接中…' : '连接')),
      ])),
    )));
  }
}

class RootGate extends StatefulWidget {
  const RootGate({super.key});

  @override
  State<RootGate> createState() => _RootGateState();
}

class _RootGateState extends State<RootGate> {
  String? _dialogDeviceId;

  @override
  Widget build(BuildContext context) {
    final bool isTv = context.select<AppState, bool>((AppState state) => state.isTv);
    final LanDevice? pending = context.select<AppState, LanDevice?>(
      (AppState state) => state.pendingPairRequest,
    );
    if (isTv && pending != null && pending.deviceId != _dialogDeviceId) {
      _dialogDeviceId = pending.deviceId;
      WidgetsBinding.instance.addPostFrameCallback((_) => _showPairDialog(pending));
    }
    return isTv ? const TvHomeScreen() : const LaunchScreen();
  }

  /// TV 的配对请求弹窗放在根路由，电视在房间页时也能确认「手机当麦克风」。
  Future<void> _showPairDialog(LanDevice device) async {
    if (!mounted) return;
    final AppState state = context.read<AppState>();
    final bool inRoom = state.room != null;
    final bool? allowed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) => AlertDialog(
        icon: Container(
          width: 52,
          height: 52,
          decoration: const BoxDecoration(color: AppColors.primarySoft, shape: BoxShape.circle),
          child: const Icon(Icons.phone_iphone_rounded, color: AppColors.primary, size: 26),
        ),
        title: const Text('配对请求'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '「${device.name}」希望作为这台电视的麦克风加入房间。',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: inRoom ? AppColors.primarySoft : AppColors.amberSoft,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                inRoom
                    ? '将加入你当前所在的房间（房间码 ${state.room?.code ?? ''}）。'
                    : '你还没有进入房间。请先在电视上输入配对码加入房间，再允许手机加入。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: inRoom ? AppColors.primary : AppColors.amber,
                ),
              ),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(inRoom ? '允许加入' : '知道了'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    _dialogDeviceId = null;
    if (allowed == true && inRoom) {
      await state.approvePair(device);
    } else {
      state.rejectPair(device);
    }
  }
}
