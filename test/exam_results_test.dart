import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:school_parent_app/models/models.dart' show Child;
import 'package:school_parent_app/state/app_state.dart';
import 'package:school_parent_app/models/marksheet.dart';
import 'package:school_parent_app/screens/exam_results_screen.dart';
import 'package:school_parent_app/services/parent_api_service.dart';

class ExamFamily extends ChangeNotifier implements AppState {
  @override
  int yearRevision = 0;
  @override
  bool yearUnavailable = false;
  void rollover() {
    yearRevision++;
    notifyListeners();
  }

  @override
  bool get examinationsEnabled => true;
  @override
  final children = [
    for (final name in ['Dhruv Singh', 'Anaya Singh'])
      Child(
        id: name,
        studentId: name,
        name: name,
        grade: 'Class 3 A',
        enrollmentNo: '',
        dob: '',
        gender: '',
        apaarId: '',
        penNo: '',
      ),
  ];
  @override
  Child get currentChild => children.first;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
        body: PublishedResults(
          studentId: id,
          load: (id) async => (year: '2026-27', timetables: <Map<String,dynamic>>[], results: await load(id)),
          translate: (s) => s,
        ),
      ),
    );

void main() {
  testWidgets(
    'exam results route supplies the API loader without an override',
    (tester) async {
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: ExamFamily(),
          child: MaterialApp(
            home: const SizedBox(),
            routes: {'/exam-results': (_) => const ExamResultsScreen()},
          ),
        ),
      );
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .pushNamed('/exam-results');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      final results = tester.widget<PublishedResults>(
        find.byType(PublishedResults),
      );
      expect(results.load, equals(ParentApiService.getExamResults));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('late exam results cannot overwrite the new academic year', (
    tester,
  ) async {
    final family = ExamFamily();
    final gate = Completer<void>();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: family,
        child: MaterialApp(
          home: ExamResultsScreen(
            load: (_) async {
              if (family.yearRevision == 0) {
                await gate.future;
                return (year: '2026-27', timetables: <Map<String,dynamic>>[], results: [sheet('Old')]);
              }
              return (year: '2027-28', timetables: <Map<String,dynamic>>[], results: [sheet('New')]);
            },
          ),
        ),
      ),
    );
    family.rollover();
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Old'), findsNothing);
    expect(find.text('New'), findsOneWidget);
  });

  testWidgets('header alone shows selected child and refreshes results', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var loads = 0;
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: ExamFamily(),
        child: MaterialApp(
          home: ExamResultsScreen(
            load: (id) async {
              expect(id, 'Dhruv Singh');
              return (year: '2026-27', timetables: <Map<String,dynamic>>[], results: [sheet('Exam ${++loads}')]);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text(' (2026-27)'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Dhruv Singh'), findsOneWidget);
    expect(find.byType(DropdownButton<String>), findsNothing);
    expect(find.textContaining('Class 3 · A'), findsNothing);
    await tester.tap(find.byTooltip('resultRefresh'));
    await tester.pumpAndSettle();
    expect(find.text('Exam 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('current year stays visible with a long name and no results', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final family = ExamFamily();
    family.children[0] = Child(
      id: "long",
      studentId: "long",
      name: "Aarav Chandrashekhar Kulkarni",
      grade: "Grade 1 A",
      enrollmentNo: "",
      dob: "",
      gender: "",
      apaarId: "",
      penNo: "",
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: family,
        child: MaterialApp(
          home: ExamResultsScreen(
            load: (_) async => (year: '2027-28', timetables: <Map<String,dynamic>>[], results: <Marksheet>[]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(' (2027-28)'), findsOneWidget);
    expect(find.text('examResultsEmpty'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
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
  testWidgets('all current exams start collapsed without a year selector', (
    tester,
  ) async {
    await tester.pumpWidget(
      page(
        'child',
        (id) async => [
          sheet('Term 2'),
          sheet('Term 1'),
          sheet('Final', value: 'Absent'),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Term 1'), findsOneWidget);
    expect(find.text('0 / 50'), findsNothing);
    await tester.tap(find.text('Term 2'));
    await tester.pumpAndSettle();
    expect(find.text('0 / 50'), findsOneWidget);
    expect(find.text('resultBelowPass'), findsOneWidget);
    expect(find.text('19.15 / 70'), findsOneWidget);
    expect(find.byType(DropdownButton<String>), findsNothing);
    expect(find.text('absent'), findsNothing);
    await tester.tap(find.text('Final'));
    await tester.pumpAndSettle();
    expect(find.text('absent'), findsOneWidget);
    expect(find.text('resultNoTotal'), findsOneWidget);
    expect(find.text('Term 2'), findsOneWidget);
  });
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
    expect(find.text('Art'), findsNothing);
    await tester.tap(find.text('Published'));
    await tester.pumpAndSettle();
    expect(find.text('Art'), findsOneWidget);
    expect(find.text('resultTotal'), findsNothing);
  });
}
