import 'package:flutter_test/flutter_test.dart';
import 'package:school_parent_app/models/models.dart';

void main() {
  test('unmarked days and holiday-only months never imply attendance', () {
    expect(AttendanceCalendarDay.fromJson({}).status, '-');
    for (final value in [null, 100]) {
      final summary = AttendanceSummary.fromJson({
        'holiday': 1,
        'totalWorkingDays': 0,
        'attendancePercentage': value,
      });
      expect(summary.attendancePercentage, isNull);
      expect(summary.toJson()['attendancePercentage'], isNull);
    }
  });

  test('zero attendance differs from no marks and half days retain weight', () {
    expect(AttendanceSummary(absent: 1).attendancePercentage, 0);
    expect(AttendanceSummary(present: 1).attendancePercentage, 100);
    expect(AttendanceSummary(halfDay: 1).attendancePercentage, 50);
    expect(AttendanceSummary(late: 1).attendancePercentage, 100);
  });
}
