import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../follow_actions.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../theme/motion.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

Future<void> toggleFollow(
  BuildContext context,
  LocalStore store,
  Drama drama,
) => quickFollow(context, store, drama, notifyOnAdd: false);

Future<void> quickFollow(
  BuildContext context,
  LocalStore store,
  Drama drama, {
  bool notifyOnAdd = true,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final epoch = store.profileEpoch;
  bool allowed() =>
      !store.locked &&
      store.profileEpoch == epoch &&
      store.allowsSource(drama.source);
  if (!allowed()) return;
  FollowChange? result;
  try {
    result = await changeFollow(store, drama);
  } catch (failure) {
    if (allowed() && messenger?.mounted == true) {
      messenger!.showSnackBar(SnackBar(content: Text('$failure')));
    }
    return;
  }
  final change = result;
  if (change == null || !allowed()) return;
  unawaited(HapticFeedback.selectionClick());
  final followed = change.wasFollowing;
  if (messenger == null || !messenger.mounted || (!followed && !notifyOnAdd)) {
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        persist: false,
        content: Text(
          followed
              ? tr('已取消追剧「{0}」', [drama.title])
              : tr('已追剧「{0}」', [drama.title]),
        ),
        action: SnackBarAction(
          label: tr('撤销'),
          onPressed: () async {
            if (!allowed()) return;
            try {
              await change.undo();
            } catch (failure) {
              if (allowed() && messenger.mounted) {
                messenger.showSnackBar(SnackBar(content: Text('$failure')));
              }
            }
          },
        ),
      ),
    );
}

class FollowPill extends StatelessWidget {
  const FollowPill({
    super.key,
    required this.store,
    required this.drama,
    this.height = 40,
    this.radius,
    this.onToggled,
    this.focusNode,
  });
  final LocalStore store;
  final Drama drama;
  final double height;
  final double? radius;
  final VoidCallback? onToggled;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      store.followListenable,
      store.sessionListenable,
      store.sourceListenable,
    ]),
    builder: (context, _) {
      final followed = store.isFavorite(drama.id);
      final corner = radius ?? height / 2;
      return FocusRing(
        radius: corner,
        child: FilledButton.tonalIcon(
          key: const ValueKey('follow-toggle'),
          focusNode: focusNode,
          onPressed: () {
            toggleFollow(context, store, drama);
            onToggled?.call();
          },
          style: FilledButton.styleFrom(
            minimumSize: Size(0, height),
            padding: EdgeInsets.fromLTRB(height / 4, 0, height * 0.35, 0),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(corner),
            ),
            iconSize: height * 0.45,
            textStyle: TextStyle(
              fontSize: height >= 44 ? 15 : 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          icon: ToggleIconSwitcher(
            child: Icon(
              followed ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
              key: ValueKey(followed),
            ),
          ),
          label: Stack(
            alignment: Alignment.center,
            children: [
              Visibility(
                visible: false,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Text(tr('已追剧')),
              ),
              FadeSwitcher(
                duration: Motion.short,
                child: Text(
                  followed ? tr('已追剧') : tr('追剧'),
                  key: ValueKey(followed),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class FollowIcon extends StatelessWidget {
  const FollowIcon({
    super.key,
    required this.store,
    required this.drama,
    required this.color,
    required this.activeColor,
    this.size = 24,
    this.extent = 48,
  });
  final LocalStore store;
  final Drama drama;
  final Color color;
  final Color activeColor;
  final double size;
  final double extent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      store.followListenable,
      store.sessionListenable,
      store.sourceListenable,
    ]),
    builder: (context, _) {
      final followed = store.isFavorite(drama.id);
      return Semantics(
        label: followed ? tr('已追剧，轻点取消') : tr('追剧'),
        button: true,
        toggled: followed,
        onTap: () => toggleFollow(context, store, drama),
        excludeSemantics: true,
        child: IconButton(
          key: const ValueKey('follow-toggle'),
          onPressed: () => toggleFollow(context, store, drama),
          style: IconButton.styleFrom(fixedSize: Size.square(extent)),
          icon: ToggleIconSwitcher(
            child: Icon(
              followed ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
              key: ValueKey(followed),
              size: size,
              color: followed ? activeColor : color,
            ),
          ),
        ),
      );
    },
  );
}
