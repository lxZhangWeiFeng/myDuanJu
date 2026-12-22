import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../native_text_input.dart';
import '../../search_clipboard.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'focus_ring.dart';
import 'letter_keyboard.dart';

void clearSearchInput(
  BuildContext context,
  TextEditingController controller,
  FocusNode? focus,
  ValueChanged<String>? onChanged,
) {
  if (controller.text.isEmpty || ModalRoute.isCurrentOf(context) == false) {
    return;
  }
  if (focus?.context case final field? when field.mounted) {
    field.findAncestorStateOfType<EditableTextState>()?.hideToolbar();
  }
  controller.clear();
  onChanged?.call('');
  if (focus == null) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted ||
        ModalRoute.isCurrentOf(context) == false ||
        focus.context == null ||
        !focus.canRequestFocus ||
        controller.text.isNotEmpty) {
      return;
    }
    focus.requestFocus();
  });
}

class SearchField extends StatefulWidget {
  const SearchField({
    super.key,
    required this.hint,
    required this.onSubmitted,
    this.controller,
    this.focusNode,
    this.onChanged,
    this.autofocus = false,
    this.height,
    this.letterKeyboard = false,
    this.matches,
  });
  final String hint;
  final ValueChanged<String> onSubmitted;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final double? height;
  final bool letterKeyboard;
  final TitleMatches? matches;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  final _ownController = TextEditingController();
  final _ownFocus = FocusNode();
  bool _readingClipboard = false;

  TextEditingController get _controller => widget.controller ?? _ownController;
  FocusNode get _focus => widget.focusNode ?? _ownFocus;

  @override
  void dispose() {
    _ownController.dispose();
    _ownFocus.dispose();
    super.dispose();
  }

  void _setText(TextEditingController controller, String text) {
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _focus.requestFocus();
    widget.onChanged?.call(text);
  }

  void _clipboardNotice(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
          content: Text(message),
        ),
      );
  }

  Future<void> _paste() async {
    if (_readingClipboard) return;
    _readingClipboard = true;
    final controller = _controller;
    ClipboardData? data;
    var failed = false;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } catch (_) {
      failed = true;
    } finally {
      _readingClipboard = false;
    }
    if (!mounted ||
        !identical(controller, _controller) ||
        controller.text.isNotEmpty ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final text = normalizeClipboardSearchText(data?.text);
    if (text.isEmpty) {
      _clipboardNotice(failed ? tr('无法读取剪贴板') : tr('剪贴板为空'));
      return;
    }
    unawaited(HapticFeedback.selectionClick());
    _setText(controller, text);
  }

  InputDecoration _decoration(
    ColorScheme colors,
    double height, {
    Widget? action,
  }) {
    final radius = BorderRadius.circular(height / 2);
    return InputDecoration(
      hintText: widget.hint,
      isDense: true,
      filled: true,
      fillColor: colors.surfaceContainerHigh,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      prefixIconConstraints: BoxConstraints.tightFor(width: 44, height: height),
      prefixIcon: Icon(
        Icons.search_rounded,
        size: 20,
        color: colors.onSurfaceVariant,
      ),
      suffixIconConstraints: BoxConstraints.tightFor(
        width: height,
        height: height,
      ),
      suffixIcon: action,
      border: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
    );
  }

  Widget _action(double height) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final hasText = _controller.text.isNotEmpty;
      return FocusRing(
        radius: height / 2,
        offset: -3,
        child: IconButton(
          style: IconButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: Size.square(height),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.standard,
          ),
          tooltip: hasText ? tr('清空') : tr('粘贴'),
          onPressed: hasText
              ? () {
                  unawaited(HapticFeedback.selectionClick());
                  clearSearchInput(
                    context,
                    _controller,
                    _focus,
                    widget.onChanged,
                  );
                }
              : () => unawaited(_paste()),
          icon: AnimatedSwitcher(
            duration: Motion.of(context, Motion.short),
            child: Icon(
              hasText ? Icons.cancel_rounded : Icons.content_paste_rounded,
              key: ValueKey(hasText),
              size: 18,
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final height =
        widget.height ?? (desktopPlatform || television ? 40.0 : 48.0);
    final action = _action(height);
    return SizedBox(
      height: height,
      child:
          television &&
              (widget.letterKeyboard ||
                  defaultTargetPlatform == TargetPlatform.android)
          ? _TelevisionSearchField(
              decoration: _decoration(colors, height),
              controller: _controller,
              focusNode: _focus,
              autofocus: widget.autofocus,
              onSubmitted: widget.onSubmitted,
              onChanged: widget.onChanged,
              letters: widget.letterKeyboard,
              matches: widget.matches,
              action: action,
            )
          : TextField(
              controller: _controller,
              focusNode: _focus,
              autofocus: widget.autofocus,
              onChanged: widget.onChanged,
              onSubmitted: widget.onSubmitted,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              enableInteractiveSelection: true,
              contextMenuBuilder: (context, state) =>
                  AdaptiveTextSelectionToolbar.editableText(
                    editableTextState: state,
                  ),
              style: TextStyle(
                fontSize: desktopPlatform || television ? 14 : 15,
              ),
              decoration: _decoration(colors, height, action: action),
            ),
    );
  }
}

class _TelevisionSearchField extends StatefulWidget {
  const _TelevisionSearchField({
    required this.decoration,
    required this.controller,
    required this.focusNode,
    required this.autofocus,
    required this.onSubmitted,
    required this.onChanged,
    required this.letters,
    required this.matches,
    required this.action,
  });
  final InputDecoration decoration;
  final TextEditingController controller;
  final FocusNode focusNode;
  final Widget action;
  final bool autofocus;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String>? onChanged;
  final bool letters;
  final TitleMatches? matches;

  @override
  State<_TelevisionSearchField> createState() => _TelevisionSearchFieldState();
}

class _TelevisionSearchFieldState extends State<_TelevisionSearchField> {
  var _editing = false;

  TextEditingController get _controller => widget.controller;
  FocusNode get _focus => widget.focusNode;

  @override
  void dispose() {
    if (_editing) NativeTextInput.stop();
    super.dispose();
  }

  Future<void> _open() async {
    if (_editing) return;
    if (!widget.letters) {
      _edit();
      return;
    }
    final text = await showLetterKeyboard(
      context,
      text: _controller.text,
      matches: widget.matches,
    );
    if (text == null || !mounted) return;
    _controller.text = text;
    widget.onSubmitted(text);
  }

  void _edit() {
    setState(() => _editing = true);
    NativeTextInput.start(
      _controller.text,
      onChanged: (text) {
        if (!mounted) return;
        _controller.text = text;
        widget.onChanged?.call(text);
      },
      onDone: (text, submit) {
        if (!mounted) return;
        setState(() => _editing = false);
        _controller.text = text;
        if (submit) widget.onSubmitted(text);
      },
    );
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: _input()),
      Visibility(
        visible: !_editing,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: widget.action,
      ),
    ],
  );

  Widget _input() => ListenableBuilder(
    listenable: Listenable.merge([_controller, _focus]),
    builder: (context, _) => InkWell(
      focusNode: _focus,
      autofocus: widget.autofocus,
      focusColor: Colors.transparent,
      customBorder: const StadiumBorder(),
      onTap: _open,
      child: InputDecorator(
        decoration: widget.decoration,
        isFocused: _focus.hasFocus,
        isEmpty: _controller.text.isEmpty,
        textAlignVertical: TextAlignVertical.center,
        child: Text.rich(
          TextSpan(
            text: _controller.text,
            children: [
              if (_editing)
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Container(
                    width: 2,
                    height: 16,
                    margin: const EdgeInsets.only(left: 1),
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14),
        ),
      ),
    ),
  );
}
