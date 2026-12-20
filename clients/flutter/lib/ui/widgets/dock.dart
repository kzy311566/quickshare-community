import 'package:flutter/material.dart';

import '../theme.dart';

class DockItem {
  const DockItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.danger = false,
    this.autofocus = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final bool danger;
  final bool autofocus;
}

/// 悬浮胶囊 Dock（房间页底部操作栏）：选中的功能有淡蓝底与主色图标。
class Dock extends StatelessWidget {
  const Dock({super.key, required this.items});

  final List<DockItem> items;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.paper.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.line),
        boxShadow: const <BoxShadow>[
          BoxShadow(color: Color(0x1F24354E), blurRadius: 26, offset: Offset(0, 12)),
          BoxShadow(color: Color(0x0D24354E), blurRadius: 4, offset: Offset(0, 1)),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final DockItem item in items) _DockButton(item: item),
        ],
      ),
    );
  }
}

class _DockButton extends StatefulWidget {
  const _DockButton({required this.item});

  final DockItem item;

  @override
  State<_DockButton> createState() => _DockButtonState();
}

class _DockButtonState extends State<_DockButton> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'DockButton');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocus);
  }

  void _onFocus() {
    if (_focused == _focusNode.hasFocus) return;
    setState(() => _focused = _focusNode.hasFocus);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocus);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final DockItem item = widget.item;
    final Color color = item.danger
        ? AppColors.danger
        : (item.active ? AppColors.primary : AppColors.inkSoft);
    final Color bg = item.active
        ? AppColors.primarySoft
        : (_focused ? AppColors.paperHi : Colors.transparent);
    return Semantics(
      button: true,
      selected: item.active,
      label: item.label,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: _focused ? AppColors.primary : Colors.transparent,
            width: 1.4,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            focusNode: _focusNode,
            autofocus: item.autofocus,
            onTap: item.onTap,
            borderRadius: BorderRadius.circular(999),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(item.icon, size: 21, color: color),
                  const SizedBox(height: 2),
                  Text(
                    item.label,
                    style: TextStyle(fontSize: 10.5, color: color, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
