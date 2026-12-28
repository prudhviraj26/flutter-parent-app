import 'models.dart';

/// In-memory timeline for one child and one academic window.
class BroadcastSnapshot {
  final String scope;
  final String checkpoint;
  final String? revision;
  final List<Notice> notices;
  final List<ClassUpdate> updates;

  // Resolve once per snapshot, including snapshots restored from monthly files.
  // A missing expiry cannot establish freshness on an explicit pull.
  late final attachmentExpiry = _attachmentExpiry();

  ({DateTime? earliest, bool unknown}) _attachmentExpiry() {
    DateTime? earliest;
    var unknown = false;
    for (final post
        in notices
            .map((n) => n.attachments)
            .followedBy(updates.map((u) => u.attachments))) {
      for (final file in post) {
        DateTime? expiry;
        try {
          final url = Uri.tryParse(file.url);
          final value = url?.queryParameters['se'];
          if (url != null &&
              url.scheme == 'https' &&
              url.host.isNotEmpty &&
              value != null &&
              value.endsWith('Z') &&
              (url.queryParameters['sig']?.isNotEmpty ?? false)) {
            expiry = DateTime.tryParse(value);
          }
        } on FormatException {
          // An invalid URL should not prevent the parent from refreshing.
        }
        if (expiry == null) {
          unknown = true;
        } else if (earliest == null || expiry.isBefore(earliest)) {
          earliest = expiry;
        }
      }
    }
    return (earliest: earliest, unknown: unknown);
  }

  BroadcastSnapshot._(
    this.scope,
    this.checkpoint,
    this.revision,
    this.notices,
    this.updates,
  );

  factory BroadcastSnapshot.merge(
    Map<String, dynamic> data, [
    BroadcastSnapshot? previous,
  ]) {
    final sync = data['sync'] as Map<String, dynamic>;
    final scope = sync['scope'] as String;
    final checkpoint = sync['checkpoint'] as String;
    final full = sync['full'] as bool;
    final revision = sync['revision'] as String?;
    final parts = scope.split('/');
    if (parts.length != 3 ||
        parts.first.isEmpty ||
        DateTime.parse(parts[1]).isAfter(DateTime.parse(parts[2])) ||
        DateTime.tryParse(checkpoint) == null ||
        (!full &&
            (previous?.scope != scope ||
                previous?.revision?.split('.').first !=
                    revision?.split('.').first))) {
      throw const FormatException('Invalid communication checkpoint');
    }
    // An empty, revision-confirmed reply only advances the diagnostic clock.
    // Keep the persisted checkpoint and skip rebuilding and sorting both lists.
    if (!full &&
        previous != null &&
        revision != null &&
        revision.isNotEmpty &&
        revision == previous.revision &&
        sync['readIds'] == null &&
        (data['notices'] as List).isEmpty &&
        (data['classUpdates'] as List).isEmpty) {
      return previous;
    }
    final notices = {
      if (!full)
        for (final n in previous!.notices) n.id: n,
    };
    final updates = {
      if (!full)
        for (final u in previous!.updates) u.id: u,
    };
    final incoming = <String>{};
    for (final item in data['notices'] as List) {
      final n = Notice.fromJson(item as Map<String, dynamic>);
      if (!incoming.add(n.id)) throw const FormatException('Duplicate notice');
      notices[n.id] = n;
    }
    for (final item in data['classUpdates'] as List) {
      final u = ClassUpdate.fromJson(item as Map<String, dynamic>);
      if (!incoming.add(u.id)) throw const FormatException('Duplicate update');
      updates[u.id] = u;
    }
    if (notices.containsKey('') || updates.containsKey('')) {
      throw const FormatException('Missing communication ID');
    }
    if (!full && sync['readIds'] != null) {
      for (final id in (sync['readIds'] as List).cast<String>()) {
        final notice = notices[id];
        final update = updates[id];
        if (notice != null && !notice.isRead) {
          notices[id] = notice.copyWith(isRead: true);
        }
        if (update != null && !update.isRead) {
          updates[id] = ClassUpdate.fromJson({
            ...update.toJson(),
            'isRead': true,
          });
        }
      }
    }
    return BroadcastSnapshot._(
      scope,
      checkpoint,
      revision,
      notices.values.toList()..sort((a, b) {
        final byDate = b.dateTime.compareTo(a.dateTime);
        return byDate != 0 ? byDate : a.id.compareTo(b.id);
      }),
      updates.values.toList()..sort((a, b) {
        final byDate = b.dateTime.compareTo(a.dateTime);
        return byDate != 0 ? byDate : a.id.compareTo(b.id);
      }),
    );
  }
}
