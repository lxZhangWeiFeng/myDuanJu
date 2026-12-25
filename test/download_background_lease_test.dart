import 'package:duanju_app/download_background_lease.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lease releases after work becomes idle', () async {
    var work = true;
    var begins = 0, ends = 0;
    final lease = DownloadBackgroundLease(
      begin: () async {
        begins++;
        return true;
      },
      end: () async {
        ends++;
      },
      hasWork: () async => work,
      pause: () async {},
      cancelMedia: () async {},
      pollInterval: const Duration(milliseconds: 5),
      idlePollLimit: 1,
    );
    expect(await lease.start(), isTrue);
    expect(await lease.start(), isTrue);
    work = false;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(begins, 1);
    expect(ends, 1);
    expect(lease.held, isFalse);
    await lease.dispose();
  });

  test(
    'expiration pauses work, cancels media and releases the lease',
    () async {
      final calls = <String>[];
      final lease = DownloadBackgroundLease(
        begin: () async => true,
        end: () async {
          calls.add('end');
        },
        hasWork: () async => true,
        pause: () async {
          calls.add('pause');
        },
        cancelMedia: () async {
          calls.add('cancel');
        },
      );
      expect(await lease.start(), isTrue);
      await lease.expire();
      expect(calls.toSet(), {'pause', 'cancel', 'end'});
      expect(lease.held, isFalse);
      await lease.dispose();
      expect(calls.where((value) => value == 'end'), hasLength(1));
    },
  );
}
