import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_parent_app/models/broadcast_snapshot.dart';
import 'package:school_parent_app/services/monthly_feed_store.dart';

const scope = 'year/2026-04-01T00:00:00.000Z/2027-03-31T00:00:00.000Z';
const next = 'next/2027-04-01T00:00:00.000Z/2028-03-31T00:00:00.000Z';
bool valid() => true;
BroadcastSnapshot sample({
  String window = scope,
  String revision = 'first.0',
  bool read = false,
  String first = 'A',
  String second = 'B',
  bool drop = false,
  String? date = '2026-04-30',
  String? instant = '2026-04-30T18:29:59.999Z',
}) => BroadcastSnapshot.merge({
  'sync': {
    'scope': window,
    'full': true,
    'revision': revision,
    'checkpoint': '2026-12-28T00:00:00Z',
  },
  'notices': [
    {
      'id': 'n',
      'title': first,
      'date': date,
      'publishedAt': instant,
      'isRead': read,
    },
  ],
  'classUpdates': [
    if (!drop)
      {
        'id': 'u',
        'title': second,
        'date': '2026-05-01',
        'time': '12:00 AM',
        'publishedAt': '2026-04-30T18:30:00Z',
      },
  ],
});
void main() {
  late Directory root;
  late MonthlyFeedStore store;
  late List<String> writes;
  List<File> files() =>
      root.listSync(recursive: true).whereType<File>().toList();
  List<String> months() => writes.where((x) => x.startsWith('2026-')).toList();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('feed-store-');
    writes = [];
    store = MonthlyFeedStore(
      'school',
      'parent',
      root: root,
      beforeReplace: (p) => writes.add(p.split('/').last),
    );
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  test(
    'IST publication midnight determines month and display without unchanged writes',
    () async {
      final feed = sample();
      await store.save('a', feed, valid);
      expect(
        months().map((n) => n.substring(0, 7)),
        unorderedEquals(['2026-04', '2026-05']),
      );
      final restored = (await store.load('a'))!.feed;
      expect(restored.notices.single.date, '2026-04-30');
      expect(restored.updates.single.date, '2026-05-01');
      expect(restored.updates.single.time, '12:00 AM');
      expect(restored.updates.single.publishedAt, '2026-04-30T18:30:00Z');
      expect(restored.notices.single.toJson(), isNot(contains('createdAt')));
      expect(restored.updates.single.toJson(), isNot(contains('createdAt')));
      writes.clear();
      await store.save('a', feed, valid);
      expect(writes, isEmpty);
      await store.save(
        'a',
        sample(first: 'changed', revision: 'second.0'),
        valid,
      );
      expect(months().single, startsWith('2026-04'));
      writes.clear();
      await store.save(
        'a',
        sample(first: 'changed', revision: 'third.0', drop: true),
        valid,
      );
      expect(months(), isEmpty);
      expect((await store.load('a'))!.feed.updates, isEmpty);
    },
  );
  test(
    'only metadata changes for local, remote and simultaneous sibling reads',
    () async {
      await store.save('a', sample(), valid);
      await store.save('b', sample(), valid);
      writes.clear();
      await Future.wait([
        store.mark('a', scope, ['n'], valid),
        store.mark('b', scope, ['u'], valid),
      ]);
      expect((await store.load('a'))!.pending, {'n'});
      expect((await store.load('b'))!.pending, {'u'});
      await store.save(
        'a',
        sample(read: true, revision: 'first.1'),
        valid,
        metadataOnly: true,
      );
      expect(writes, everyElement('reads.json'));
      final cached = (await store.load('a'))!;
      expect(cached.pending, isEmpty);
      expect(cached.feed.notices.single.isRead, true);
      expect(cached.feed.revision, 'first.1');
    },
  );
  test(
    'interruption before publishing manifest never exposes mixed months',
    () async {
      await store.save('a', sample(read: true), valid);
      final failing = MonthlyFeedStore(
        'school',
        'parent',
        root: root,
        beforeReplace: (p) {
          if (p.endsWith('/manifest.json')) {
            throw const FileSystemException('full disk');
          }
        },
      );
      final changed = sample(
        first: 'new A',
        second: 'new B',
        revision: 'second.0',
      );
      await expectLater(
        failing.save('a', changed, valid),
        throwsA(isA<FileSystemException>()),
      );
      final old = (await store.load('a'))!.feed;
      expect(old.notices.single.title, 'A');
      expect(old.updates.single.title, 'B');
      expect(old.notices.single.isRead, isTrue);
      expect(old.revision, isNull);
      await store.save('a', changed, valid);
      expect((await store.load('a'))!.feed.updates.single.title, 'new B');
    },
  );
  test(
    'corrupt month is withheld then repaired without resurrecting a removed item',
    () async {
      await store.save('a', sample(), valid);
      final fresh = sample(drop: true, revision: 'second.0');
      await store.save('a', fresh, valid);
      final file = files().singleWhere((f) => f.path.contains('2026-04.'));
      await file.writeAsString('damaged');
      await expectLater(store.load('a'), throwsFormatException);
      await store.save('a', fresh, valid);
      expect((await store.load('a'))!.feed.updates, isEmpty);
    },
  );
  test(
    'missing, previous, and next-year publication dates leave the old collection intact',
    () async {
      await store.save('a', sample(), valid);
      await expectLater(
        store.save('a', sample(instant: null), valid),
        throwsFormatException,
      );
      for (final stamp in [null, '2026-03-31', '2026-04-31', '2027-04-01']) {
        await expectLater(
          store.save('a', sample(date: stamp), valid),
          throwsFormatException,
        );
      }
      expect((await store.load('a'))!.feed.notices.single.title, 'A');
    },
  );
  test(
    'logout, unlink, cancellation and rollover remain owner scoped',
    () async {
      final other = MonthlyFeedStore('school', 'other', root: root);
      await store.save('a', sample(), valid);
      expect(await other.load('a'), isNull);
      expect(
        await MonthlyFeedStore('other', 'parent', root: root).load('a'),
        isNull,
      );
      await other.save('a', sample(), valid);
      await store.save('b', sample(), valid);
      await store.prune({'b'}, valid);
      expect(await store.load('a'), isNull);
      expect(await store.load('b'), isNotNull);
      await store.activate(next, valid);
      expect(await store.load('b'), isNull);
      await store.save(
        'b',
        sample(
          window: next,
          drop: true,
          date: '2027-04-01',
          instant: '2027-03-31T18:30:00Z',
        ),
        valid,
      );
      await store.prune({'b'}, valid, confirmedScope: next);
      expect(files().where((f) => f.path.contains('2026-04.')).length, 1);
      await store.clear();
      await store.save('a', sample(), () => false);
      expect(await store.load('b'), isNull);
      expect(await other.load('a'), isNotNull);
    },
  );
  test(
    'valid empty response survives restart and count corruption is rejected',
    () async {
      final empty = BroadcastSnapshot.merge({
        'sync': {
          'scope': scope,
          'checkpoint': '2026-06-01T00:00:00Z',
          'full': true,
        },
        'notices': [],
        'classUpdates': [],
      });
      await store.save('a', empty, valid);
      expect((await store.load('a'))!.feed.notices, isEmpty);
      final file = files().singleWhere((f) => f.path.endsWith('manifest.json'));
      final json = jsonDecode(await file.readAsString());
      json['count'] = 2;
      await file.writeAsString(jsonEncode(json));
      await expectLater(store.load('a'), throwsFormatException);
    },
  );
  test(
    'manual confirmation repairs a corrupt file from the verified in-memory feed',
    () async {
      final feed = sample();
      await store.save('a', feed, valid);
      final file = files().singleWhere((f) => f.path.contains('2026-04.'));
      final original = await file.readAsBytes();
      await file.writeAsBytes([255, 254]);
      writes.clear();
      await store.save('a', feed, valid, metadataOnly: true, verifyFiles: true);
      expect(await file.readAsBytes(), original);
      expect(months().length, 1);
      writes.clear();
      await store.save('a', feed, valid, metadataOnly: true, verifyFiles: true);
      expect(writes, isEmpty);
    },
  );
}
