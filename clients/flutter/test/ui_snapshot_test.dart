import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:quickshare_app/core/models.dart';
import 'package:quickshare_app/core/quality.dart';
import 'package:quickshare_app/state/app_state.dart';
import 'package:quickshare_app/ui/screens/host_room_screen.dart';
import 'package:quickshare_app/ui/screens/host_wizard_screen.dart';
import 'package:quickshare_app/ui/screens/join_screen.dart';
import 'package:quickshare_app/ui/screens/launch_screen.dart';
import 'package:quickshare_app/ui/screens/tv_home_screen.dart';
import 'package:quickshare_app/ui/screens/username_screen.dart';
import 'package:quickshare_app/ui/screens/viewer_room_screen.dart';
import 'package:quickshare_app/ui/theme.dart';
import 'package:quickshare_app/ui/widgets/toast.dart';

/// 视觉回归 / 截图辅助：
///   QS_SNAPSHOT_DIR=.artifacts/shots flutter test test/ui_snapshot_test.dart
/// 未设置环境变量时只做布局冒烟（不写文件）。
final String? _snapshotDir = Platform.environment['QS_SNAPSHOT_DIR'];
ThemeData? _testTheme;

Future<void> _loadFonts() async {
  const List<String> candidates = <String>[
    r'C:\Windows\Fonts\Deng.ttf',
    r'C:\Windows\Fonts\Dengb.ttf',
  ];
  final List<String> existing = candidates.where((String p) => File(p).existsSync()).toList();
  if (existing.isEmpty) return;
  final FontLoader loader = FontLoader('QsTestSans');
  for (final String path in existing) {
    final Uint8List bytes = await File(path).readAsBytes();
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
  final ThemeData base = AppTheme.light();
  _testTheme = base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: 'QsTestSans'),
  );
}

ThemeData _theme() => _testTheme ?? AppTheme.light();

class _LayoutState extends AppState {
  @override
  Future<void> startDiscovery() async {}
}

AppState _newState({String username = '林小满'}) {
  final AppState state = _LayoutState();
  state.session = Session(token: 'test-token', userId: 'u_me', username: username);
  return state;
}

Widget _app(AppState state, Widget home, GlobalKey boundaryKey) {
  return RepaintBoundary(
    key: boundaryKey,
    child: ChangeNotifierProvider<AppState>.value(
      value: state,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(),
        builder: (BuildContext context, Widget? child) => Stack(
          children: <Widget>[
            if (child != null) child,
            const ToastHost(),
          ],
        ),
        home: home,
      ),
    ),
  );
}

Future<void> _pumpScreen(
  WidgetTester tester,
  AppState state,
  Widget home, {
  Size size = const Size(1280, 800),
}) async {
  await tester.binding.setSurfaceSize(size);
  final GlobalKey key = GlobalKey();
  await tester.pumpWidget(_app(state, home, key));
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pump(const Duration(milliseconds: 320));
  _lastKey = key;
}

GlobalKey? _lastKey;

Future<void> _shot(WidgetTester tester, String name) async {
  if (_snapshotDir == null || _snapshotDir!.isEmpty) return;
  final GlobalKey? key = _lastKey;
  if (key == null) return;
  await tester.pump();
  final RenderRepaintBoundary boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
  final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
  final ByteData? data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  if (data == null) return;
  final Directory dir = Directory(_snapshotDir!);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  File('${dir.path}/$name.png').writeAsBytesSync(data.buffer.asUint8List());
  // ignore: avoid_print
  print('snapshot: $name');
  });
}

List<Member> _members() => const <Member>[
      Member(
        userId: 'u_me',
        username: '林小满',
        role: MemberRole.viewer,
        micOn: true,
        muted: false,
        isController: false,
        quality: QsLayer.hd,
        device: DeviceKind.windows,
      ),
      Member(
        userId: 'u_host',
        username: '陈一鸣',
        role: MemberRole.host,
        micOn: true,
        muted: false,
        isController: false,
        quality: QsLayer.q,
        device: DeviceKind.windows,
      ),
      Member(
        userId: 'u_2',
        username: '阿澈',
        role: MemberRole.viewer,
        micOn: false,
        muted: false,
        isController: false,
        quality: QsLayer.auto,
        device: DeviceKind.android,
      ),
    ];

List<ChatMessage> _chats() => <ChatMessage>[
      const ChatMessage(
        id: 'c1',
        userId: 'u_host',
        username: '陈一鸣',
        text: '晚上好！先在这里聊会儿。',
        kind: ChatKind.chat,
        ts: 1766000000000,
      ),
      const ChatMessage(
        id: 'c2',
        userId: 'u_2',
        username: '阿澈',
        text: '画质很清晰，声音也听得到。',
        kind: ChatKind.chat,
        ts: 1766000060000,
      ),
      const ChatMessage(
        id: 'c3',
        userId: 'u_me',
        username: '林小满',
        text: '这个界面好看多了！',
        kind: ChatKind.danmaku,
        ts: 1766000120000,
      ),
    ];

void main() {
  setUpAll(_loadFonts);

  testWidgets('启动页：宽屏 + 手机截图 / 布局', (WidgetTester tester) async {
    final AppState state = _newState();
    addTearDown(state.dispose);
    await _pumpScreen(tester, state, const LaunchScreen(), size: const Size(1280, 760));
    await _shot(tester, '01-launch-wide');
    expect(find.text('发起共享'), findsOneWidget);
    if (Platform.isWindows) expect(find.byKey(const ValueKey('join-code-field')), findsOneWidget);

    await _pumpScreen(tester, state, const LaunchScreen(), size: const Size(390, 844));
    await _shot(tester, '02-launch-phone');
    expect(tester.takeException(), isNull);
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('用户名页', (WidgetTester tester) async {
    final AppState state = _newState();
    addTearDown(state.dispose);
    await _pumpScreen(tester, state, const UsernameScreen(), size: const Size(390, 844));
    await _shot(tester, '03-username-phone');
    expect(find.text('怎么称呼你？'), findsOneWidget);
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('房主向导：四步截图 + 翻页', (WidgetTester tester) async {
    final AppState state = _newState();
    addTearDown(state.dispose);
    const ScreenInfo screen = ScreenInfo(width: 2560, height: 1440, refreshRate: 165);
    state.hostScreen = screen;
    state.measuredUplinkMbps = 100;
    state.recommendation = QualityAdvisor.recommend(screen: screen, uplinkMbps: 100);
    await _pumpScreen(tester, state, const HostWizardScreen(), size: const Size(1180, 800));
    await _shot(tester, '04-wizard-1-prepare');

    await tester.tap(find.byKey(const ValueKey<String>('wizard-next')));
    await tester.pump(const Duration(milliseconds: 500));
    await _shot(tester, '05-wizard-2-diagnose');
    expect(find.text('原画'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('wizard-next')));
    await tester.pump(const Duration(milliseconds: 500));
    await _shot(tester, '06-wizard-3-capture');
    expect(find.byKey(const ValueKey<String>('wizard-mic-switch')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('wizard-next')));
    await tester.pump(const Duration(milliseconds: 500));
    await _shot(tester, '07-wizard-4-quality');
    expect(find.text('分辨率上限'), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pump(const Duration(milliseconds: 300));
    await _shot(tester, '08-wizard-4-quality-phone');
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('加入页：手机截图', (WidgetTester tester) async {
    final AppState state = _newState();
    addTearDown(state.dispose);
    await _pumpScreen(tester, state, const JoinScreen(), size: const Size(390, 844));
    await _shot(tester, '09-join-phone');
    expect(find.byKey(const ValueKey<String>('join-code-field')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('join-code-field')));
    await tester.pump();
    final Finder field = find.byType(TextField).first;
    await tester.enterText(field, '12ab34');
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    await tester.pump(const Duration(milliseconds: 200));
    await _shot(tester, '10-join-wide');
    await state.stopDiscovery();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('房主房间：宽屏 + 手机', (WidgetTester tester) async {
    final AppState state = _newState();
    addTearDown(state.dispose);
    state.connection = QsConnectionState.online;
    state.room = const RoomInfo(
      roomId: 'r1',
      code: '482913',
      role: MemberRole.host,
      hostName: '林小满',
      maxOriginalLayer: QsLayer.hd,
    );
    state.hostMaxLayer = QsLayer.hd;
    state.hostScreen = const ScreenInfo(width: 2560, height: 1440, refreshRate: 60);
    state.members = _members();
    state.chat = _chats();
    state.publishing = true;
    state.micOn = true;
    state.systemAudioActive = true;
    state.snapshot = RoomSnapshot(
      roomId: 'r1',
      code: '482913',
      hostId: 'u_me',
      hostName: '林小满',
      maxOriginalLayer: QsLayer.hd,
      members: _members(),
      controllerId: null,
      chatHistory: _chats(),
      layers: const <QsLayer>[QsLayer.hd, QsLayer.sd],
      hostScreen: state.hostScreen,
    );
    await _pumpScreen(tester, state, const HostRoomScreen(), size: const Size(1280, 760));
    await _shot(tester, '11-host-room-wide');
    await _pumpScreen(tester, state, const HostRoomScreen(), size: const Size(390, 844));
    await _shot(tester, '12-host-room-phone');
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('房客房间 + 收起/展开控制面板', (WidgetTester tester) async {
    final AppState state = _newState();
    addTearDown(state.dispose);
    state.connection = QsConnectionState.online;
    state.room = const RoomInfo(
      roomId: 'r1',
      code: '482913',
      role: MemberRole.viewer,
      hostName: '陈一鸣',
      maxOriginalLayer: QsLayer.q,
    );
    state.hostMaxLayer = QsLayer.q;
    state.hostScreen = const ScreenInfo(width: 1920, height: 1080, refreshRate: 60);
    state.members = _members();
    state.chat = _chats();
    state.availableLayers = const <QsLayer>[QsLayer.q, QsLayer.hd, QsLayer.sd];
    state.selectedQuality = QsLayer.auto;
    state.effectiveQuality = QsLayer.hd;
    state.micOn = true;
    state.controllerId = 'u_me';
    state.snapshot = RoomSnapshot(
      roomId: 'r1',
      code: '482913',
      hostId: 'u_host',
      hostName: '陈一鸣',
      maxOriginalLayer: QsLayer.q,
      members: _members(),
      controllerId: 'u_me',
      chatHistory: _chats(),
      layers: const <QsLayer>[QsLayer.q, QsLayer.hd, QsLayer.sd],
      hostScreen: state.hostScreen,
    );
    await _pumpScreen(tester, state, const ViewerRoomScreen(), size: const Size(1280, 760));
    await _shot(tester, '13-viewer-room-wide');

    await tester.tap(find.text('控制'));
    await tester.pump(const Duration(milliseconds: 250));
    await _shot(tester, '14-viewer-control-wide');
    expect(find.textContaining('触控板'), findsOneWidget);

    await _pumpScreen(tester, state, const ViewerRoomScreen(), size: const Size(390, 844));
    await _shot(tester, '15-viewer-room-phone');
    await tester.tap(find.text('控制'));
    await tester.pump(const Duration(milliseconds: 250));
    await _shot(tester, '16-viewer-control-phone');
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('TV 首页截图（直接渲染）', (WidgetTester tester) async {
    final AppState state = _newState();
    addTearDown(state.dispose);
    await _pumpScreen(tester, state, const TvHomeScreen(), size: const Size(1280, 720));
    await _shot(tester, '17-tv-home');
    await state.stopDiscovery();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
  });
}
