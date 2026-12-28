import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../models/models.dart';

String _hash(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString().substring(0, 32);

// Broadcast uploads have unique blob paths. Keep snapshot/version parameters.
String _source(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.queryParameters.containsKey('sig')) return url;
  final query = Map.of(uri.queryParametersAll)
    ..removeWhere(
      (k, _) => const {
        'sig',
        'se',
        'st',
        'sp',
        'sv',
        'sr',
        'spr',
        'sip',
        'si',
        'skoid',
        'sktid',
        'skt',
        'ske',
        'sks',
        'skv',
      }.contains(k),
    );
  return uri.replace(queryParameters: query).toString();
}

class MediaAsset {
  final String fileName;
  final String url;
  final int size;
  MediaAsset.image(String id, this.url)
    : fileName = 'g-${_hash([id, _source(url)])}.img',
      size = 0;

  MediaAsset.document(bool update, String post, NoticeAttachment a)
    : fileName =
          'd-${_hash([update, post, a.blobPath, _source(a.url), a.name, a.contentType, a.sizeBytes])}${_extension(a)}',
      url = a.url,
      size = a.sizeBytes;

  static String _extension(NoticeAttachment a) {
    for (final s in [a.name, a.blobPath, Uri.tryParse(a.url)?.path]) {
      final ext = RegExp(r'\.[a-zA-Z0-9]{1,10}$').firstMatch(s ?? '');
      if (ext != null) return ext[0]!.toLowerCase();
    }
    return '.bin';
  }
}

// Only publish and cleanup are serialized. Network transfers run independently.
class MediaCache {
  final String owner;
  final Directory? root;
  MediaCache(String feedOwner, {this.root}) : owner = _hash(feedOwner);
  static Future<void> get pendingWrites => _tail;
  static Future<void> _tail = Future.value();
  static final _active = <String>{};
  static final _pending = <(Object, String), Future<File?>>{};
  static Future<void> _queue(Future<void> Function() task) {
    return _tail = _tail.then((_) => task()).catchError((Object _) {
      // Cache maintenance must never block profile or feed refresh.
    });
  }

  Future<Directory> get directory async => Directory(
    '${(root ?? await getApplicationSupportDirectory()).path}/media-v1/$owner',
  );
  MediaFolder folder(String child, String year) =>
      MediaFolder._(this, _hash(child), _hash(year));
  Future<void> clear() => _queue(() async {
    final dir = await directory;
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<void> prune(
    Set<String> children,
    String? confirmedYear,
    bool Function() valid,
  ) => _queue(() async {
    final dir = await directory;
    if (!await dir.exists()) return;
    final ids = children.map(_hash).toSet();
    await for (final child in dir.list(followLinks: false)) {
      if (!valid()) return;
      if (child is! Directory) continue;
      if (!ids.contains(_name(child))) {
        await child.delete(recursive: true);
      } else if (confirmedYear != null) {
        await for (final year in child.list(followLinks: false)) {
          if (!valid()) return;
          if (year is Directory && _name(year) != _hash(confirmedYear)) {
            await year.delete(recursive: true);
          }
        }
      }
    }
  });
  static String _name(FileSystemEntity f) =>
      f.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
}

class MediaFolder {
  final MediaCache cache;
  final String child, year;
  MediaFolder._(this.cache, this.child, this.year);
  String get key => '${cache.owner}/$child/$year';
  Future<Directory> get directory async =>
      Directory('${(await cache.directory).path}/$child/$year');

  Future<List<Album>?> readAlbums() async {
    try {
      final data = jsonDecode(
        await File('${(await directory).path}/albums.json').readAsString(),
      );
      if (data['scope'] != key) return null;
      final list = (data['albums'] as List)
          .map((a) => Album.fromJson(a))
          .toList();
      return list.any((a) => a.id.isEmpty) ? null : list;
    } catch (_) {
      return null;
    }
  }

  Future<void> reconcile(
    Map<String, MediaAsset> assets,
    bool Function() valid, {
    List<Album>? albums,
  }) => MediaCache._queue(() async {
    if (!valid()) return;
    final dir = await directory;
    if (albums != null) {
      await dir.create(recursive: true);
      final file = File('${dir.path}/albums.json');
      final temp = File('${file.path}.part');
      try {
        await temp.writeAsString(
          jsonEncode({'scope': key, 'albums': albums}),
          flush: true,
        );
        if (!valid()) return;
        await temp.rename(file.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    } else if (!await dir.exists()) {
      return;
    }
    final prefix = albums == null ? 'd-' : 'g-';
    await for (final file in dir.list(followLinks: false)) {
      if (!valid()) return;
      if (file is! File || MediaCache._active.contains(file.path)) continue;
      final name = MediaCache._name(file);
      if (name.endsWith('.part') ||
          (name.startsWith(prefix) && !assets.containsKey(name))) {
        await file.delete();
      }
    }
  });
}

class MediaAccess {
  final MediaFolder folder;
  final Object session;
  final String name;
  final MediaAsset? Function() resolve;
  final Future<void> Function() refresh;
  MediaAccess(this.folder, this.session, this.name, this.resolve, this.refresh);
  String get key => '${folder.key}/$name';

  Future<File?> existing() async {
    try {
      final file = File('${(await folder.directory).path}/$name');
      final bytes = await file.length();
      final asset = resolve();
      if (asset != null &&
          bytes > 0 &&
          (asset.size <= 0 || bytes == asset.size)) {
        return file;
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }

  Future<File?> open({void Function(double)? progress}) async {
    if (resolve() == null) return null;
    final token = (session, key);
    final result = await MediaCache._pending.putIfAbsent(
      token,
      () => _load(progress).whenComplete(() {
        MediaCache._pending.remove(token);
      }),
    );
    return resolve() == null ? null : result;
  }

  Future<File?> _load(void Function(double)? progress) async {
    final client = http.Client();
    File? temp;
    try {
      final hit = await existing();
      if (hit != null) return hit;
      const timeout = Duration(seconds: 30);
      for (var attempt = 0; attempt < 2; attempt++) {
        final asset = resolve();
        if (asset == null) return null;
        final uri = Uri.parse(asset.url);
        if (uri.scheme != 'https' && uri.scheme != 'http') return null;
        final elapsed = Stopwatch()..start();
        final response = await client
            .send(http.Request('GET', uri))
            .timeout(timeout);
        if (response.statusCode != 200) {
          await response.stream.listen(null).cancel();
          if (attempt == 0 && [401, 403].contains(response.statusCode)) {
            await refresh();
            continue;
          }
          return null;
        }
        final dir = await folder.directory;
        if (resolve() == null) return null;
        await dir.create(recursive: true);
        final target = File('${dir.path}/$name');
        final part = temp = File(
          '${target.path}.${DateTime.now().microsecondsSinceEpoch}.part',
        );
        MediaCache._active.add(part.path);
        final out = await part.open(mode: FileMode.write);
        var bytes = 0;
        final expected = response.contentLength ?? asset.size;
        try {
          await for (final chunk in response.stream.timeout(timeout)) {
            if (resolve() == null || elapsed.elapsed >= const Duration(minutes: 3)) return null;
            await out.writeFrom(chunk);
            bytes += chunk.length;
            if (expected > 0) {
              progress?.call((bytes / expected).clamp(0.0, 1.0));
            }
          }
          await out.flush();
        } finally {
          await out.close();
        }
        if (bytes == 0 ||
            (expected > 0 && bytes != expected) ||
            (asset.size > 0 && bytes != asset.size)) {
          return null;
        }
        File? saved;
        await MediaCache._queue(() async {
          if (resolve() != null) saved = await part.rename(target.path);
        });
        return saved;
      }
    } catch (_) {
      return null;
    } finally {
      client.close();
      if (temp != null) {
        MediaCache._active.remove(temp.path);
        try {
          if (await temp.exists()) await temp.delete();
        } on FileSystemException {
          /* retry on next reconcile */
        }
      }
    }
    return null;
  }
}
