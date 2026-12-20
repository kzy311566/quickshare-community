import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import 'chat_panel.dart';
import 'member_sheet.dart';

class DesktopRoom extends StatefulWidget {
  const DesktopRoom({super.key, required this.stage, required this.tools, required this.leave});
  final Widget stage;
  final List<Widget> tools;
  final VoidCallback leave;

  @override
  State<DesktopRoom> createState() => _DesktopRoomState();
}

class _DesktopRoomState extends State<DesktopRoom> {
  bool focused = false;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final title = s.isHost ? '我的房间' : '${s.room?.hostName ?? ''}的房间';
    return Material(
      color: AppColors.paper,
      child: Row(children: [
        Offstage(offstage: focused, child: SizedBox(width: 212,
          child: Material(color: AppColors.wall, child: Column(children: [
            const ListTile(leading: Icon(Icons.connected_tv_rounded), title: Text('快享')),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.people_outline),
              title: Text('成员  ${s.members.length}'),
              trailing: const Icon(Icons.tune, size: 18),
              onTap: () => showMemberSheet(context, s),
            ),
            Expanded(child: ListView.builder(
              itemCount: s.members.length,
              itemBuilder: (_, i) {
                final m = s.members[i];
                final mine = m.userId == s.userId;
                return ListTile(
                  dense: true,
                  selected: mine,
                  selectedTileColor: AppColors.primarySoft,
                  leading: Icon(m.role == MemberRole.host ? Icons.workspace_premium : Icons.person,
                    color: [AppColors.accent, AppColors.mint, AppColors.primary, const Color(0xffbb5794)][m.userId.hashCode % 4]),
                  title: Text(m.username, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Icon(m.micOn && !m.muted ? Icons.mic_none : Icons.mic_off_outlined, size: 16),
                  onTap: () => showMemberSheet(context, s),
                );
              },
            )),
            const Divider(),
            ListTile(
              title: Text(s.username, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                tooltip: s.micOn ? '关闭麦克风' : '打开麦克风',
                onPressed: () => s.setMic(!s.micOn),
                icon: Icon(s.micOn ? Icons.mic : Icons.mic_off_outlined),
              ),
            ),
            Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger, minimumSize: const Size.fromHeight(40)),
                onPressed: widget.leave, icon: const Icon(Icons.logout, size: 18),
                label: Text(s.isHost ? '结束共享' : '离开房间'),
              )),
          ])),
        )),
        Expanded(child: Column(children: [
          SizedBox(height: 56, child: Row(children: [
            const SizedBox(width: 16),
            Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium)),
            ...widget.tools,
            IconButton(
              tooltip: focused ? '显示侧栏' : '隐藏侧栏',
              icon: Icon(focused ? Icons.fullscreen_exit : Icons.fullscreen),
              onPressed: () => setState(() => focused = !focused),
            ),
            const SizedBox(width: 8),
          ])),
          const Divider(),
          Expanded(child: Padding(padding: EdgeInsets.all(focused ? 0 : 12), child: widget.stage)),
        ])),
        Offstage(offstage: focused, child: Container(
          width: 292,
          decoration: const BoxDecoration(border: Border(left: BorderSide(color: AppColors.line))),
          child: Material(color: AppColors.paperHi, child: Column(children: [
            const ListTile(leading: Icon(Icons.chat_bubble_outline, size: 20), title: Text('房间聊天')),
            const Divider(),
            Expanded(child: Padding(padding: const EdgeInsets.all(10), child: ChatPanel(
              messages: s.chat, myUserId: s.userId,
              onSend: (text, {required danmaku}) => s.sendChat(text, kind: danmaku ? ChatKind.danmaku : ChatKind.chat),
            ))),
          ])),
        )),
      ]),
    );
  }
}
