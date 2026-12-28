import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:easy_localization/easy_localization.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:school_parent_app/models/fee_schedule.dart';
import 'package:school_parent_app/models/models.dart';
import 'package:school_parent_app/screens/fees_screen.dart';
import 'package:school_parent_app/state/app_state.dart';

class TestTranslations extends AssetLoader {
  final Map<String, dynamic> labels;
  TestTranslations(this.labels);
  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async => labels;
}

class Family extends ChangeNotifier implements AppState {
  @override
  int yearRevision = 0;
  @override
  bool yearUnavailable = false;
  void rollover() {
    yearRevision++;
    notifyListeners();
  }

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
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting();
  });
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
  for (final pending in [0, 500]) {
    testWidgets('unassigned current year with previous pending $pending', (
      tester,
    ) async {
      final response = data('a');
      response['academicYears'][0]['assigned'] = false;
      response['academicYears'][0]['summary']['totalBalance'] = 0;
      response['academicYears'][1]['summary']['totalBalance'] = 0;
      response['academicYears'][1]['summary']['pendingAmount'] = pending;
      response['installments'] = [
        row(1, year: 'old', balance: 0, pending: pending),
      ];
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: Family(),
          child: MaterialApp(home: FeesScreen(load: (_) async => response)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('feeUnassigned'), findsOneWidget);
      expect(
        find.text('feePrevious'),
        pending == 0 ? findsNothing : findsOneWidget,
      );
      expect(find.text('feeOutstanding'), findsNothing);
      if (pending > 0) expect(find.text('₹5'), findsOneWidget);
    });
  }
  testWidgets(
    'isolates siblings and shows older dues inline without a selector',
    (tester) async {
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
      await tester.drag(find.byType(ListView), const Offset(0, 900));
      await tester.pumpAndSettle();
      expect(find.byType(DropdownButton<String>), findsNothing);
      await tester.tap(find.text('feePrevious'));
      await tester.pumpAndSettle();
      expect(find.text('old installment 1'), findsOneWidget);
      expect(find.textContaining('Student b (new)'), findsOneWidget);
      expect(find.text('₹700'), findsOneWidget);
    },
  );
  for (final language in ['en', 'hi', 'mr']) {
    final labels =
        jsonDecode(
              File('assets/translations/$language.json').readAsStringSync(),
            )
            as FeeRow;
    testWidgets(
      'localized fees and confirmed-only Download at phone width: $language',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(340, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final locale = Locale(language);
        final response = data('a');
        response['recentTransactions'] = [
          for (final status in ['cleared', 'pending', 'bounced', 'cancelled'])
            {
              'id': status,
              'paymentMode': 'cheque',
              'receiptStatus': 'active',
              'chequeStatus': status,
              'status': ['bounced', 'cancelled'].contains(status)
                  ? 'cancelled'
                  : 'recorded',
              'pdfReady': true,
              'receiptId': status,
              'paymentDate': '2026-06-10',
              'academicYearId': 'old',
              'amountPaid': 12500000,
              'feeAcademicYearName': '2025–26',
              'receiptNumber': 'R/2627/45',
            },
        ];
        await tester.pumpWidget(
          EasyLocalization(
            path: 'assets/translations',
            supportedLocales: [locale],
            startLocale: locale,
            saveLocale: false,
            assetLoader: TestTranslations(labels),
            child: Builder(
              builder: (context) => MaterialApp(
                locale: context.locale,
                supportedLocales: context.supportedLocales,
                localizationsDelegates: context.localizationDelegates,
                home: ChangeNotifierProvider<AppState>.value(
                  value: Family(),
                  child: FeesScreen(load: (_) async => response),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(labels['feePrevious']), findsOneWidget);
        await tester.tap(find.text("${labels['feeHistory']} (4)"));
        await tester.pumpAndSettle();
        for (final key in [
          'payPending',
          'payConfirmed',
          'payBounced',
          'payCancelled',
          'download',
        ]) {
          expect(find.text(labels[key]), findsOneWidget);
        }
        expect(find.textContaining('2025–26'), findsNWidgets(4));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
