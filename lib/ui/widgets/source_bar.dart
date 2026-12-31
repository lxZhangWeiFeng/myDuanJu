import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../search_clipboard.dart';
import '../components/cine_browse.dart';
import '../theme/app_design.dart';
import 'bar_button.dart';

class SourceBar extends StatelessWidget {
  const SourceBar({
    super.key,
    required this.source,
    required this.onSwitchSource,
    required this.onOpenSearch,
    required this.televisionLeading,
  });
  final String source;
  final void Function(BuildContext anchor) onSwitchSource;
  final VoidCallback onOpenSearch;
  final Widget televisionLeading;

  @override
  Widget build(BuildContext context) {
    final hint = tr('在 {0} 中搜索', [source]);
    final switcher = Builder(
      builder: (anchor) => BarButton(
        icon: Icons.public_rounded,
        tooltip: tr('切换站源'),
        onPressed: () => onSwitchSource(anchor),
      ),
    );
    final search = BarButton(
      icon: Icons.search_rounded,
      tooltip: hint,
      onPressed: onOpenSearch,
    );
    return SizedBox(
      height: 48,
      child: Row(
        spacing: 10,
        children: [
          televisionLeading,
          const Spacer(),
          Text(
            source,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          switcher,
          search,
        ],
      ),
    );
  }
}

class RecentSearchField extends StatefulWidget {
  const RecentSearchField({
    super.key,
    required this.width,
    required this.hint,
    required this.controller,
    required this.recent,
    required this.onSubmitted,
    required this.onForget,
  });
  final double width;
  final String hint;
  final TextEditingController controller;
  final List<String> recent;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String> onForget;

  @override
  State<RecentSearchField> createState() => _RecentSearchFieldState();
}

class _RecentSearchFieldState extends State<RecentSearchField> {
  final _focus = FocusNode();
  final _overlay = OverlayPortalController()..show();
  final _link = LayerLink();
  var _active = false;
  bool _readingClipboard = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _pick(String query) {
    _focus.unfocus();
    widget.onSubmitted(query);
  }

  Future<void> _paste() async {
    if (_readingClipboard) return;
    _readingClipboard = true;
    final controller = widget.controller;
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
        controller != widget.controller ||
        controller.text.isNotEmpty ||
        !_focus.canRequestFocus ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final text = normalizeClipboardSearchText(data?.text);
    if (text.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(failed ? tr('无法读取剪贴板') : tr('剪贴板为空'))),
        );
      return;
    }
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _focus.requestFocus();
  }

  Widget _options(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      if (!_active ||
          widget.controller.text.isNotEmpty ||
          widget.recent.isEmpty) {
        return const SizedBox.shrink();
      }
      final direction = Directionality.of(context);
      final design = AppDesign.of(context);
      final start = AlignmentDirectional.topStart.resolve(direction);
      return CompositedTransformFollower(
        link: _link,
        showWhenUnlinked: false,
        targetAnchor: AlignmentDirectional.bottomStart.resolve(direction),
        followerAnchor: start,
        offset: const Offset(0, 4),
        child: Align(
          alignment: start,
          child: TextFieldTapRegion(
            child: SizedBox(
              width: widget.width,
              child: Material(
                elevation: 3,
                color: design.surfaceCard,
                surfaceTintColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(CineRadius.radiusControl),
                  side: BorderSide(color: design.hairline),
                ),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 360),
                  child: ListView(
                    primary: false,
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    children: [
                      for (final query in widget.recent)
                        GestureDetector(
                          onSecondaryTap: () => widget.onForget(query),
                          child: ListTile(
                            dense: true,
                            leading: const Icon(
                              Icons.history_rounded,
                              size: CineIconSize.md,
                            ),
                            title: Text(
                              query,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => _pick(query),
                            onLongPress: () => widget.onForget(query),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (value) => setState(() => _active = value),
    child: CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _overlay,
        overlayChildBuilder: _options,
        child: TextFieldTapRegion(
          onTapOutside: (_) {
            if (_active) FocusManager.instance.primaryFocus?.unfocus();
          },
          child: SizedBox(
            width: widget.width,
            child: CineSearchInput(
              hint: widget.hint,
              controller: widget.controller,
              focusNode: _focus,
              onPaste: _paste,
              onChanged: (_) {},
              onSubmitted: _pick,
            ),
          ),
        ),
      ),
    ),
  );
}
