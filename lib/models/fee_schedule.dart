typedef FeeRow = Map<String, dynamic>;

enum InstallmentState {
  overdue('feeOverdue'),
  today('feeDueToday'),
  upcoming('upcoming'),
  partial('feePartial'),
  processing('feeProcessing'),
  paid('feePaidStatus');

  const InstallmentState(this.label);
  final String label;
}

class Installment {
  final FeeRow row;
  final InstallmentState state;
  String get date => row['dueDate'];
  int get balance => row['outstandingAmount'];
  int get pending => row['pendingAmount'] ?? 0;
  int get amount => balance > 0
      ? balance
      : pending > 0
      ? pending
      : row['paidAmount'];

  Installment(this.row, String today) : state = _status(row, today);

  static InstallmentState _status(FeeRow row, String today) {
    if (row['outstandingAmount'] == 0) {
      return (row['pendingAmount'] ?? 0) > 0
          ? InstallmentState.processing
          : InstallmentState.paid;
    }
    final order = (row['dueDate'] as String).compareTo(today);
    if (order < 0) return InstallmentState.overdue;
    if (order == 0) return InstallmentState.today;
    return row['paidAmount'] > 0
        ? InstallmentState.partial
        : InstallmentState.upcoming;
  }
}

class FeeSchedule {
  final List<Installment> open = [];
  final List<Installment> paid = [];
  int get count => open.length + paid.length;

  FeeSchedule(Iterable<FeeRow> rows, {DateTime? now}) {
    final today = (now ?? DateTime.now())
        .toUtc()
        .add(const Duration(minutes: 330))
        .toIso8601String()
        .substring(0, 10);
    for (final row in rows) {
      final item = Installment(row, today);
      (item.state == InstallmentState.paid ? paid : open).add(item);
    }
    int byDate(Installment a, Installment b) => a.date.compareTo(b.date);
    open.sort((a, b) {
      if ((a.balance == 0) != (b.balance == 0)) return a.balance == 0 ? 1 : -1;
      return byDate(a, b);
    });
    paid.sort(byDate);
  }

  // Combine all overdue installments, or all balances on the next due date.
  List<Installment> get priority {
    if (open.isEmpty || open.first.balance == 0) return [];
    final first = open.first;
    return open
        .where(
          (i) =>
              i.balance > 0 &&
              (first.state == InstallmentState.overdue
                  ? i.state == InstallmentState.overdue
                  : i.date == first.date),
        )
        .toList();
  }
}
