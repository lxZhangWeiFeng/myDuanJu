import 'playback_preferences.dart';

class SkipLearning {
  (String, int)? _intro;
  (String, int)? _outro;
  SkipRule suggestion = const SkipRule();

  bool record({
    required String episode,
    required Duration from,
    required Duration to,
    required Duration duration,
    required SkipRule rule,
  }) {
    if (duration.inSeconds < 30 ||
        from.isNegative ||
        to > duration ||
        (to - from).inMilliseconds < 5000) {
      return false;
    }
    final intro = from.inSeconds <= 6 && to < duration ~/ 2;
    if (!intro && (duration - to).inMilliseconds > 1500) return false;
    if ((intro ? rule.introSeconds : rule.outroSeconds) != 0) return false;
    final seconds = ((intro ? to : duration - from).inMilliseconds / 1000)
        .round();
    if (seconds > 120 || seconds * 4 > duration.inSeconds) return false;
    final previous = intro ? _intro : _outro;
    if (intro) {
      _intro = (episode, seconds);
    } else {
      _outro = (episode, seconds);
    }
    if (previous == null ||
        previous.$1 == episode ||
        (previous.$2 - seconds).abs() > 2) {
      return false;
    }
    final value = seconds < previous.$2 ? seconds : previous.$2;
    if ((intro ? suggestion.introSeconds : suggestion.outroSeconds) == value) {
      return false;
    }
    suggestion = SkipRule(
      introSeconds: intro ? value : suggestion.introSeconds,
      outroSeconds: intro ? suggestion.outroSeconds : value,
    );
    return true;
  }
}
