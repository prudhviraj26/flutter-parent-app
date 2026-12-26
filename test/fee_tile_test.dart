import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:school_parent_app/models/fee_tile.dart';
import 'package:school_parent_app/screens/home_screen.dart';

Map<String, dynamic> fees(
  String id, {
  int balance = 0,
  int pending = 0,
  List<String> dates = const [],
}) => {
  'studentId': id,
  'feeBreakdown': [
    {'id': 'account'},
  ],
  'summary': {'totalBalance': balance, 'pendingAmount': pending},
  'installments': [
    {'outstandingAmount': 0, 'dueDate': '2020-01-01'},
    for (final date in dates)
      {'paidAmount': 50, 'outstandingAmount': 10, 'dueDate': date},
  ],
};

void main() {
  test(
    'earliest unpaid installment across years wins, including partial payments',
    () {
      FeeTile tile(List<String> dates) => FeeTile.fromResponse(
        'a',
        fees('a', balance: dates.length * 10, pending: 20, dates: dates),
        now: DateTime.utc(2026, 1, 1),
      );
      expect(
        tile(['2026-02-01', '2026-01-01', '2024-12-31']).status,
        FeeStatus.overdue,
      );
      expect(tile(['2026-02-01', '2026-01-01']).status, FeeStatus.today);
      final next = tile(['2026-02-01', '2026-01-10']);
      expect(next.status, FeeStatus.upcoming);
      expect(next.date, DateTime.utc(2026, 1, 10));
      expect(tile(['2026-02-31']).status, FeeStatus.unavailable);
    },
  );

  test('date boundaries use midnight IST', () {
    final data = fees('a', balance: 10, dates: ['2026-01-01']);
    FeeStatus at(DateTime now) =>
        FeeTile.fromResponse('a', data, now: now).status;
    expect(at(DateTime.utc(2025, 12, 31, 18, 29)), FeeStatus.upcoming);
    expect(at(DateTime.utc(2025, 12, 31, 18, 30)), FeeStatus.today);
    expect(at(DateTime.utc(2026, 1, 1, 18, 30)), FeeStatus.overdue);
  });

  test('zero balance distinguishes clearance, pending and no account', () {
    expect(FeeTile.fromResponse('a', fees('a')).status, FeeStatus.cleared);
    expect(
      FeeTile.fromResponse('a', fees('a', pending: 5)).status,
      FeeStatus.pending,
    );
    expect(
      FeeTile.fromResponse('a', fees('a')..['feeBreakdown'] = []).status,
      FeeStatus.unavailable,
    );
  });

  test(
    'siblings, mismatched responses, failures, retries and logout stay isolated',
    () async {
      final cache = FeeTileCache();
      final late = Completer<Map<String, dynamic>>();
      final first = cache.refresh('a', late.future);
      await cache.refresh('b', Future.value(fees('b')));
      expect(cache.forChild('a').status, FeeStatus.unavailable);
      await cache.refresh('a', Future.value(fees('b')));
      expect(cache.forChild('a').status, FeeStatus.unavailable);
      await cache.refresh('a', Future.value(fees('a', pending: 10)));
      late.complete(fees('a'));
      await first;
      expect(cache.forChild('a').status, FeeStatus.pending);
      await cache.refresh('a', Future.error(Exception('offline')));
      expect(cache.forChild('a').status, FeeStatus.unavailable);
      expect(cache.forChild('b').status, FeeStatus.cleared);
      final loading = cache.refresh('b', Future.value(fees('b')));
      cache.clear();
      await loading;
      expect(cache.forChild('b').status, FeeStatus.unavailable);
    },
  );

  for (final language in ['en', 'hi', 'mr']) {
    final labels = jsonDecode(
      File('assets/translations/$language.json').readAsStringSync(),
    );
    testWidgets('one-line fee subtitles and overdue icon in $language', (
      tester,
    ) async {
      await initializeDateFormatting();
      for (final key in [
        'schoolFee',
        'feeOverdue',
        'feeDueToday',
        'feeDueDate',
        'feePaymentPending',
        'feeNoDues',
      ]) {
        final date = DateFormat(
          'd MMM',
          language,
        ).format(DateTime(2026, 1, 10));
        final label = (labels[key] as String).replaceFirst('{}', date);
        final warning = key == 'feeOverdue';
        for (final width in [96.0, 136.0]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Center(
                child: SizedBox(
                  width: width,
                  child: DashboardSubtitle(text: label, warning: warning),
                ),
              ),
            ),
          );
          expect(find.text(label), findsOneWidget);
          final badge = find.descendant(
            of: find.byType(DashboardSubtitle),
            matching: find.byType(DecoratedBox),
          );
          expect(badge, warning ? findsOneWidget : findsNothing);
          if (warning) {
            final box = tester.widget<DecoratedBox>(badge);
            expect((box.decoration as ShapeDecoration).color, Colors.white);
            final style = tester.widget<Text>(find.text(label)).style!;
            expect(style.color, const Color(0xFFB42318));
            expect(style.fontWeight, FontWeight.w600);
          }
          expect(
            find.byIcon(Icons.warning_amber_rounded),
            warning ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
        }
      }
    });
  }
}
