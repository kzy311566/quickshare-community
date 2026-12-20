import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import 'app_sheet.dart';

/// 成员列表 bottom sheet（房主可见禁言/授权控制/移出成员）。
void showMemberSheet(BuildContext context, AppState state) {
  showAppSheet<void>(
    context: context,
    builder: (BuildContext sheetContext) => ChangeNotifierProvider<AppState>.value(
      value: state,
      child: const _MemberSheetBody(),
    ),
  );
}

class _MemberSheetBody extends StatelessWidget {
  const _MemberSheetBody();

  Future<void> _confirmKick(BuildContext context, AppState state, Member member) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('移出成员？'),
        content: Text('「${member.username}」将立即离开房间，需要重新输入配对码才能再加入。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (confirmed == true) await state.kick(member.userId);
  }

  @override
  Widget build(BuildContext context) {
    final AppState state = context.watch<AppState>();
    final List<Member> members = state.members;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SheetTitle(
          title: '成员（${members.length}）',
          subtitle: state.isHost ? '房主可禁言、授权控制或移出成员' : '房间内的所有成员',
        ),
        const SizedBox(height: 10),
        Flexible(
          child: ListView.separated(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            itemCount: members.length,
            separatorBuilder: (BuildContext context, int index) =>
                const Divider(height: 1, color: AppColors.lineSoft),
            itemBuilder: (BuildContext context, int index) {
              final Member member = members[index];
              return _MemberTile(
                member: member,
                isMe: member.userId == state.userId,
                canManage: state.isHost && member.userId != state.userId,
                isController: state.controllerId == member.userId,
                onKick: () => _confirmKick(context, state, member),
                onMute: () => state.muteMember(member.userId, !member.muted),
                onGrant: () => state.grantControl(
                  state.controllerId == member.userId ? null : member.userId,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.member,
    required this.isMe,
    required this.canManage,
    required this.isController,
    required this.onKick,
    required this.onMute,
    required this.onGrant,
  });

  final Member member;
  final bool isMe;
  final bool canManage;
  final bool isController;
  final VoidCallback onKick;
  final VoidCallback onMute;
  final VoidCallback onGrant;

  @override
  Widget build(BuildContext context) {
    final Color avatarColor = member.isHost ? AppColors.primary : AppColors.mint;
    final String initial = member.username.isEmpty
        ? '?'
        : String.fromCharCode(member.username.runes.first);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: <Widget>[
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: avatarColor.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: member.isHost
                ? Icon(Icons.wifi_tethering_rounded, color: avatarColor, size: 19)
                : Text(
                    initial,
                    style: TextStyle(color: avatarColor, fontWeight: FontWeight.w800, fontSize: 15),
                  ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        member.username,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                      ),
                    ),
                    if (isMe)
                      const Padding(
                        padding: EdgeInsets.only(left: 5),
                        child: Text('我', style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint)),
                      ),
                    if (member.isHost)
                      const Padding(
                        padding: EdgeInsets.only(left: 6),
                        child: _MiniTag(label: '房主', color: AppColors.primary),
                      ),
                    if (isController)
                      const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: _MiniTag(label: '控制中', color: AppColors.accent),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: <Widget>[
                    Icon(
                      member.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                      size: 13,
                      color: member.micOn ? AppColors.mint : AppColors.inkFaint,
                    ),
                    const SizedBox(width: 3),
                    Flexible(
                      child: Text(
                        '${member.micOn ? '麦克风开' : '麦克风关'}${member.muted ? ' · 已禁言' : ''}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (canManage)
            PopupMenuButton<String>(
              tooltip: '管理成员',
              icon: const Icon(Icons.more_horiz_rounded, color: AppColors.inkSoft),
              onSelected: (String value) {
                switch (value) {
                  case 'kick':
                    onKick();
                    break;
                  case 'mute':
                    onMute();
                    break;
                  case 'grant':
                    onGrant();
                    break;
                }
              },
              itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                PopupMenuItem<String>(
                  value: 'mute',
                  child: _MenuRow(
                    icon: member.muted ? Icons.mic_rounded : Icons.mic_off_rounded,
                    label: member.muted ? '解除禁言' : '禁言',
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'grant',
                  child: _MenuRow(
                    icon: isController ? Icons.back_hand_rounded : Icons.touch_app_rounded,
                    label: isController ? '收回控制权' : '授予控制权',
                  ),
                ),
                const PopupMenuDivider(height: 8),
                const PopupMenuItem<String>(
                  value: 'kick',
                  child: _MenuRow(
                    icon: Icons.person_remove_rounded,
                    label: '移出房间',
                    color: AppColors.danger,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 9.5, height: 1.25, color: color, fontWeight: FontWeight.w700),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final Color c = color ?? AppColors.ink;
    return Row(
      children: <Widget>[
        Icon(icon, size: 18, color: color ?? AppColors.inkSoft),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(color: c, fontSize: 14)),
      ],
    );
  }
}
