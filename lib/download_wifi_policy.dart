import 'app_device.dart';
import 'download_collections.dart';
import 'models.dart';

class DownloadWifiPolicy {
  DownloadWifiPolicy({this.networkType = AppDevice.networkType, this.mobile});

  final Future<String> Function() networkType;
  final bool? mobile;
  final _paused = <String>{};
  bool blocked = false;
  bool get hasPausedJobs => _paused.isNotEmpty;

  Future<bool> update({
    required bool wifiOnly,
    required List<DownloadJob> jobs,
    required Future<DownloadBatchResult> Function(String, List<String>) control,
    bool Function()? current,
  }) async {
    final block = await AppDevice.downloadNetworkBlocked(
      wifiOnly,
      mobile: mobile,
      read: networkType,
    );
    if (current?.call() == false) return false;
    blocked = block;
    _paused.retainAll({
      for (final job in jobs)
        if (job.state == 'paused') job.id,
    });
    final ids = blocked
        ? [
            for (final job in jobs)
              if (job.active) job.id,
          ]
        : _paused.toList();
    if (ids.isEmpty) return false;
    final result = await control(blocked ? 'pause' : 'resume', ids);
    if (blocked) {
      _paused.addAll(result.completed);
    } else {
      _paused.removeAll(result.completed);
      _paused.removeAll(result.failures.keys);
    }
    return true;
  }
}
