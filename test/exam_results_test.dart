import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_parent_app/models/marksheet.dart';
import 'package:school_parent_app/screens/exam_results_screen.dart';

Marksheet sheet(
  String name, {
  String year = '2026-27',
  String value = '0',
  bool gradesOnly = false,
}) => Marksheet.fromJson({
  'id': name,
  'name': name,
  'year': year,
  'className': 'Class 3',
  'section': 'A',
  'publishedAt': '2026-12-20T02:00:00Z',
  'subjects': [
    if (!gradesOnly) ...[
      {'name': 'English', 'value': value, 'maximum': 50, 'passMark': 15},
      {'name': 'Maths', 'value': '19.15', 'maximum': 20, 'passMark': null},
    ],
    {'name': 'Art', 'value': 'A', 'maximum': null, 'passMark': null},
  ],
});
Widget page(String id, Future<List<Marksheet>> Function(String) load) =>
    MaterialApp(
      home: Scaffold(
        body: PublishedResults(studentId: id, load: load, translate: (s) => s),
      ),
    );

void main() {
  test(
    'numeric totals exclude grade-only subjects, preserve zero and distinguish absence',
    () {
      expect(sheet('Term').total, '19.15 / 70');
      expect(sheet('Term', value: '12.35').total, '31.5 / 70');
      expect(sheet('Term', value: 'Absent').total, isNull);
      expect(sheet('Term', gradesOnly: true).total, isNull);
      expect(sheet('Term').subjects.first.belowPass, isTrue);
      expect(sheet('Term', value: 'Absent').subjects.first.belowPass, isFalse);
    },
  );
  testWidgets(
    'displays only selected year with most recent marksheet expanded',
    (tester) async {
      await tester.pumpWidget(
        page(
          'child',
          (id) async => [
            sheet('Term 2'),
            sheet('Term 1'),
            sheet('Final', year: '2025-26', value: 'Absent'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0 / 50'), findsOneWidget);
      expect(find.text('resultBelowPass'), findsOneWidget);
      expect(find.text('19.15 / 70'), findsOneWidget);
      expect(find.text('Final'), findsNothing);
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('2025-26').last);
      await tester.pumpAndSettle();
      expect(find.text('Final'), findsOneWidget);
      expect(find.text('absent'), findsOneWidget);
      expect(find.text('resultNoTotal'), findsOneWidget);
      expect(find.text('Term 2'), findsNothing);
    },
  );
  testWidgets('late responses cannot display another child’s results', (
    tester,
  ) async {
    final first = Completer<List<Marksheet>>();
    await tester.pumpWidget(page('first', (id) => first.future));
    await tester.pumpWidget(page('second', (id) async => [sheet(id)]));
    await tester.pumpAndSettle();
    first.complete([sheet('first')]);
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    expect(find.text('first'), findsNothing);
    await tester.pumpWidget(page('third', (id) async => []));
    await tester.pumpAndSettle();
    expect(find.text('second'), findsNothing);
    expect(find.text('examResultsEmpty'), findsOneWidget);
  });
  testWidgets('retries failed fetch without showing unpublished placeholders', (
    tester,
  ) async {
    int count = 0;
    await tester.pumpWidget(
      page('child', (id) async {
        if (count++ == 0) throw Exception('offline');
        return [sheet('Published', gradesOnly: true)];
      }),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('resultRetry'));
    await tester.pumpAndSettle();
    expect(find.text('Published'), findsOneWidget);
    expect(find.text('Art'), findsOneWidget);
    expect(find.text('resultTotal'), findsNothing);
  });
}
