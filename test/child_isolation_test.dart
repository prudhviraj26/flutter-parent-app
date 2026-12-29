import 'package:school_parent_app/services/media_cache.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:school_parent_app/screens/library_screen.dart';
import 'package:school_parent_app/services/api_service.dart';
import 'package:school_parent_app/services/notification_navigation_service.dart';
import 'package:school_parent_app/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Gate {
  final started = Completer<void>();
  final release = Completer<void>();
}

class _Server {
  final gates = <String, _Gate>{};
  final calls = <String>[];
  final batches = <List<String>>[];
  final feedQueries = <Map<String, String>>[];
  http.Response Function(http.Request)? chatResponse;
  String? attachment;
  final failures = <String>{};
  final interrupted = <String>{};
  bool expired = false;
  var children = ['A', 'B', 'C'];
  String event = '';
  String? activeYear = 'year';
  String calendarSchool = 'school';
  String calendarStart = '2026-04-01T00:00:00.000Z';
  _Gate hold(String suffix) => gates[suffix] = _Gate();

  Future<http.Response> respond(http.Request r) async {
    final path = r.url.path;
    calls.add(path);
    if (path.endsWith('/broadcasts')) feedQueries.add(r.url.queryParameters);
    final name = event;
    for (final suffix in gates.keys.toList()) {
      if (!path.endsWith(suffix)) continue;
      final gate = gates.remove(suffix)!;
      gate.started.complete();
      await gate.release.future;
    }
    if (interrupted.any(path.endsWith)) {
      throw const SocketException('Interrupted');
    }
    http.Response ok(Object data) => http.Response(jsonEncode(data), 200);
    if (chatResponse != null && path.endsWith('/chat/messages')) {
      return chatResponse!(r);
    }
    if (path.endsWith('/academic-years')) {
      return ok([
        if (activeYear != null)
          {
            'id': activeYear,
            'name': '2026-27',
            'isCurrent': true,
            'status': 'active',
            'schoolId': calendarSchool,
            'startDate': calendarStart,
            'endDate': '2027-03-31T00:00:00.000Z',
          },
        {'id': 'planned', 'isCurrent': false, 'status': 'planned'},
      ]);
    }
    if (path.endsWith('/holidays')) return ok([]);
    if (path.endsWith('/broadcasts/read')) {
      batches.add((jsonDecode(r.body)['ids'] as List).cast<String>());
      return ok({'success': true});
    }
    if (path.endsWith('/my-books')) {
      return ok([
        {'bookTitle': 'Book ${r.url.queryParameters['studentId']}'},
      ]);
    }
    if (path.endsWith('/login')) {
      return ok({
        'accessToken': 'second',
        'refreshToken': 'new',
        'user': {'id': 'other', 'role': 'parent', 'schoolId': 'school'},
      });
    }
    if (path.endsWith('/me')) {
      if (expired) return http.Response('{"message":"Session expired"}', 401);
      return ok({
        'id': children.contains('D') ? 'other' : 'parent',
        'schoolId': 'school',
        'children': [
          for (final id in children)
            {
              'id': id,
              'fullName': id,
              'className': 'Grade 1',
              'sectionName': id,
            },
        ],
      });
    }
    final id = r.url.pathSegments
        .skipWhile((p) => p != 'children')
        .skip(1)
        .firstOrNull;
    if (failures.contains(id)) throw const SocketException('Offline');
    final empty = id == 'C';
    return switch (r.url.pathSegments.last) {
      'attendance' => ok({
        'studentId': id,
        'month': int.tryParse(r.url.queryParameters['month'] ?? '') ?? 12,
        'year': int.tryParse(r.url.queryParameters['year'] ?? '') ?? 2026,
        'summary': {
          'absent': 0,
          'present': empty
              ? 0
              : id == 'A'
              ? 1
              : 2,
        },
        'records': [],
      }),
      'teachers' => ok({
        'teachers': [
          if (!empty)
            {'id': 'shared', 'name': 'Teacher $id', 'isClassTeacher': true},
        ],
      }),
      'events' => ok([
        if (!empty)
          {'id': 'event$id', 'title': '$id$name', 'startDate': '2026-12-01'},
      ]),
      'gallery' => ok([
        if (!empty) {'id': 'album$id', 'title': '$id', 'photos': []},
      ]),
      'health' => ok({'studentId': id, 'allergies': '$id'}),
      'broadcasts' => ok({
        'sync': {
          'scope':
              '$activeYear/2026-04-01T00:00:00.000Z/2027-03-31T00:00:00.000Z',
          'checkpoint': '2026-07-01T00:00:00.000Z',
          'revision': 'feed.reads',
          'full': true,
        },
        'notices': [
          if (!empty) ...[
            {
              'publishedAt': '2026-07-01T00:00:00Z',
              'date': '2026-07-01',
              'id': 'school',
              if (attachment != null)
                'attachments': [
                  {'readUrl': attachment},
                ],
              'title': 'School',
            },
            {
              'publishedAt': '2026-07-01T00:00:00Z',
              'date': '2026-07-01',
              'id': 'class$id',
              'title': 'Class $id',
            },
          ],
        ],
        'classUpdates': [
          if (!empty)
            {
              'publishedAt': '2026-07-01T00:00:00Z',
              'date': '2026-07-01',
              'id': 'update$id',
              'title': '$id',
            },
        ],
      }),
      'chat' => ok({
        'threadId': 'thread$id',
        'teacherId': 'shared',
        'messages': [],
        'parentUnreadCount': 3,
      }),
      'messages' => ok({
        'messages': [
          {'id': 'message$id', 'sender': 'teacher', 'text': '$id'},
        ],
      }),
      _ => ok({}),
    };
  }
}

Future<void> until(bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('parent-isolation-');
    messenger.setMockMethodCallHandler(channel, (_) async => temp.path);
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Parent',
      packageName: 'test.parent',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'veyho_parent_user': jsonEncode({
        'userId': 'parent',
        'mobile': '9999999999',
        'role': 'parent',
        'loggedIn': true,
      }),
    });
  });
  tearDown(() async {
    await MediaCache.pendingWrites;
    messenger.setMockMethodCallHandler(channel, null);
    await temp.delete(recursive: true);
  });

  void scenario(String label, Future<void> Function(AppState, _Server) check) {
    test(label, () async {
      final api = _Server();
      await http.runWithClient(() async {
        final state = AppState();
        await state.ensureInitialized();
        await until(() => state.events.isNotEmpty);
        await state.syncLiveData();
        try {
          await check(state, api);
        } finally {
          state.dispose();
        }
      }, () => MockClient(api.respond));
    });
  }

  scenario(
    'year rollover drops delayed events and never selects planning year',
    (s, api) async {
      await s.fetchAcademicYearsAndHolidays(yearId: 'planned');
      expect(s.selectedAcademicYearId, 'year');
      expect(s.allowsMonth(2026, 3), isFalse);
      expect(s.allowsMonth(2027, 3), isTrue);
      expect(s.allowsMonth(2027, 4), isFalse);
      final gate = api.hold('/A/events');
      final old = s.fetchEvents('A');
      await gate.started.future;
      api.activeYear = 'next';
      api.event = ' new';
      await s.fetchAcademicYearsAndHolidays();
      await until(() => s.events.isNotEmpty);
      await s.syncLiveData();
      gate.release.complete();
      await old;
      expect(s.events.single.title, 'A new');
      expect(s.selectedAcademicYearId, 'next');
    },
  );

  scenario(
    'offline error keeps verified scope, confirmed absence survives restart',
    (s, api) async {
      await s.fetchAcademicYearsAndHolidays();
      api.interrupted.add('/academic-years');
      await s.fetchAcademicYearsAndHolidays();
      expect(s.selectedAcademicYearId, 'year');
      api.interrupted.clear();
      api.activeYear = null;
      await s.fetchAcademicYearsAndHolidays();
      expect(s.yearUnavailable, isTrue);
      expect(s.selectedAcademicYearId, isNull);
      expect(s.events, isEmpty);
      expect(s.albums, isEmpty);
      expect(s.notices, isEmpty);
      api.interrupted.add('/me');
      final restored = AppState();
      await restored.ensureInitialized();
      expect(restored.yearUnavailable, isTrue);
      expect(restored.notices, isEmpty);
      expect(restored.albums, isEmpty);
      restored.dispose();
    },
  );

  for (final invalid in ['foreign', 'invalid date', 'reversed']) {
    scenario('reject $invalid calendar without requesting holidays', (
      s,
      api,
    ) async {
      if (invalid == 'foreign') api.calendarSchool = 'other';
      if (invalid == 'invalid date') api.calendarStart = '2026-02-31';
      if (invalid == 'reversed') api.calendarStart = '2028-04-01';
      api.calls.clear();
      await s.fetchAcademicYearsAndHolidays();
      expect(s.yearUnavailable, isTrue);
      expect(s.selectedAcademicYearId, isNull);
      expect(api.calls.where((p) => p.endsWith('/holidays')), isEmpty);
    });
  }

  for (final status in [200, 401]) {
    test('old refresh ($status) cannot replace or erase a new login', () async {
      await ApiService.saveTokens(accessToken: 'first', refreshToken: 'old');
      final gate = _Gate();
      await http.runWithClient(
        () async {
          final previous = ApiService.refreshTokenSilently();
          await gate.started.future;
          await ApiService.clearTokens();
          await ApiService.saveTokens(
            accessToken: 'second',
            refreshToken: 'new',
          );
          gate.release.complete();
          expect(await previous, isFalse);
          expect(await ApiService.getToken(), 'second');
          expect(await ApiService.getRefreshToken(), 'new');
        },
        () => MockClient((r) async {
          gate.started.complete();
          await gate.release.future;
          return http.Response(
            jsonEncode({
              'accessToken': 'stale',
              'message': 'session expired or revoked',
            }),
            status,
          );
        }),
      );
    });
  }

  test(
    'a late 401 cannot retry a child request under the next login',
    () async {
      await ApiService.saveTokens(accessToken: 'first', refreshToken: 'old');
      final gate = _Gate();
      var calls = 0;
      await http.runWithClient(
        () async {
          final request = ApiService.get('/parent/children/A/events');
          await gate.started.future;
          await ApiService.saveTokens(
            accessToken: 'second',
            refreshToken: 'new',
          );
          gate.release.complete();
          await expectLater(request, throwsA(anything));
          expect(calls, 1);
        },
        () => MockClient((r) async {
          calls++;
          if (calls == 1) {
            gate.started.complete();
            await gate.release.future;
          }
          return http.Response('{}', 401);
        }),
      );
    },
  );

  scenario(
    'different login on the same device cannot inherit reads or children',
    (s, api) async {
      await s.markNoticeAsRead('school');
      final gate = api.hold('/A/events');
      final old = s.fetchEvents('A');
      await gate.started.future;
      await s.logout();
      api.children = ['D'];
      expect(await s.login('8888888888', 'test'), isTrue);
      gate.release.complete();
      await old;
      expect(s.receiptOwner, 'other');
      expect(s.currentChild.id, 'D');
      expect(s.events.single.title, 'D');
      expect(s.isNoticeRead('school'), isFalse);
      expect(s.resolveChildId('A'), isNull);
    },
  );

  test('fresh offline start retries after reconnecting', () async {
    final api = _Server()..failures.add('A');
    await http.runWithClient(() async {
      final s = AppState();
      await s.ensureInitialized();
      await s.fetchLiveProfile(silent: true);
      expect(s.notices, isEmpty);
      expect(s.classUpdates, isEmpty);
      api.failures.clear();
      await s.syncChildBroadcasts('A');
      expect(s.notices.map((n) => n.id), unorderedEquals(['classA', 'school']));
      expect(s.classUpdates.single.id, 'updateA');
      s.dispose();
    }, () => MockClient(api.respond));
  });

  scenario(
    'offline restart restores only the selected child communication and albums',
    (s, api) async {
      await s.switchToChildById('B');
      await until(() => s.events.isNotEmpty);
      await s.syncLiveData();
      api.failures.add('B');
      final restored = AppState();
      try {
        await restored.ensureInitialized();
        expect(restored.currentChild.id, 'B');
        expect(restored.albums.single.title, 'B');
        expect(
          restored.notices.map((n) => n.id),
          unorderedEquals(['classB', 'school']),
        );
        expect(restored.classUpdates.single.id, 'updateB');
        expect(restored.events, isEmpty);
        expect(restored.attendance.summary.present, 0);
        expect(restored.teachers, isEmpty);
      } finally {
        restored.dispose();
      }
    },
  );

  testWidgets(
    'notification targets must be linked and switch before navigation',
    (tester) async {
      final api = _Server();
      final state = await tester.runAsync(
        () => http.runWithClient(() async {
          final s = AppState();
          await s.ensureInitialized();
          await until(() => s.events.isNotEmpty);
          await s.syncLiveData();
          return s;
        }, () => MockClient(api.respond)),
      );
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state!,
          child: MaterialApp(
            navigatorKey: NotificationNavigationService.navigatorKey,
            home: const Text('home'),
            routes: {
              '/events': (context) =>
                  Text('events ${context.watch<AppState>().currentChild.id}'),
            },
          ),
        ),
      );
      Future<void> tap(String id) async {
        await tester.runAsync(
          () => http.runWithClient(() async {
            await NotificationNavigationService.handleNotificationPayload({
              'type': 'events',
              'studentId': id,
            });
            if (id == 'B') await until(() => state.events.isNotEmpty);
            await state.syncLiveData();
          }, () => MockClient(api.respond)),
        );
        await tester.pumpAndSettle();
      }

      await tap('unknown');
      expect(find.text('home'), findsOneWidget);
      expect(state.currentChild.id, 'A');
      await tap('B');
      expect(find.text('events B'), findsOneWidget);
      expect(state.events.single.title, 'B');
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    },
  );

  test('a valid refresh still retries with the renewed token', () async {
    await ApiService.saveTokens(accessToken: 'expired', refreshToken: 'valid');
    var count = 0;
    await http.runWithClient(
      () async {
        expect(await ApiService.get('/parent/me'), {'id': 'parent'});
        expect(count, 3);
      },
      () => MockClient((r) async {
        count++;
        if (r.url.path.endsWith('/refresh')) {
          return http.Response('{"accessToken":"renewed"}', 200);
        }
        return r.headers['Authorization'] == 'Bearer renewed'
            ? http.Response('{"id":"parent"}', 200)
            : http.Response('{}', 401);
      }),
    );
  });

  testWidgets('library ignores a late loan list after a child switch', (
    tester,
  ) async {
    final api = _Server();
    final state = await tester.runAsync(
      () => http.runWithClient(() async {
        final s = AppState();
        await s.ensureInitialized();
        await until(() => s.events.isNotEmpty);
        await s.syncLiveData();
        return s;
      }, () => MockClient(api.respond)),
    );
    final gate = api.hold('/my-books');
    await http.runWithClient(() async {
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state!,
          child: const MaterialApp(home: LibraryScreen()),
        ),
      );
      await tester.pump();
      expect(gate.started.isCompleted, isTrue, reason: api.calls.toString());
      await tester.runAsync(
        () => http.runWithClient(() async {
          await state.switchToChildById('B');
          await until(() => state.events.isNotEmpty);
          await state.syncLiveData();
        }, () => MockClient(api.respond)),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('Book B'), findsOneWidget);
      gate.release.complete();
      await tester.pumpAndSettle();
      expect(find.text('Book A'), findsNothing);
      expect(find.text('Book B'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    }, () => MockClient(api.respond));
  });

  Future<void> pull(AppState s) => s.syncLiveData(force: true);

  test(
    'refresh: splash timeout keeps one profile request through startup',
    () async {
      final api = _Server();
      final gate = api.hold('/me');
      await ApiService.saveTokens(
        accessToken: 'access',
        refreshToken: 'refresh',
      );
      await http.runWithClient(
        () async {
          final state = AppState();
          try {
            await state.ensureInitialized();
            await gate.started.future;
            final result = await state.bootstrapAuth();
            expect(result, AuthBootstrapResult.authenticated);
            final resume = state.syncLiveData();
            gate.release.complete();
            await resume;
            expect(api.calls.where((p) => p.endsWith('/me')), hasLength(1));
            expect(
              api.calls.where((p) => p.contains('/children/A/')),
              hasLength(7),
            );
            expect(state.events.single.title, 'A');
          } finally {
            if (!gate.release.isCompleted) gate.release.complete();
            state.dispose();
          }
        },
        () => MockClient((r) async {
          if (r.url.path.endsWith('/auth/refresh')) {
            return http.Response('{"accessToken":"renewed"}', 200);
          }
          return api.respond(r);
        }),
      );
    },
  );

  scenario('refresh: overlapping profile and resume share a profile', (
    s,
    api,
  ) async {
    api.calls.clear();
    final gate = api.hold('/me');
    final first = s.fetchLiveProfile(silent: true);
    await gate.started.future;
    final resumed = s.syncLiveData();
    final manual = pull(s);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    gate.release.complete();
    await Future.wait([first, resumed, manual]);
    expect(api.calls, hasLength(8));
    expect(api.calls.where((p) => p.endsWith('/me')), hasLength(1));
    expect(s.isLoadingLive, isFalse);
  });

  scenario('refresh: slow child switch and home load share the dashboard', (
    s,
    api,
  ) async {
    api.calls.clear();
    final gate = api.hold('/B/events');
    await s.switchToChildById('B');
    await gate.started.future;
    var finished = false;
    final home = s.fetchLiveChildData('B').then((_) {
      finished = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final early = finished;
    gate.release.complete();
    await home;
    await until(() => s.events.isNotEmpty);
    expect(api.calls, hasLength(7));
    expect(early, isFalse);
  });

  scenario('refresh: interrupted attendance does not repeat all seven calls', (
    s,
    api,
  ) async {
    api.calls.clear();
    api.interrupted.add('/B/attendance');
    await s.switchToChildById('B');
    await until(() => s.events.isNotEmpty);
    api.calls.clear();
    await pull(s);
    expect(api.calls, hasLength(8));
    expect(s.events.single.title, 'B');
    api.interrupted.clear();
    await pull(s);
    expect(s.attendance.summary.present, 2);
  });

  scenario('refresh: a fresh pull bypasses the automatic cooldown', (
    s,
    api,
  ) async {
    api.calls.clear();
    api.event = ' updated';
    await pull(s);
    expect(api.calls, hasLength(8));
    expect(s.events.single.title, 'A updated');
  });

  scenario('refresh: three callers wait for the same slow manual refresh', (
    s,
    api,
  ) async {
    api.calls.clear();
    final gate = api.hold('/A/events');
    final first = pull(s);
    await gate.started.future;
    final second = pull(s);
    final resume = s.syncLiveData();
    final visible = s.isLoadingLive;
    gate.release.complete();
    await Future.wait([first, second, resume]);
    expect(visible, isTrue);
    expect(s.isLoadingLive, isFalse);
    expect(api.calls.toSet(), hasLength(8));
    expect(api.calls, hasLength(8));
    await s.syncLiveData();
    expect(api.calls, hasLength(8));
    await pull(s);
    expect(api.calls, hasLength(16));
  });

  scenario('refresh: a dashboard slower than the cooldown runs just once', (
    s,
    api,
  ) async {
    api.calls.clear();
    final gate = api.hold('/A/events');
    final first = pull(s);
    await gate.started.future;
    await Future<void>.delayed(const Duration(milliseconds: 5050));
    final joined = s.fetchLiveChildData('A');
    gate.release.complete();
    await Future.wait([first, joined]);
    expect(api.calls, hasLength(8));
  });

  scenario('refresh: a new child does not wait for a previous dashboard', (
    s,
    api,
  ) async {
    final gate = api.hold('/A/events');
    final a = pull(s);
    await gate.started.future;
    try {
      await s.switchToChildById('B');
      await pull(s).timeout(const Duration(seconds: 3));
      expect(s.events.single.title, 'B');
      expect(s.isLoadingLive, isFalse);
    } finally {
      gate.release.complete();
      await a;
    }
    expect(s.currentChild.id, 'B');
    expect(s.events.single.title, 'B');
  });

  scenario(
    'refresh: interrupted modules keep their own data while others update',
    (s, api) async {
      api.interrupted.addAll([
        '/A/attendance',
        '/A/gallery',
        '/A/teachers',
        '/me',
      ]);
      api.event = ' live';
      await pull(s);
      expect(s.attendance.summary.present, 1);
      expect(s.albums.single.title, 'A');
      expect(s.teachers.single.name, 'Teacher A');
      expect(s.events.single.title, 'A live');
      expect(s.isLoadingLive, isFalse);
      api.interrupted.clear();
      api.event = ' restored';
      await pull(s);
      expect(s.events.single.title, 'A restored');
    },
  );

  scenario('refresh: expired profile does not start a child batch', (
    s,
    api,
  ) async {
    api.calls.clear();
    api.expired = true;
    await pull(s);
    expect(api.calls.where((p) => p.contains('/children/')), isEmpty);
    expect(s.isLoadingLive, isFalse);
    api.expired = false;
    await pull(s);
    expect(api.calls.where((p) => p.contains('/children/')), hasLength(7));
  });

  scenario('refresh: logout separates old waiters from a new login', (
    s,
    api,
  ) async {
    final gate = api.hold('/me');
    final first = pull(s);
    await gate.started.future;
    final joined = pull(s);
    try {
      await s.logout();
      api.children = ['D'];
      expect(
        await s.login('8888888888', 'test').timeout(const Duration(seconds: 3)),
        isTrue,
      );
      expect(s.currentChild.id, 'D');
      expect(s.events.single.title, 'D');
    } finally {
      gate.release.complete();
      await Future.wait([first, joined]);
    }
    expect(s.events.single.title, 'D');
    expect(s.isLoadingLive, isFalse);
  });

  void blank(AppState s) {
    expect(s.teachers, isEmpty);
    expect(s.events, isEmpty);
    expect(s.attendance.summary.present, 0);
    expect(s.albums, isEmpty);
    expect(s.notices, isEmpty);
    expect(s.classUpdates, isEmpty);
  }

  scenario(
    'first switch never shows siblings while pending, offline or legitimately empty',
    (s, api) async {
      expect(s.currentChild.id, 'A');
      expect(s.teachers.single.name, 'Teacher A');
      expect(s.attendance.summary.present, 1);
      expect(s.albums.single.title, 'A');
      expect(s.getChildHealthRecord('A').allergies, 'A');
      final gate = api.hold('/B/events');
      api.failures.add('B');
      await s.switchToChildById('B');
      await gate.started.future;
      blank(s);
      expect(s.getChildHealthRecord('B').allergies, isNot('A'));
      gate.release.complete();
      await s.fetchLiveChildData('B', force: true);
      blank(s);
      await s.switchToChildById('C');
      await s.fetchLiveChildData('C', force: true);
      blank(s);
      await s.switchToChildById('A');
      expect(s.events.single.title, 'A');
      expect(s.attendance.summary.present, 1);
    },
  );

  scenario(
    'late refresh cannot clear the new child spinner or replace newer data',
    (s, api) async {
      final a = api.hold('/A/events');
      final first = s.fetchEvents('A');
      await a.started.future;
      await s.switchToChildById('B');
      expect(s.isEventsLoading, isFalse);
      await until(() => s.events.isNotEmpty);
      await s.syncLiveData();
      final b = api.hold('/B/events');
      final second = s.fetchEvents('B');
      await b.started.future;
      a.release.complete();
      await first;
      expect(s.isEventsLoading, isTrue);
      expect(s.events.single.title, 'B');
      api.event = ' new';
      await s.fetchEvents('B');
      b.release.complete();
      await second;
      expect(s.events.single.title, 'B new');
      expect(s.isEventsLoading, isFalse);
    },
  );

  scenario('A to B to A with delayed dashboard and newer explicit refresh', (
    s,
    api,
  ) async {
    final gate = api.hold('/A/events');
    final old = s.fetchLiveChildData('A', force: true);
    await gate.started.future;
    await s.switchToChildById('B');
    await until(() => s.events.isNotEmpty);
    expect(s.attendance.summary.present, 2);
    await s.switchToChildById('A');
    api.event = ' new';
    await s.fetchEvents('A');
    gate.release.complete();
    await old;
    expect(s.events.single.title, 'A new');
    expect(
      (await SharedPreferences.getInstance()).getString(
        'veyho_active_child_id',
      ),
      'A',
    );
  });

  scenario('read batches stay within the visible child and selected tab', (
    s,
    api,
  ) async {
    await s.markNoticeAsRead('classB');
    await s.markAllNoticesAsRead();
    await until(() => api.batches.isNotEmpty);
    expect(api.batches.single, unorderedEquals(['school', 'classA']));
    expect(s.unreadNoticesCount, 0);
    expect(s.unreadClassUpdatesCount, 1);
    await s.markAllClassUpdatesAsRead();
    await until(() => api.batches.length == 2);
    expect(api.batches.last, ['updateA']);
    expect(s.unreadClassUpdatesCount, 0);
  });

  scenario('offline local reads retry on the next eligible sync', (
    s,
    api,
  ) async {
    api.interrupted.add('/broadcasts/read');
    await s.markNoticeAsRead('classA');
    await until(() => api.calls.any((p) => p.endsWith('/broadcasts/read')));
    expect(s.isNoticeRead('classA'), isTrue);
    expect(api.batches, isEmpty);
    api.interrupted.clear();
    await s.syncChildBroadcasts('A');
    await until(() => api.batches.isNotEmpty);
    expect(api.batches.single, ['classA']);
  });

  scenario(
    'manual pulls send a revision, never a signed URL, and recover uncertain links',
    (s, api) async {
      api.attachment =
          'https://storage.test/doc?se=2026-08-04T02%3A00%3A00Z&sig=secret';
      await s.syncChildBroadcasts('A', forceFull: true);
      await s.syncChildBroadcasts('A', manual: true);
      final q = api.feedQueries.last;
      expect(q['revision'], 'feed.reads');
      expect(q['linksExpireAt'], '2026-08-04T02:00:00.000Z');
      expect(q.toString(), isNot(contains('secret')));
      api.attachment = 'https://storage.test/unsigned';
      await s.syncChildBroadcasts('A', forceFull: true);
      await s.syncChildBroadcasts('A', manual: true);
      expect(api.feedQueries.last, {'syncScope': 'full'});
      await s.syncChildBroadcasts('A', forceFull: true, targetId: 'school');
      expect(api.feedQueries.last, {'syncScope': 'full'});
    },
  );

  scenario('both tabs wait for one manual pull and a later pull starts fresh', (
    s,
    api,
  ) async {
    api.calls.clear();
    final gate = api.hold('/A/broadcasts');
    final first = s.syncChildBroadcasts('A', manual: true);
    await gate.started.future;
    var finished = false;
    final second = s.syncChildBroadcasts('A', manual: true).then((_) {
      finished = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    expect(api.calls.where((p) => p.endsWith('/A/broadcasts')), hasLength(1));
    gate.release.complete();
    await Future.wait([first, second]);
    expect(s.isNoticesLoading, isFalse);
    await s.fetchNotices('A', forceFull: true);
    expect(api.calls.where((p) => p.endsWith('/A/broadcasts')), hasLength(2));
  });

  scenario(
    'visible refresh joins a silent sync and a sibling stays independent',
    (s, api) async {
      api.calls.clear();
      final gate = api.hold('/A/broadcasts');
      final first = s.syncChildBroadcasts('A', silent: true);
      await gate.started.future;
      expect(s.isNoticesLoading, isFalse);
      final second = s.fetchClassUpdates('A');
      expect(s.isClassUpdatesLoading, isTrue);
      await s.fetchNotices('B');
      expect(api.calls.where((p) => p.endsWith('/A/broadcasts')), hasLength(1));
      expect(api.calls.where((p) => p.endsWith('/B/broadcasts')), hasLength(1));
      gate.release.complete();
      await Future.wait([first, second]);
      expect(s.isClassUpdatesLoading, isFalse);
    },
  );

  scenario('targeted push refresh supersedes an earlier full request', (
    s,
    api,
  ) async {
    api.calls.clear();
    final gate = api.hold('/A/broadcasts');
    final first = s.fetchNotices('A', forceFull: true);
    await gate.started.future;
    await s.syncChildBroadcasts('A', forceFull: true, targetId: 'new');
    expect(api.calls.where((p) => p.endsWith('/A/broadcasts')), hasLength(2));
    gate.release.complete();
    await first;
  });

  scenario('failed shared refresh releases waiters and allows a retry', (
    s,
    api,
  ) async {
    api.calls.clear();
    final gate = api.hold('/A/broadcasts');
    final first = s.fetchNotices('A');
    await gate.started.future;
    final second = s.fetchClassUpdates('A');
    api.failures.add('A');
    gate.release.complete();
    await Future.wait([first, second]);
    expect(s.isNoticesLoading, isFalse);
    expect(s.classUpdates.single.id, 'updateA');
    api.failures.clear();
    await s.fetchNotices('A');
    expect(api.calls.where((p) => p.endsWith('/A/broadcasts')), hasLength(2));
  });

  scenario('concurrent dashboard and screen reads share health and events', (
    s,
    api,
  ) async {
    api.calls.clear();
    final health = api.hold('/A/health');
    final events = api.hold('/A/events');
    final pending = [
      s.fetchChildHealth('A', silent: true),
      s.fetchEvents('A', automatic: true, silent: true),
    ];
    await Future.wait([health.started.future, events.started.future]);
    pending.add(s.fetchChildHealth('A'));
    pending.add(s.fetchEvents('A', automatic: true));
    health.release.complete();
    events.release.complete();
    await Future.wait(pending);
    for (final suffix in ['/A/health', '/A/events']) {
      expect(api.calls.where((p) => p.endsWith(suffix)), hasLength(1));
    }
  });

  test('only eligible transient reads retry once', () async {
    var calls = 0;
    var status = 503;
    var headers = <String, String>{};
    await http.runWithClient(
      () async {
        const path = '/parent/children/A/events';
        await expectLater(ApiService.get(path), throwsA(isA<ApiFailure>()));
        expect(calls, 2);
        await expectLater(
          ApiService.post(path, {}),
          throwsA(isA<ApiFailure>()),
        );
        expect(calls, 3);
        headers = {'retry-after': '5'};
        await expectLater(ApiService.get(path), throwsA(isA<ApiFailure>()));
        expect(calls, 4);
        headers = {};
        for (status in [403, 429, 500]) {
          final before = calls;
          await expectLater(ApiService.get(path), throwsA(isA<ApiFailure>()));
          expect(calls, before + 1);
        }
      },
      () => MockClient((request) async {
        calls++;
        return http.Response('{}', status, headers: headers);
      }),
    );
  });

  test(
    'a stalled response and disconnect surface as network failures',
    () async {
      for (final stalled in [true, false]) {
        await expectLater(
          ApiService.transfer(const Duration(milliseconds: 10), (_) async {
            if (stalled) return Completer<http.Response>().future;
            throw const SocketException('offline');
          }),
          throwsA(isA<NetworkUnavailable>()),
        );
      }
    },
  );

  scenario('shared school reads persist but sibling updates remain distinct', (
    s,
    api,
  ) async {
    expect(s.notices.map((n) => n.id), contains('classA'));
    await s.markNoticeAsRead('school');
    await s.markClassUpdateAsRead('updateA');
    await s.switchToChildById('B');
    await until(() => s.notices.isNotEmpty && s.classUpdates.isNotEmpty);
    expect(s.notices.map((n) => n.id), unorderedEquals(['classB', 'school']));
    expect(s.isNoticeRead('school'), isTrue);
    expect(s.classUpdates.single.id, 'updateB');
    expect(s.unreadClassUpdatesCount, 1);
  });

  scenario('chat drains tied pages and preserves them on list refresh', (
    s,
    api,
  ) async {
    await s.fetchChatForActiveChild();
    final rows = List.generate(
      151,
      (i) => {
        'id': i.toString().padLeft(3, '0'),
        'createdAt': '2026-12-01T12:00:00.000Z',
        'body': 'message $i',
        'senderType': 'teacher',
      },
    );
    final cursors = <String?>[];
    var interrupt = true;
    api.chatResponse = (request) {
      final q = request.url.queryParameters;
      final after = q['afterId'];
      cursors.add(after);
      if (interrupt && after != null) throw const SocketException('offline');
      final start = after == null ? 0 : int.parse(after) + 1;
      return http.Response(
        jsonEncode({
          'threadId': q['threadId'],
          'messages': rows.skip(start).take(50).toList(),
          'hasMore': start + 50 < rows.length,
        }),
        200,
      );
    };
    await s.pollChatDelta('shared');
    expect(s.teachers.single.messages, isEmpty);
    expect(cursors, [null, '049']);
    interrupt = false;
    cursors.clear();
    await s.pollChatDelta('shared');
    expect(cursors, [null, '049', '099', '149']);
    await s.fetchChatForActiveChild();
    await s.pollChatDelta('shared');
    expect(
      s.teachers.single.messages.map((m) => m.id),
      rows.map((m) => m['id']),
    );
    await until(() => api.calls.any((p) => p.endsWith('/A/chat/read')));
    expect(api.calls.where((p) => p.endsWith('/A/chat/read')), hasLength(1));
  });

  scenario('chat send acknowledgement cannot skip an earlier inbound row', (
    s,
    api,
  ) async {
    await s.fetchChatForActiveChild();
    final sent = {
      'id': 'sent',
      'createdAt': '2026-12-01T00:01:00.000Z',
      'senderType': 'parent',
      'body': 'outgoing',
    };
    final queries = <Map<String, String>>[];
    api.chatResponse = (request) {
      if (request.method == 'POST') return http.Response(jsonEncode(sent), 200);
      queries.add(request.url.queryParameters);
      return http.Response(
        jsonEncode({
          'threadId': 'threadA',
          'messages': [
            {
              'id': 'earlier',
              'createdAt': '2026-12-01T00:00:00.000Z',
              'senderType': 'teacher',
            },
            sent,
          ],
          'hasMore': false,
        }),
        200,
      );
    };
    s.addParentMessage('shared', 'outgoing');
    await until(() => s.teachers.single.messages.any((m) => m.id == 'sent'));
    await s.pollChatDelta('shared');
    expect(queries.single.containsKey('since'), isFalse);
    expect(s.teachers.single.messages.map((m) => m.id), ['earlier', 'sent']);
    s.teachers.single.chatThrough = (
      time: sent['createdAt']!,
      id: 'sent',
      observed: DateTime(2000),
    );
    await s.pollChatDelta('shared');
    expect(queries.last['afterId'], 'sent');
    expect(queries.last['since'], sent['createdAt']);
  });

  scenario('chat refuses a changed thread during pagination', (s, api) async {
    await s.fetchChatForActiveChild();
    var pages = 0;
    api.chatResponse = (_) => http.Response(
      jsonEncode({
        'threadId': ++pages == 1 ? 'threadA' : 'other',
        'messages': [
          {
            'id': 'a',
            'createdAt': '2026-12-01T00:00:00.000Z',
            'senderType': 'teacher',
          },
        ],
        'hasMore': pages == 1,
      }),
      200,
    );
    await s.pollChatDelta('shared');
    expect(pages, 2);
    expect(s.teachers.single.messages, isEmpty);
    expect(api.calls.where((p) => p.endsWith('/A/chat/read')), isEmpty);
  });

  scenario(
    'same teacher, delayed chat and delta cannot cross threads or mark B read',
    (s, api) async {
      final chat = api.hold('/A/chat');
      final delta = api.hold('/A/chat/messages');
      final first = s.fetchChatForActiveChild();
      final second = s.pollChatDelta('shared');
      await Future.wait([chat.started.future, delta.started.future]);
      await s.switchToChildById('B');
      await until(() => s.events.isNotEmpty);
      await s.syncLiveData();
      await s.fetchChatForActiveChild();
      chat.release.complete();
      delta.release.complete();
      await Future.wait([first, second]);
      expect(s.teachers.single.threadId, 'threadB');
      expect(s.teachers.single.messages, isEmpty);
      expect(s.teachers.single.unreadCount, 3);
      expect(api.calls.where((p) => p.endsWith('/B/chat/read')), isEmpty);
    },
  );

  scenario('a newly linked student becomes selectable without a second login', (s, api) async {
    api.children = ['A'];
    await s.fetchLiveProfile(silent: true);
    expect(s.children.map((c) => c.id), ['A']);
    api.children = ['A', 'B'];
    await s.fetchLiveProfile(silent: true);
    expect(s.children.map((c) => c.id), ['A', 'B']);
    expect(s.currentChild.id, 'A');
    await s.switchToChildById('B');
    expect(s.currentChild.id, 'B');
    await s.fetchLiveProfile(silent: true);
    expect(s.currentChild.id, 'B');
  });

  scenario(
    'unlinked targets rejected and profile removal clears the selection',
    (s, api) async {
      await s.switchToChildById('unknown');
      await s.fetchLiveChildData('unknown');
      expect(s.currentChild.id, 'A');
      expect(api.calls.where((p) => p.contains('/unknown/')), isEmpty);
      api.children = ['B'];
      await s.fetchLiveProfile();
      expect(s.currentChild.id, 'B');
      api.children = [];
      await s.fetchLiveProfile();
      expect(s.children, isEmpty);
      blank(s);
    },
  );

  scenario('logout invalidates in-flight profile, dashboard and disk writes', (
    s,
    api,
  ) async {
    final profile = api.hold('/me');
    final albums = api.hold('/A/gallery');
    final first = s.fetchLiveProfile();
    final second = s.fetchLiveChildData('A', force: true);
    await Future.wait([profile.started.future, albums.started.future]);
    await s.logout();
    profile.release.complete();
    albums.release.complete();
    await Future.wait([first, second]);
    expect(s.loggedIn, isFalse);
    expect(s.children, isEmpty);
    blank(s);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('veyho_cached_children'), isFalse);
    expect(prefs.containsKey('veyho_active_child_id'), isFalse);
  });
}
