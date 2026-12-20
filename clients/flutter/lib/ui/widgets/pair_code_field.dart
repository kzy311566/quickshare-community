import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// 6 位配对码输入：方块样式 + 隐藏的原生输入框（系统数字键盘 / 粘贴均可）。
/// TV 端传 [readOnly] = true，配合 [PinPad] 使用。
class PairCodeField extends StatefulWidget {
  const PairCodeField({
    super.key,
    required this.controller,
    this.focusNode,
    this.autofocus = false,
    this.readOnly = false,
    this.enabled = true,
    this.large = false,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool readOnly;
  final bool enabled;
  final bool large;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<PairCodeField> createState() => _PairCodeFieldState();
}

class _PairCodeFieldState extends State<PairCodeField> {
  late final TextEditingController _controller = widget.controller;
  FocusNode? _ownFocusNode;
  late FocusNode _focusNode;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    if (widget.focusNode != null) {
      _focusNode = widget.focusNode!;
    } else {
      _ownFocusNode = FocusNode(debugLabel: 'PairCodeField');
      _focusNode = _ownFocusNode!;
    }
    _focusNode.addListener(_onFocus);
    _controller.addListener(_onText);
  }

  void _onFocus() {
    if (_focused == _focusNode.hasFocus) return;
    if (mounted) setState(() => _focused = _focusNode.hasFocus);
  }

  void _onText() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocus);
    _controller.removeListener(_onText);
    _ownFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String text = _controller.text;
    final int active = text.length >= 6 ? 5 : text.length;
    final double height = widget.large ? 70 : 60;
    return Semantics(
      label: '6 位配对码',
      textField: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (!widget.readOnly) _focusNode.requestFocus();
        },
        child: SizedBox(
          height: height,
          child: Stack(
            children: <Widget>[
              Row(
                children: <Widget>[
                  for (int i = 0; i < 6; i++) ...<Widget>[
                    Expanded(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        curve: Curves.easeOut,
                        height: height,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: i < text.length ? AppColors.paperBlue : AppColors.paper,
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(
                            color: _focused && i == active
                                ? AppColors.primary
                                : AppColors.line,
                            width: _focused && i == active ? 1.8 : 1,
                          ),
                          boxShadow: _focused && i == active
                              ? <BoxShadow>[
                                  BoxShadow(
                                    color: AppColors.primary.withValues(alpha: 0.16),
                                    blurRadius: 0,
                                    spreadRadius: 3,
                                  ),
                                ]
                              : null,
                        ),
                        child: i < text.length
                            ? Text(
                                text[i],
                                style: const TextStyle(
                                  fontSize: 30,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.ink,
                                  height: 1.0,
                                ),
                              )
                            : (_focused && i == text.length
                                ? Container(
                                    width: 2,
                                    height: 26,
                                    decoration: BoxDecoration(
                                      color: AppColors.primary,
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  )
                                : const SizedBox.shrink()),
                      ),
                    ),
                    if (i != 5) SizedBox(width: widget.large ? 10 : 7),
                  ],
                ],
              ),
              Positioned.fill(
                child: TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  readOnly: widget.readOnly,
                  autofocus: widget.autofocus && !widget.readOnly,
                  enabled: widget.enabled,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  maxLength: 6,
                  onChanged: (String value) {
                    setState(() {});
                    widget.onChanged?.call(value);
                  },
                  onSubmitted: widget.onSubmitted,
                  style: const TextStyle(color: Colors.transparent, fontSize: 22, height: 1.0),
                  cursorColor: Colors.transparent,
                  showCursor: false,
                  enableInteractiveSelection: false,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    counterText: '',
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
