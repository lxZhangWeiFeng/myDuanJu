import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../background_playback.dart';
import '../cast_session.dart';
import '../core_bridge.dart';
import '../webdav_sync.dart';
import 'theme/app_breakpoints.dart';

enum FormFactor { phone, pad, window, television }

const televisionInset = 58.0;

bool get desktopPlatform => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => true,
  _ => false,
};

class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.repository,
    this.webDavSync,
    this.backgroundPlayback,
    this.castSession,
    this.darkTheme,
    this.formFactor,
    this.systemColorAvailable = false,
    this.version = '',
    this.compatibleRendering = false,
    this.lowPower = false,
    required super.child,
  });
  final AppRepository repository;
  final WebDavSyncController? webDavSync;
  final BackgroundPlaybackController? backgroundPlayback;
  final CastSessionController? castSession;
  final ThemeData? darkTheme;
  final FormFactor? formFactor;
  final bool systemColorAvailable;
  final String version;
  final bool compatibleRendering;
  final bool lowPower;

  bool get television => formFactor == FormFactor.television;

  static AppScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>();

  static AppScope of(BuildContext context) => maybeOf(context)!;

  static bool isMobilePhone(BuildContext context) =>
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) &&
      formFactorOf(context) == FormFactor.phone;

  static FormFactor formFactorOf(BuildContext context) {
    if (maybeOf(context)?.formFactor case final form?) return form;
    final size = MediaQuery.sizeOf(context);
    if (desktopPlatform) {
      return AppBreakpoints.isCompact(size.width)
          ? FormFactor.phone
          : FormFactor.window;
    }
    return AppBreakpoints.isCompact(size.shortestSide)
        ? FormFactor.phone
        : FormFactor.pad;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      repository != oldWidget.repository ||
      webDavSync != oldWidget.webDavSync ||
      backgroundPlayback != oldWidget.backgroundPlayback ||
      castSession != oldWidget.castSession ||
      darkTheme != oldWidget.darkTheme ||
      formFactor != oldWidget.formFactor ||
      systemColorAvailable != oldWidget.systemColorAvailable ||
      version != oldWidget.version ||
      compatibleRendering != oldWidget.compatibleRendering ||
      lowPower != oldWidget.lowPower;
}
