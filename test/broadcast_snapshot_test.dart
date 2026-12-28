import 'package:flutter_test/flutter_test.dart';
import 'package:school_parent_app/models/broadcast_snapshot.dart';

const scope = 'current/2026-04-01T00:00:00.000Z/2027-03-31T00:00:00.000Z';
Map<String, dynamic> response({bool full = true, String window = scope}) => {
  'sync': {
    'scope': window,
    'checkpoint': '2026-07-15T00:00:00.000Z',
    'full': full,
  },
  'notices': [
    {'id': 'notice', 'title': 'School', 'isRead': true},
  ],
  'classUpdates': [
    <String, dynamic>{'id': 'one', 'title': 'Read'},
    {'id': 'two', 'title': 'Read'},
  ],
};
void main() {
  test('only an empty confirmed revision reuses the complete snapshot', () {
    final raw = response();
    raw['sync']['revision'] = 'items.first';
    final first = BroadcastSnapshot.merge(raw);
    final delta = response(full: false)
      ..['notices'] = []
      ..['classUpdates'] = [];
    delta['sync']['revision'] = 'items.first';
    delta['sync']['checkpoint'] = '2026-08-01T00:00:00.000Z';
    expect(BroadcastSnapshot.merge(delta, first), same(first));
    delta['notices'] = [
      {'id': 'new'},
    ];
    expect(BroadcastSnapshot.merge(delta, first).notices.length, 2);
    delta.remove('classUpdates');
    expect(
      () => BroadcastSnapshot.merge(delta, first),
      throwsA(isA<TypeError>()),
    );
  });
  test('read-only revision updates both badges', () {
    final raw = response();
    raw['sync']['revision'] = 'items.first';
    final first = BroadcastSnapshot.merge(raw);
    final delta = response(full: false)
      ..['notices'] = []
      ..['classUpdates'] = [];
    delta['sync']['revision'] = 'items.second';
    delta['sync']['readIds'] = ['two'];
    final next = BroadcastSnapshot.merge(delta, first);
    expect(next.revision, 'items.second');
    expect(next.updates.singleWhere((u) => u.id == 'two').isRead, isTrue);
    expect(next.updates.singleWhere((u) => u.id == 'one').isRead, isFalse);
    delta['sync']['revision'] = 'different.third';
    expect(() => BroadcastSnapshot.merge(delta, next), throwsFormatException);
  });
  test('delta requires a complete base in the same window', () {
    final previous = BroadcastSnapshot.merge(response());
    expect(
      () => BroadcastSnapshot.merge(response(full: false)),
      throwsFormatException,
    );
    expect(
      () => BroadcastSnapshot.merge(
        response(full: false, window: 'other/2026-04-01/2027-03-31'),
        previous,
      ),
      throwsFormatException,
    );
    final delta = response(full: false)
      ..['notices'] = [
        {'id': 'other'},
      ]
      ..['classUpdates'] = [];
    final merged = BroadcastSnapshot.merge(delta, previous);
    expect(merged.notices.length, 2);
    expect(merged.updates.length, 2);
    expect(previous.notices.length, 1);
  });
  test('incomplete responses cannot be resumed', () {
    final partial = response()..remove('classUpdates');
    expect(() => BroadcastSnapshot.merge(partial), throwsA(isA<TypeError>()));
  });
  test('a complete empty response replaces both lists', () {
    final previous = BroadcastSnapshot.merge(response());
    final empty = BroadcastSnapshot.merge(
      response()
        ..['classUpdates'] = []
        ..['notices'] = [],
      previous,
    );
    expect(empty.notices, isEmpty);
    expect(empty.updates, isEmpty);
  });
  test('earliest signed link is shared across notices and updates', () {
    final raw = response();
    final noLinks = BroadcastSnapshot.merge(raw);
    expect(noLinks.attachmentExpiry, (earliest: null, unknown: false));
    raw['notices'][0]['attachments'] = [
      {'url': 'https://storage.test/n?sig=example&se=2026-09-30T09%3A15%3A00Z'},
    ];
    raw['classUpdates'][0]['attachments'] = [
      {'readUrl': 'https://storage.test/u?se=2026-09-30T08%3A00%3A00Z&sig=x'},
    ];
    final mixed = BroadcastSnapshot.merge(raw);
    expect(mixed.attachmentExpiry, (
      earliest: DateTime.utc(2026, 9, 30, 8),
      unknown: false,
    ));
    for (final invalid in [
      '',
      'https://storage.test/n',
      'https://storage.test/n?sig=x&se=bad',
      'https://storage.test/n?se=2026-09-30T09:15:00Z',
    ]) {
      raw['notices'][0]['attachments'] = [
        {'url': invalid},
      ];
      final expiry = BroadcastSnapshot.merge(raw).attachmentExpiry;
      expect(expiry.unknown, isTrue);
      expect(expiry.earliest, DateTime.utc(2026, 9, 30, 8));
    }
  });
}
