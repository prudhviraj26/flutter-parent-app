import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:school_parent_app/services/media_cache.dart';
import 'package:school_parent_app/models/models.dart';

void main() {
  late Directory root;
  late MediaCache cache;
  late MediaFolder folder;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('media');
    cache = MediaCache('school/parent', root: root);
    folder = cache.folder('child', 'year');
  });
  tearDown(() async => root.delete(recursive: true));
  test(
    'signed rotation, duplicate taps, revision and verified removal',
    () async {
      var calls = 0;
      MediaAsset? asset = MediaAsset.image('a', 'https://host/file?sig=1&se=1');
      final access = MediaAccess(
        folder,
        Object(),
        asset.fileName,
        () => asset,
        () async {},
      );
      await http.runWithClient(
        () async {
          final files = await Future.wait([access.open(), access.open()]);
          expect(files.first!.path, files.last!.path);
          asset = MediaAsset.image('a', 'https://host/file?sig=2&se=2');
          expect(asset!.fileName, access.name);
          expect(await (await access.open())!.length(), 65536);
          expect(calls, 1);
          expect(
            MediaAsset.image(
              'a',
              'https://host/file?versionid=3&sig=x',
            ).fileName,
            isNot(access.name),
          );
          asset = null;
          expect(await access.open(), isNull);
          await folder.reconcile({}, () => true, albums: []);
          expect(await files.first!.exists(), isFalse);
        },
        () => MockClient((_) async {
          calls++;
          return http.Response.bytes(List.filled(65536, 1), 200);
        }),
      );
    },
  );
  test(
    'failed replacement preserves good metadata and corrupt metadata recovers',
    () async {
      await folder.reconcile({}, () => true, albums: []);
      final file = File('${(await folder.directory).path}/albums.json');
      await Directory('${file.path}.part').create();
      await folder.reconcile(
        {},
        () => true,
        albums: [Album(id: 'a', title: 'A', coverPhoto: '', photos: [])],
      );
      expect(await folder.readAlbums(), isEmpty);
      await Directory('${file.path}.part').delete();
      await file.writeAsString('{');
      expect(await folder.readAlbums(), isNull);
      await folder.reconcile({}, () => true, albums: []);
      expect(await folder.readAlbums(), isEmpty);
    },
  );
  test(
    'unlink, confirmed rollover and logout isolate owner and retain first day',
    () async {
      final other = MediaCache(
        'other/parent',
        root: root,
      ).folder('child', 'year');
      final old = cache.folder('child', 'old'),
          sibling = cache.folder('B', 'year');
      for (final f in [other, old, sibling, folder]) {
        await f.reconcile({}, () => true, albums: []);
      }
      await cache.prune({'child'}, null, () => true);
      expect(await sibling.readAlbums(), isNull);
      expect(await old.readAlbums(), isEmpty);
      await cache.prune({'child'}, 'year', () => true);
      expect(await old.readAlbums(), isNull);
      expect(await folder.readAlbums(), isEmpty);
      await cache.clear();
      expect(await folder.readAlbums(), isNull);
      expect(await other.readAlbums(), isEmpty);
    },
  );
  test(
    'expired URL renews once, truncated attachment and late revocation never publish',
    () async {
      var calls = 0, renewed = false, valid = true;
      MediaAsset doc() => MediaAsset.document(
        false,
        'p',
        NoticeAttachment(
          name: 'a.pdf',
          sizeBytes: 4,
          url: 'https://host/file?sig=$renewed',
        ),
      );
      final access = MediaAccess(
        folder,
        Object(),
        doc().fileName,
        () => valid ? doc() : null,
        () async {
          renewed = true;
        },
      );
      await http.runWithClient(
        () async {
          expect(await access.open(), isNull);
          expect(calls, 2);
          expect(await access.open(progress: (_) => valid = false), isNull);
          expect(await (await folder.directory).list().toList(), isEmpty);
        },
        () => MockClient((_) async {
          calls++;
          return renewed
              ? http.Response(calls == 2 ? 'bad' : 'good', 200)
              : http.Response('', 403);
        }),
      );
    },
  );
}
