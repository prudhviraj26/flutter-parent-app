import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import '../models/broadcast_snapshot.dart';

typedef _Json = Map<String, dynamic>;
typedef CachedFeed = ({BroadcastSnapshot feed, Set<String> pending});

/// Files are private to a verified profile. Each month is immutable and
/// content-addressed. Only a committed manifest can make new files visible.
class MonthlyFeedStore {
  final String owner;
  final Directory? root;
  final void Function(String)? beforeReplace;

  MonthlyFeedStore(
    String school,
    String parent, {
    this.root,
    this.beforeReplace,
  }) : owner = '${_key(school)}/${_key(parent)}';

  static String _digest(String value) =>
      sha256.convert(utf8.encode(value)).toString();
  static String _key(String value) {
    if (value.trim().isEmpty) {
      throw const FormatException('Missing cache identity');
    }
    // Compact path components also fit platform directory enumeration limits.
    return _digest(value).substring(0, 24);
  }

  // One queue across AppState instances also serializes logout and sibling
  // read updates. Network requests never run inside it.
  static Future<void> _tail = Future.value();
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<String> _home() async =>
      '${(root ?? await getApplicationSupportDirectory()).path}/communications/v1/$owner';

  Future<String?> _raw(String path) async {
    final file = File(path);
    return await file.exists() ? file.readAsString() : null;
  }

  Future<_Json?> _json(String path) async {
    final raw = await _raw(path);
    if (raw == null) return null;
    return jsonDecode(raw) as _Json;
  }

  Future<void> _write(String path, String data, bool Function() valid) async {
    final tmp = File('$path.tmp');
    await tmp.parent.create(recursive: true);
    try {
      await tmp.writeAsString(data, flush: true);
      if (await tmp.readAsString() != data) {
        throw const FileSystemException('Incomplete write');
      }
      beforeReplace?.call(path);
      if (!valid()) throw StateError('Feed request superseded');
      await tmp.rename(path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  // Compare calendar labels, never convert the publication instant on the device.
  static String _month(_Json row, String scope) {
    final parts = scope.split('/');
    final date = row['date'] as String? ?? '';
    final day = DateTime.tryParse('${date}T00:00:00Z');
    final published = DateTime.tryParse(row['publishedAt'] as String? ?? '');
    if (parts.length != 3 ||
        published == null ||
        !published.isUtc ||
        day == null ||
        day.toIso8601String().substring(0, 10) != date ||
        day.isBefore(DateTime.parse(parts[1])) ||
        day.isAfter(DateTime.parse(parts[2]))) {
      throw const FormatException('Invalid or out-of-year publication date');
    }
    return date.substring(0, 7);
  }

  Future<void> _activate(
    String home,
    String scope,
    bool Function() valid,
  ) async {
    final data = jsonEncode({'owner': owner, 'scope': scope});
    if (await _raw('$home/active.json') != data) {
      await _write('$home/active.json', data, valid);
    }
  }

  Future<void> activate(String scope, bool Function() valid) =>
      _serial(() async => _activate(await _home(), scope, valid));

  Future<_Json> _reads(String dir, String scope) async {
    try {
      final raw = await _json('$dir/reads.json');
      if (raw != null && raw['owner'] == owner && raw['scope'] == scope) {
        final children = raw['children'] as _Json;
        children.removeWhere(
          (_, value) =>
              value is! _Json ||
              value['read'] is! List ||
              value['pending'] is! List ||
              !(value['read'] as List).every((id) => id is String) ||
              !(value['pending'] as List).every((id) => id is String) ||
              (value['revision'] != null && value['revision'] is! String),
        );
        return children;
      }
    } on FormatException {
      // The next complete response can rebuild invalid read metadata.
    } on TypeError {
      // Reject a malformed metadata envelope.
    }
    return {};
  }

  Future<void> _saveReads(
    String dir,
    String scope,
    _Json children,
    bool Function() valid,
  ) async {
    final path = '$dir/reads.json';
    final data = jsonEncode({
      'owner': owner,
      'scope': scope,
      'children': children,
    });
    if (await _raw(path) != data) await _write(path, data, valid);
  }

  Future<void> mark(
    String id,
    String scope,
    Iterable<String> ids,
    bool Function() valid,
  ) => _serial(() async {
    final dir = '${await _home()}/${_key(scope)}';
    final children = await _reads(dir, scope);
    final child = children[_key(id)] as _Json?;
    if (child == null) return;
    final pending = (child['pending'] as List).cast<String>().toSet()
      ..addAll(ids);
    child['pending'] = pending.toList()..sort();
    await _saveReads(dir, scope, children, valid);
  });

  Future<CachedFeed?> load(String id) => _serial(() async {
    final home = await _home();
    final active = await _json('$home/active.json');
    if (active == null || active['owner'] != owner) return null;
    final scope = active['scope'] as String;
    final year = '$home/${_key(scope)}';
    final child = _key(id);
    final dir = '$year/$child';
    final manifest = await _json('$dir/manifest.json');
    if (manifest == null) return null;
    if (manifest['child'] != child ||
        manifest['scope'] != scope ||
        manifest['owner'] != owner ||
        manifest['schema'] != 2) {
      throw const FormatException('Invalid feed owner');
    }
    var metadata = (await _reads(year, scope))[child] as _Json?;
    // If a commit stopped after writing reads but before switching the
    // manifest, use the last matching flags and require a fresh server check.
    final interrupted = metadata?['content'] != manifest['content'];
    if (interrupted && metadata?['previous'] is _Json) {
      metadata = metadata!['previous'] as _Json;
    }
    final matched =
        metadata != null && metadata['content'] == manifest['content'];
    final read = matched
        ? (metadata['read'] as List? ?? []).cast<String>().toSet()
        : <String>{};
    final notices = <_Json>[], updates = <_Json>[];
    final months = manifest['months'] as _Json;
    for (final entry in months.entries) {
      final month = entry.key;
      final hash = entry.value as String;
      if (!RegExp(r'^\d{4}-\d{2}$').hasMatch(month) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
        throw const FormatException('Invalid month reference');
      }
      final data = await _raw('$dir/$month.$hash.json');
      if (data == null || _digest(data) != hash) {
        throw const FormatException('Damaged monthly file');
      }
      final block = jsonDecode(data) as _Json;
      if (block['owner'] != owner ||
          block['child'] != child ||
          block['scope'] != scope ||
          block['month'] != month ||
          block['schema'] != 2) {
        throw const FormatException('Wrong monthly file');
      }
      for (final kind in ['notices', 'classUpdates']) {
        for (final row in (block[kind] as List).cast<_Json>()) {
          if (_month(row, scope) != month) {
            throw const FormatException('Wrong month');
          }
          row['isRead'] = read.contains(row['id']);
          (kind == 'notices' ? notices : updates).add(row);
        }
      }
    }
    if (notices.length + updates.length != manifest['count']) {
      throw const FormatException('Incomplete feed');
    }
    final feed = BroadcastSnapshot.merge({
      'notices': notices,
      'classUpdates': updates,
      'sync': {
        'scope': scope,
        'full': true,
        'checkpoint': manifest['checkpoint'],
        'revision': matched && !interrupted ? metadata['revision'] : null,
      },
    });
    return (
      feed: feed,
      pending: (metadata?['pending'] as List? ?? []).cast<String>().toSet(),
    );
  });

  // A cache cleaner may remove a month while the timeline is still in memory.
  // Check the small index and file presence without decoding monthly content.
  Future<bool> _present(String dir, _Json manifest, bool verifyFiles) async {
    final months = manifest['months'];
    if (months is! _Json) return false;
    for (final entry in months.entries) {
      if (!RegExp(r'^\d{4}-\d{2}$').hasMatch(entry.key) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch('${entry.value}')) {
        return false;
      }
      final file = File('$dir/${entry.key}.${entry.value}.json');
      if (!await file.exists()) return false;
      if (verifyFiles &&
          sha256.convert(await file.readAsBytes()).toString() != entry.value) {
        return false;
      }
    }
    return true;
  }

  Future<void> save(
    String id,
    BroadcastSnapshot feed,
    bool Function() valid, {
    bool metadataOnly = false,
    bool verifyFiles = false,
  }) => _serial(() async {
    if (!valid()) return;
    final home = await _home();
    final scope = feed.scope;
    final year = '$home/${_key(scope)}';
    final child = _key(id);
    final dir = '$year/$child';
    final path = '$dir/manifest.json';
    _Json? old;
    try {
      old = await _json(path);
    } on FormatException {
      // A complete response replaces a broken manifest.
    } on TypeError {
      // Treat an invalid envelope as missing.
    }
    final content = feed.revision?.split('.').first;
    final months = <String, String>{};
    final read = <String>{};
    final visible = <String>{};
    final groups = <String, _Json>{};
    final onlyReads =
        metadataOnly &&
        old != null &&
        old['schema'] == 2 &&
        old['content'] == content &&
        old['owner'] == owner &&
        old['child'] == child &&
        old['scope'] == scope &&
        old['count'] == feed.notices.length + feed.updates.length &&
        await _present(dir, old, verifyFiles);
    final children = await _reads(year, scope);
    final previous = children[child] as _Json?;
    if (onlyReads &&
        previous != null &&
        feed.revision != null &&
        previous['revision'] == feed.revision) {
      await _activate(home, scope, valid);
      return;
    }
    void add(
      String itemId,
      bool isRead,
      String kind,
      _Json Function() serialize,
    ) {
      if (!visible.add(itemId)) {
        throw const FormatException('Duplicate communication ID');
      }
      if (isRead) read.add(itemId);
      if (onlyReads) return;
      final row = serialize()..remove('isRead');
      final month = _month(row, scope);
      final group = groups.putIfAbsent(
        month,
        () => {
          'schema': 2,
          'owner': owner,
          'child': child,
          'scope': scope,
          'month': month,
          'notices': <_Json>[],
          'classUpdates': <_Json>[],
        },
      );
      (group[kind] as List).add(row);
    }

    for (final n in feed.notices) {
      add(n.id, n.isRead, 'notices', n.toJson);
    }
    for (final u in feed.updates) {
      add(u.id, u.isRead, 'classUpdates', u.toJson);
    }
    for (final entry in groups.entries) {
      final data = jsonEncode(entry.value);
      final hash = _digest(data);
      months[entry.key] = hash;
      final target = '$dir/${entry.key}.$hash.json';
      final file = File(target);
      if (!await file.exists() ||
          sha256.convert(await file.readAsBytes()).toString() != hash) {
        await _write(target, data, valid);
      }
    }
    final pending =
        (previous?['pending'] as List? ?? [])
            .cast<String>()
            .where((id) => visible.contains(id) && !read.contains(id))
            .toList()
          ..sort();
    final backup =
        previous != null &&
            previous['content'] != content &&
            previous['content'] == old?['content']
        ? (Map<String, dynamic>.of(previous)..remove('previous'))
        : previous?['previous'];
    children[child] = {
      'previous': ?backup,
      'content': content,
      'revision': feed.revision,
      'read': read.toList()..sort(),
      'pending': pending,
    };
    await _saveReads(year, scope, children, valid);
    if (!onlyReads) {
      final manifest = {
        'schema': 2,
        'owner': owner,
        'child': child,
        'scope': scope,
        'content': content,
        'count': visible.length,
        'months': months,
      };
      if (old == null ||
          jsonEncode({...old}..remove('checkpoint')) != jsonEncode(manifest)) {
        if (old != null) {
          await _write('$dir/manifest.previous.json', jsonEncode(old), valid);
        }
        await _write(
          path,
          jsonEncode({...manifest, 'checkpoint': feed.checkpoint}),
          valid,
        );
      }
    }
    await _activate(home, scope, valid);
    if (!onlyReads && valid()) {
      // Never recover by scanning old files. Removed or retargeted records
      // must stay hidden even when the current manifest is corrupt.
      try {
        final prior = await _json('$dir/manifest.previous.json');
        final keep = {
          ...months.values,
          ...?(prior?['months'] as _Json?)?.values,
        };
        await for (final file in Directory(dir).list(followLinks: false)) {
          if (!valid()) return;
          final name = file.uri.pathSegments.last;
          final match = RegExp(
            r'^\d{4}-\d{2}\.([0-9a-f]{64})\.json$',
          ).firstMatch(name);
          if (file is File &&
              ((match != null && !keep.contains(match[1])) ||
                  name.endsWith('.tmp'))) {
            await file.delete();
          }
        }
      } catch (_) {
        // Retry garbage collection on the next complete refresh.
      }
    }
  });

  Future<void> prune(
    Set<String> linked,
    bool Function() valid, {
    String? confirmedScope,
  }) => _serial(() async {
    final home = Directory(await _home());
    if (!valid() || !await home.exists()) return;
    final allowed = linked.map(_key).toSet();
    await for (final year in home.list(followLinks: false)) {
      if (year is! Directory || !valid()) continue;
      final key = year.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!RegExp(r'^[a-f0-9]{24}$').hasMatch(key)) continue;
      if (confirmedScope != null && key != _key(confirmedScope)) {
        await year.delete(recursive: true);
        continue;
      }
      await for (final child in year.list(followLinks: false)) {
        if (child is! Directory || !valid()) continue;
        final name = child.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (!allowed.contains(name)) await child.delete(recursive: true);
      }
      final data = await _json('${year.path}/reads.json');
      if (data != null && data['owner'] == owner && data['children'] is _Json) {
        final children = data['children'] as _Json;
        children.removeWhere((key, _) => !allowed.contains(key));
        await _saveReads(year.path, data['scope'] as String, children, valid);
      }
    }
  });

  Future<void> clear() => _serial(() async {
    final dir = Directory(await _home());
    if (await dir.exists()) await dir.delete(recursive: true);
  });
}
