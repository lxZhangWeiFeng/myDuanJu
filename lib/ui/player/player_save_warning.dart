import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/app_design.dart';

class PlayerSaveWarning extends StatelessWidget {
  const PlayerSaveWarning({
    super.key,
    required this.message,
    required this.retry,
    this.compact = false,
  });

  final String message;
  final VoidCallback retry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return Material(
      color: design.playerErrorSurface,
      borderRadius: BorderRadius.circular(CineRadius.radiusSM),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
        child: Row(
          mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
          children: [
            Flexible(
              fit: compact ? FlexFit.loose : FlexFit.tight,
              child: Text(
                message,
                style: design.body.copyWith(color: Colors.white),
              ),
            ),
            TextButton(onPressed: retry, child: Text(tr('重试保存'))),
          ],
        ),
      ),
    );
  }
}
