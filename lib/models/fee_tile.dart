enum FeeStatus { unavailable, overdue, today, upcoming, pending, cleared }

class FeeTile {
  const FeeTile._(this.status, [this.date]);
  static const unavailable = FeeTile._(FeeStatus.unavailable);

  final FeeStatus status;
  final DateTime? date;

  bool get hasBalance =>
      status == FeeStatus.overdue ||
      status == FeeStatus.today ||
      status == FeeStatus.upcoming;

  static FeeTile fromResponse(
    String studentId,
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final accounts = data['feeBreakdown'];
    final summary = data['summary'];
    if (data['studentId'] != studentId ||
        accounts is! List ||
        accounts.isEmpty ||
        summary is! Map) {
      return unavailable;
    }
    final balance = summary['totalBalance'];
    final pending = summary['pendingAmount'];
    if (balance is! num || pending is! num || balance < 0 || pending < 0) {
      return unavailable;
    }
    // The API already excludes funds awaiting clearance from totalBalance.
    if (balance == 0) {
      return pending > 0
          ? const FeeTile._(FeeStatus.pending)
          : const FeeTile._(FeeStatus.cleared);
    }

    final installments = data['installments'];
    if (installments is! List) return unavailable;
    DateTime? earliest;
    for (final row in installments) {
      if (row is! Map) return unavailable;
      final outstanding = row['outstandingAmount'];
      if (outstanding is! num) return unavailable;
      if (outstanding <= 0) continue;
      final raw = row['dueDate'];
      if (raw is! String) return unavailable;
      final due = DateTime.tryParse('${raw}T00:00:00Z');
      if (due == null || due.toIso8601String().split('T').first != raw) {
        return unavailable;
      }
      if (earliest == null || due.isBefore(earliest)) earliest = due;
    }
    if (earliest == null) return unavailable;
    // Compare calendar dates in India, regardless of the phone's time zone.
    final ist = (now ?? DateTime.now()).toUtc().add(
      const Duration(hours: 5, minutes: 30),
    );
    final today = DateTime.utc(ist.year, ist.month, ist.day);
    if (earliest.isBefore(today)) return const FeeTile._(FeeStatus.overdue);
    if (earliest == today) return const FeeTile._(FeeStatus.today);
    return FeeTile._(FeeStatus.upcoming, earliest);
  }
}

class FeeTileCache {
  final _tiles = <String, FeeTile>{};
  final _requests = <String, Object>{};

  FeeTile forChild(String id) => _tiles[id] ?? FeeTile.unavailable;

  Future<void> refresh(String id, Future<Map<String, dynamic>> response) async {
    final request = _requests[id] = Object();
    final data = await response.catchError((_) => <String, dynamic>{});
    // Ignore late responses after logout or a newer refresh for this child.
    if (_requests[id] != request) return;
    _tiles[id] = FeeTile.fromResponse(id, data);
  }

  void clear() {
    _requests.clear();
    _tiles.clear();
  }
}
