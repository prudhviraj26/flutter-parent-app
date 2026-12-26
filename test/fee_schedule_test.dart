import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:school_parent_app/models/fee_schedule.dart';
import 'package:school_parent_app/models/models.dart';
import 'package:school_parent_app/screens/fees_screen.dart';
import 'package:school_parent_app/state/app_state.dart';

class Family extends ChangeNotifier implements AppState {
  String id = 'a';
  @override
  Child get currentChild => Child(
    id: id,
    studentId: id,
    name: 'Student $id',
    grade: 'Grade 2',
    enrollmentNo: '',
    dob: '',
    gender: '',
    apaarId: '',
    penNo: '',
  );
  void select(String value) {
    id = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FeeRow row(
  int n, {
  String year = 'new',
  int balance = 10000,
  int pending = 0,
}) => {
  'academicYearId': year,
  'id': '$year$n',
  'name': '$year installment $n',
  'dueDate': '2026-${n.toString().padLeft(2, '0')}-01',
  'outstandingAmount': balance,
  'netAmount': 10000,
  'paidAmount': 10000 - balance - pending,
  'pendingAmount': pending,
};
FeeRow data(String id) => {
  'studentId': id,
  'currentAcademicYearId': 'new',
  'academicYears': [
    for (final year in ['new', 'old'])
      {
        'id': year,
        'name': year,
        'assigned': true,
        'grade': year,
        'section': 'A',
        'summary': {
          'totalAmount': year == 'new' ? 120000 : 10000,
          'totalBalance': year == 'new' ? 60000 : 10000,
          'totalPaid': year == 'new' ? 60000 : 0,
          'pendingAmount': 0,
        },
      },
  ],
  'installments': [
    for (int i = 1; i <= 12; i++) row(i, balance: i <= 6 ? 0 : 10000),
    row(1, year: 'old'),
  ],
  'recentTransactions': [],
};
void main() {
  test('orders unpaid by date and separates cleared and processing', () {
    final s = FeeSchedule([
      row(6, balance: 0, pending: 500),
      row(5, balance: 500),
      row(3),
      row(2, balance: 200),
      row(1, balance: 0),
      row(4),
    ], now: DateTime.utc(2026, 3, 31, 18, 30));
    expect(s.open.map((i) => i.state), [
      InstallmentState.overdue,
      InstallmentState.overdue,
      InstallmentState.today,
      InstallmentState.partial,
      InstallmentState.processing,
    ]);
    expect(s.priority.map((i) => i.balance), [200, 10000]);
    expect(s.paid.single.amount, 10000);
    expect(s.open.last.amount, 500);
  });
  testWidgets('isolates siblings, switches years and expands one installment', (
    tester,
  ) async {
    final family = Family();
    final late = Completer<FeeRow>();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: family,
        child: MaterialApp(
          home: FeesScreen(
            load: (id) => id == 'a' ? late.future : Future.value(data(id)),
          ),
        ),
      ),
    );
    family.select('b');
    await tester.pumpAndSettle();
    late.complete(data('a')..['academicYears'] = []);
    await tester.pumpAndSettle();
    expect(find.textContaining('Student b'), findsOneWidget);
    expect(find.text('new installment 1'), findsNothing);
    expect(find.text('old installment 1'), findsNothing);
    expect(find.text('₹700'), findsOneWidget);
    for (final i in [7, 8]) {
      final card = find.text('new installment $i');
      await tester.ensureVisible(card);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text('feeInstallmentAmount'), findsOneWidget);
    }
    final dropdown = find.byType(DropdownButton<String>);
    await tester.drag(find.byType(ListView), const Offset(0, 900));
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('old').last);
    await tester.pumpAndSettle();
    expect(find.text('old installment 1'), findsOneWidget);
    expect(find.text('new installment 7'), findsNothing);
    expect(find.text('₹700'), findsNothing);
  });
}
