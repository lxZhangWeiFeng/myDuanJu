import 'package:duanju_app/catalog_updates.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  test('metadata changes notify only the matching drama listener', () {
    final updates = CatalogUpdates();
    addTearDown(updates.dispose);
    final first = drama('1');
    final second = drama('2');
    var firstChanges = 0;
    var secondChanges = 0;
    var allChanges = 0;
    void firstListener() => firstChanges++;
    updates.addListener(() => allChanges++);
    updates.addDramaListener(first.id, firstListener);
    updates.addDramaListener(second.id, () => secondChanges++);

    updates.publish(first, retryCover: true);
    expect((firstChanges, secondChanges, allChanges), (1, 0, 1));
    expect(updates.coverRevision(first.id), 1);
    expect(updates.coverRevision(second.id), 0);

    updates.removeDramaListener(first.id, firstListener);
    updates.publish(first);
    updates.publish(second);
    expect((firstChanges, secondChanges, allChanges), (1, 1, 3));
  });
}
