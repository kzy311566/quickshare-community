import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../theme.dart';

/// 聊天区：消息列表 + 输入框 + 聊天/弹幕切换。
class ChatPanel extends StatefulWidget {
  const ChatPanel({
    super.key,
    required this.messages,
    required this.onSend,
    this.myUserId = '',
    this.danmaku = false,
  });

  final List<ChatMessage> messages;
  final void Function(String text, {required bool danmaku}) onSend;
  final String myUserId;
  final bool danmaku;

  @override
  State<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<ChatPanel> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _inputFocus = FocusNode();
  bool _danmaku = false;

  @override
  void initState() {
    super.initState();
    _danmaku = widget.danmaku;
  }

  @override
  void didUpdateWidget(covariant ChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.messages.length != oldWidget.messages.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _submit() {
    final String text = _controller.text.trim();
    if (text.isEmpty) return;
    widget.onSend(text, danmaku: _danmaku);
    _controller.clear();
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Expanded(
          child: widget.messages.isEmpty
              ? const _EmptyChat()
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.only(top: 6, bottom: 10),
                  itemCount: widget.messages.length,
                  itemBuilder: (BuildContext context, int index) {
                    return _ChatRow(
                      message: widget.messages[index],
                      mine: widget.messages[index].userId == widget.myUserId,
                    );
                  },
                ),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
          decoration: BoxDecoration(
            color: AppColors.paperHi,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              _ModeToggle(
                danmaku: _danmaku,
                onTap: () => setState(() => _danmaku = !_danmaku),
              ),
              Expanded(
                child: TextField(
                  controller: _controller,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 3,
                  maxLength: 200,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submit(),
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    hintText: _danmaku ? '发一条弹幕，让它飘过画面…' : '说点什么…',
                    counterText: '',
                    filled: false,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Semantics(
                button: true,
                label: '发送',
                child: Material(
                  color: AppColors.primary,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: _submit,
                    child: const SizedBox(
                      width: 40,
                      height: 40,
                      child: Icon(Icons.send_rounded, size: 18, color: Colors.white),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 56,
            height: 56,
            decoration: const BoxDecoration(color: AppColors.primarySoft, shape: BoxShape.circle),
            child: const Icon(Icons.forum_outlined, color: AppColors.primary, size: 26),
          ),
          const SizedBox(height: 12),
          const Text('还没有人说话', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            '发一条消息，或切到「弹幕」让它飘过画面。',
            style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
          ),
        ],
      ),
    );
  }
}

class _ModeToggle extends StatelessWidget {
  const _ModeToggle({required this.danmaku, required this.onTap});

  final bool danmaku;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color fg = danmaku ? AppColors.accent : AppColors.inkSoft;
    return Material(
      color: danmaku ? AppColors.accentSoft : AppColors.paper,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: danmaku ? AppColors.accent.withValues(alpha: 0.35) : AppColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                danmaku ? Icons.subtitles_rounded : Icons.chat_bubble_outline_rounded,
                size: 15,
                color: fg,
              ),
              const SizedBox(width: 3),
              Text(
                danmaku ? '弹幕' : '聊天',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatRow extends StatelessWidget {
  const _ChatRow({required this.message, required this.mine});

  final ChatMessage message;
  final bool mine;

  static const List<Color> _avatarColors = <Color>[
    Color(0xFF2F6DE4),
    Color(0xFF2FA66A),
    Color(0xFFE77D38),
    Color(0xFF8A63D2),
    Color(0xFFD9538B),
    Color(0xFF0891B2),
  ];

  @override
  Widget build(BuildContext context) {
    final Color accent = _avatarColors[message.userId.hashCode.abs() % _avatarColors.length];
    final String initial =
        message.username.isEmpty ? '?' : String.fromCharCode(message.username.runes.first);
    final DateTime? time = message.ts > 0
        ? DateTime.fromMillisecondsSinceEpoch(message.ts)
        : null;
    final String clock = time == null
        ? ''
        : '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.13),
              shape: BoxShape.circle,
            ),
            child: Text(
              initial,
              style: TextStyle(color: accent, fontWeight: FontWeight.w800, fontSize: 13),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        message.username,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: mine ? AppColors.primary : AppColors.ink,
                        ),
                      ),
                    ),
                    if (mine)
                      const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: Text('我', style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint)),
                      ),
                    if (message.isDanmaku)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: AppColors.accentSoft,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            '弹幕',
                            style: TextStyle(fontSize: 9.5, color: AppColors.accent, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    const Spacer(),
                    if (clock.isNotEmpty)
                      Text(clock, style: const TextStyle(fontSize: 10.5, color: AppColors.inkFaint)),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  message.text,
                  style: const TextStyle(fontSize: 13.5, height: 1.45, color: AppColors.ink),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
