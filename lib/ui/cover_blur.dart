import 'package:flutter/widgets.dart';

import '../models.dart';

enum CoverBlur { off, adult, all }

class CoverBlurScope extends InheritedNotifier<ValueNotifier<CoverBlur>> {
  const CoverBlurScope({
    super.key,
    required ValueNotifier<CoverBlur> mode,
    required this.enabled,
    required this.everywhere,
    required super.child,
  }) : super(notifier: mode);
  CoverBlur get mode => notifier!.value;
  final bool enabled;
  final bool everywhere;
  void onToggle() =>
      notifier!.value = mode == CoverBlur.off ? CoverBlur.all : CoverBlur.off;

  static CoverBlurScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CoverBlurScope>();

  bool blurs(Drama drama, {required bool explore}) =>
      enabled &&
      (explore || everywhere) &&
      switch (mode) {
        CoverBlur.off => false,
        CoverBlur.adult => SourceSite.isAdult(drama.source),
        CoverBlur.all => true,
      };

  @override
  bool updateShouldNotify(covariant CoverBlurScope oldWidget) =>
      super.updateShouldNotify(oldWidget) ||
      enabled != oldWidget.enabled ||
      everywhere != oldWidget.everywhere;
}
