import 'dart:io';
import 'api_service.dart';
import '../models/models.dart';
import '../models/marksheet.dart';

class ParentApiService {
  /// Fetch parent profile and list of linked children
  static Future<Map<String, dynamic>> getProfile() async {
    final response = await ApiService.get('/parent/me');
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw Exception('Failed to load parent profile');
  }

  /// Only the scoped contract can establish a complete communication cache.
  static Future<Map<String, dynamic>> getChildBroadcastsUnified(
    String studentId, {
    required String scope,
    String? revision,
    DateTime? linksExpireAt,
  }) async {
    final query = Uri(queryParameters: {
      'linksExpireAt': ?linksExpireAt?.toUtc().toIso8601String(),
      'syncScope': scope,
      'revision': ?revision,
    }).query;
    final response = await ApiService.get('/parent/children/$studentId/broadcasts?$query');
    if (response is! Map<String, dynamic>) {
      throw const FormatException('Missing broadcast response');
    }
    return response;
  }
  static Future<ExamResults> getExamResults(String studentId) async {
    final data = await ApiService.get(
      '/parent/children/$studentId/exam-results?includeYear=true',
    ) as Map<String, dynamic>;
    return (
      year: data['year'] as String?,
      timetables: ((data['timetables'] as List?) ?? []).cast<Map<String,dynamic>>(),
      results: (data['results'] as List).cast<Map<String, dynamic>>().map(Marksheet.fromJson).toList(),
    );
  }

  /// Fetch child attendance
  static Future<Map<String, dynamic>> getChildAttendance(
    String studentId, {
    int? month,
    int? year,
  }) async {
    String endpoint = '/parent/children/$studentId/attendance';
    final queryParams = <String>[];
    if (month != null) queryParams.add('month=$month');
    if (year != null) queryParams.add('year=$year');
    if (queryParams.isNotEmpty) {
      endpoint += '?${queryParams.join('&')}';
    }

    final response = await ApiService.get(endpoint);
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw Exception('Failed to load attendance');
  }

  /// Fetch child fee breakdown and payment transactions
  static Future<Map<String, dynamic>> getChildFees(String studentId) async {
    final response = await ApiService.get('/parent/children/$studentId/fees?scope=current');
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw Exception('Failed to load fees');
  }

  /// Fetch notices / broadcasts for student
  static Future<List<dynamic>> getChildNotices(
    String studentId, {
    String? since,
    String? dateFrom,
    int? pageSize,
  }) async {
    String endpoint = '/parent/children/$studentId/notices';
    final queryParams = <String>[];
    if (since != null && since.isNotEmpty) queryParams.add('since=${Uri.encodeComponent(since)}');
    if (dateFrom != null && dateFrom.isNotEmpty) queryParams.add('dateFrom=${Uri.encodeComponent(dateFrom)}');
    if (pageSize != null) queryParams.add('pageSize=$pageSize');
    if (queryParams.isNotEmpty) endpoint += '?${queryParams.join('&')}';

    final response = await ApiService.get(endpoint);
    if (response is List) {
      return response;
    }
    throw Exception('Failed to load notices');
  }

  /// Fetch class updates (homework & classwork) for student
  static Future<List<dynamic>> getChildClassUpdates(
    String studentId, {
    String? since,
    String? dateFrom,
    int? pageSize,
  }) async {
    try {
      String endpoint = '/parent/children/$studentId/class-updates';
      final queryParams = <String>[];
      if (since != null && since.isNotEmpty) queryParams.add('since=${Uri.encodeComponent(since)}');
      if (dateFrom != null && dateFrom.isNotEmpty) queryParams.add('dateFrom=${Uri.encodeComponent(dateFrom)}');
      if (pageSize != null) queryParams.add('pageSize=$pageSize');
      if (queryParams.isNotEmpty) endpoint += '?${queryParams.join('&')}';

      final response = await ApiService.get(endpoint);
      if (response is List) {
        return response;
      }
      return [];
    } catch (_) {
      return [];
    }
  }

  static Future<bool> markBroadcastsRead(String studentId, List<String> ids) async {
    try {
      final response = await ApiService.post(
        '/parent/children/$studentId/broadcasts/read',
        {'ids': ids},
      );
      return response is Map && response['success'] == true;
    } catch (_) {
      // The next successful feed sync retries unconfirmed local reads.
      return false;
    }
  }
  /// Fetch class teacher and subject teachers
  static Future<Map<String, dynamic>> getChildTeachers(String studentId) async {
    final response = await ApiService.get('/parent/children/$studentId/teachers');
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw Exception('Failed to load teachers');
  }

  /// Get or create chat thread with class teacher
  static Future<Map<String, dynamic>> getChatThread(String studentId) async {
    final response = await ApiService.get('/parent/children/$studentId/chat?paged=1');
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw Exception('Failed to load chat thread');
  }

  /// Delta polling for new messages in active chat
  static Future<Map<String, dynamic>> getChatDeltaMessages(
    String studentId, {
    String? since,
    String? afterId,
    String? threadId,
  }) async {
    final query = Uri(queryParameters: {
      'paged': '1',
      'since': ?since,
      'afterId': ?afterId,
      'threadId': ?threadId,
    }).query;
    final response = await ApiService.get('/parent/children/$studentId/chat/messages?$query');
    if (response is Map<String, dynamic> && response['messages'] is List) {
      return response;
    }
    throw const FormatException('Invalid conversation response');
  }

  /// Send message to class teacher
  static Future<Map<String, dynamic>> sendMessage(String studentId, String body) async {
    final response = await ApiService.post('/parent/children/$studentId/chat/messages', {
      'body': body,
    });
    if (response is Map<String, dynamic> && response['id'] != null) {
      return response;
    }
    throw Exception('Failed to send message');
  }

  /// Mark chat thread as read by parent
  static Future<bool> markChatThreadRead(String studentId) async {
    try {
      await ApiService.post('/parent/children/$studentId/chat/read', {});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Soft delete message
  static Future<bool> deleteChatMessage(String studentId, String messageId) async {
    try {
      await ApiService.delete('/parent/children/$studentId/chat/messages/$messageId');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Fetch academic years for school
  static Future<List<dynamic>> getAcademicYears() async {
    final response = await ApiService.get('/parent/academic-years');
    if (response is List) return response;
    throw const FormatException('Invalid school calendar');
  }

  /// Fetch school holidays calendar
  static Future<List<dynamic>> getHolidays({String? academicYearId}) async {
    String endpoint = '/parent/holidays';
    if (academicYearId != null && academicYearId.isNotEmpty) {
      endpoint += '?academicYearId=$academicYearId';
    }
    final response = await ApiService.get(endpoint);
    if (response is List) {
      return response;
    }
    throw Exception('Failed to load holidays');
  }

  /// Fetch school & class events for student
  static Future<List<dynamic>> getChildEvents(String studentId) async {
    final response = await ApiService.get('/parent/children/$studentId/events');
    if (response is List) {
      return response;
    }
    throw const FormatException('Invalid events response');
  }

  /// Fetch medical / health records for student
  static Future<Map<String, dynamic>> getChildHealth(String studentId) async {
    final response = await ApiService.get('/parent/children/$studentId/health');
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw Exception('Failed to load health records');
  }

  /// Fetch media gallery albums for student
  static Future<List<Album>> getChildGallery(String studentId) async {
    final response = await ApiService.get('/parent/children/$studentId/gallery');
    if (response is List) {
      return response.map((json) => Album.fromJson(json as Map<String, dynamic>)).toList();
    }
    throw const FormatException('Invalid gallery response');
  }

  /// Upload child profile photo
  static Future<Map<String, dynamic>?> uploadChildPhoto(String studentId, File file) async {
    try {
      final response = await ApiService.uploadMultipart(
        '/parent/children/$studentId/photo',
        file: file,
        fieldName: 'photo',
      );
      if (response is Map<String, dynamic>) {
        return response;
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}

