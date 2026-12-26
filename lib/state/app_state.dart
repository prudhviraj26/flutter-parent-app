import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';


import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:intl/intl.dart';
import 'package:http/http.dart' as http;
import '../models/models.dart';
import '../models/fee_tile.dart';
import '../utils/date_formatter.dart';
import '../services/api_service.dart';
import '../services/receipt_storage_service.dart';
import '../services/device_info_service.dart';
import '../services/parent_api_service.dart';
import '../services/gallery_local_store.dart';
import '../services/attachment_local_store.dart';
import '../services/notification_navigation_service.dart';

enum AuthBootstrapResult {
  authenticated,
  offlineAuthenticated,
  unauthenticated,
}

class AppState extends ChangeNotifier {
  SharedPreferences? _prefs;

  // Language & Session
  String _language = 'en';
  bool _loggedIn = false;
  String? _parentId;
  String? _mobile;
  String? _parentName;
  String? _cachedDeviceUuid;

  // Selected Child Specs
  Child? _currentChild;
  List<Child> _children = [];

  // Child Avatars mapping
  final Map<String, String> _childAvatars = {};

  List<Notice> _noticesDb = [];
  final Map<String, List<Notice>> _childNoticesDb = {};
  bool _isNoticesLoading = false;
  bool get isNoticesLoading => _isNoticesLoading;
  Set<String> _readNoticeIds = {};
  Set<String> get readNoticeIds => _readNoticeIds;
  bool isNoticeRead(String id) => _readNoticeIds.contains(id);
  int get unreadNoticesCount => notices.where((n) => !isNoticeRead(n.id)).length;
  final Map<String, List<ClassUpdate>> _classUpdatesDb = {};
  Set<String> _readClassUpdateIds = {};
  Set<String> get readClassUpdateIds => _readClassUpdateIds;
  bool isClassUpdateRead(String id) => _readClassUpdateIds.contains(id);
  int get unreadClassUpdatesCount => classUpdates.where((u) => !isClassUpdateRead(u.id)).length;
  final Map<String, List<Teacher>> _teachersDb = {};
  final Map<String, Attendance> _attendanceDb = {};
  final Map<String, List<Event>> _eventsDb = {};
  bool _isEventsLoading = false;
  bool get isEventsLoading => _isEventsLoading;
  final Map<String, HealthRecord> _healthRecordsDb = {};
  bool _isHealthLoading = false;
  bool get isHealthLoading => _isHealthLoading;
  HealthRecord getChildHealthRecord(String studentId) =>
      _healthRecordsDb[studentId] ?? HealthRecord.empty(studentId);
  final FeeTileCache _feeTileCache = FeeTileCache();
  List<Album> _albumsDb = [];
  final Map<String, List<Album>> _childAlbumsDb = {};
  bool _isGalleryLoading = false;
  bool get isGalleryLoading => _isGalleryLoading;
  List<Holiday> _holidaysDb = [];
  List<AcademicYearItem> _academicYears = [];
  List<AcademicYearItem> get academicYears => _academicYears;
  String? _selectedAcademicYearId;
  String? get selectedAcademicYearId => _selectedAcademicYearId;
  final Map<String, List<Holiday>> _academicYearHolidaysDb = {};
  bool _isHolidaysLoading = false;
  bool get isHolidaysLoading => _isHolidaysLoading;

  bool _examinationsEnabled = false;
  final Map<String, List<Book>> _booksDb = {};

  bool _mustChangePassword = false;

  String? _acceptedTermsVersion;
  String? _acceptedPrivacyVersion;
  String? get acceptedTermsVersion => _acceptedTermsVersion;
  String? get acceptedPrivacyVersion => _acceptedPrivacyVersion;

  Map<String, dynamic>? _activeLegalDocs;
  Map<String, dynamic>? get activeLegalDocs => _activeLegalDocs;

  // Getters
  String get language => _language;
  bool get loggedIn => _loggedIn;
  bool get mustChangePassword => _mustChangePassword;
  String? get mobile => _mobile;
  String get parentName => (_parentName != null && _parentName!.trim().isNotEmpty) ? _parentName!.trim() : 'Parent';
  String get parentFirstName {
    final name = parentName;
    if (name.isEmpty || name == 'Parent') return name;
    final parts = name.split(RegExp(r'\s+'));
    const prefixes = {'mr', 'mr.', 'mrs', 'mrs.', 'ms', 'ms.', 'dr', 'dr.', 'shri', 'smt'};
    if (parts.length > 1 && prefixes.contains(parts[0].toLowerCase())) {
      return parts[1];
    }
    return parts.first;
  }
  Child get currentChild {
    if (_currentChild != null) return _currentChild!;
    if (_children.isNotEmpty) return _children[0];
    return Child.empty();
  }
  List<Child> get children => _children;
  Map<String, String> get childAvatars => _childAvatars;
  final Map<String, Uint8List> _childAvatarBytes = {};
  Uint8List? childAvatarBytesFor(String studentId) => _childAvatarBytes[studentId];

  String _schoolName = '';
  String get currentSchoolName => _schoolName.isNotEmpty ? _schoolName : 'Veyho School';

  String? _schoolLogoUrl;
  String? get schoolLogoUrl => _schoolLogoUrl;
  String? _schoolLogoBase64;
  String? get schoolLogoBase64 => _schoolLogoBase64;
  Uint8List? _schoolLogoBytes;
  Uint8List? get schoolLogoBytes => _schoolLogoBytes;

  final Map<String, DateTime> _lastChildSyncTimes = {};

  Uint8List? _decodeBase64Safe(String? b64) {
    if (b64 == null || b64.isEmpty) return null;
    try {
      return base64Decode(b64);
    } catch (e) {
      debugPrint('[AppState] Base64 decode error: $e');
      return null;
    }
  }

  void _setSchoolLogoBase64(String? b64) {
    if (b64 == null || b64.isEmpty) {
      _schoolLogoBase64 = null;
      _schoolLogoBytes = null;
      return;
    }
    if (_schoolLogoBase64 == b64 && _schoolLogoBytes != null) {
      return;
    }
    _schoolLogoBase64 = b64;
    _schoolLogoBytes = _decodeBase64Safe(b64);
  }

  void _setChildAvatarBase64(String childId, String? b64) {
    if (b64 == null || b64.isEmpty) {
      _childAvatars.remove(childId);
      _childAvatarBytes.remove(childId);
      return;
    }
    if (_childAvatars[childId] == b64 && _childAvatarBytes.containsKey(childId)) {
      return;
    }
    _childAvatars[childId] = b64;
    final bytes = _decodeBase64Safe(b64);
    if (bytes != null) {
      _childAvatarBytes[childId] = bytes;
    } else {
      _childAvatarBytes.remove(childId);
    }
  }

  SchoolConfig get schoolConfig => SchoolConfig(
    name: currentSchoolName,
    nameMarathi: currentSchoolName,
    logo: _schoolLogoUrl ?? '',
  );

  final Map<String, String> veyhoBranding = {
    'companyName': 'Veyho Technologies',
    'companyNameMarathi': 'वेहो टेक्नॉलॉजीज',
    'tagline': 'Powered by Veyho',
    'taglineMarathi': 'वेहो द्वारे संचालित'
  };

  Completer<void>? _initCompleter;

  AppState() {
    _lifecycle = AppLifecycleListener(onResume: cleanReceipts);
    cleanReceipts();
    ensureInitialized();
  }

  late final AppLifecycleListener _lifecycle;
  final receiptStore = ReceiptStore.init();
  String? get receiptOwner => _loggedIn ? _parentId : null;
  final _feeRequests = <String, Object>{};
  final _receiptIds = <String, Set<String>>{};
  final _feeUpdates = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get feeUpdates => _feeUpdates.stream;

  bool receiptActive(String student, String id) => _receiptIds[student]?.contains(id) == true;

  Future<void> cleanReceipts() async {
    try {
      (await receiptStore).cleanup();
    } catch (_) {
      debugPrint('Receipt cleanup unavailable');
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _feeUpdates.close();
    super.dispose();
  }

  Future<Map<String, dynamic>> loadFees(String student, {bool background = false}) async {
    final parent = receiptOwner;
    final request = _feeRequests[student] = Object();
    final result = await ParentApiService.getChildFees(student);
    if (result['studentId'] != student || receiptOwner != parent) {
      throw const FormatException();
    }
    if (parent != null && _feeRequests[student] == request) {
      _receiptIds[student] = {
        for (final p in (result['recentTransactions'] as List).cast<Map<String, dynamic>>())
          if (canDownload(p)) p['receiptId'] as String,
      };
      try {
        final store = await receiptStore;
        if (receiptOwner == parent && _feeRequests[student] == request) {
          store.sync(parent, result);
        }
      } catch (_) {
        debugPrint('Receipt cache unavailable');
      }
      if (background && !_feeUpdates.isClosed && _feeRequests[student] == request) {
        _feeUpdates.add(result);
      }
    }
    return result;
  }

  Future<void> ensureInitialized() async {
    if (_initCompleter != null) {
      return _initCompleter!.future;
    }
    final completer = Completer<void>();
    _initCompleter = completer;
    try {
      await _initPreferences();
    } finally {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<AuthBootstrapResult> bootstrapAuth() async {
    await ensureInitialized();
    final refreshToken = await ApiService.getRefreshToken();
    if (refreshToken == null || refreshToken.isEmpty) {
      _loggedIn = false;
      return AuthBootstrapResult.unauthenticated;
    }

    try {
      final refreshed = await ApiService.refreshTokenSilently();
      if (refreshed) {
        _loggedIn = true;
        // Silent session re-hydration: Proactively pull ground-truth profile so new fields/models reflect immediately
        try {
          await fetchLiveProfile(silent: true).timeout(const Duration(seconds: 4));
        } catch (_) {
          fetchLiveProfile(silent: true);
        }
        return AuthBootstrapResult.authenticated;
      }
    } catch (e) {
      debugPrint('[AppState] Splash proactive refresh error: $e');
    }

    // Offline tolerance check: if refresh failed due to network, check if we have cached user info
    final checkToken = await ApiService.getRefreshToken();
    if (checkToken != null && checkToken.isNotEmpty && _loggedIn) {
      return AuthBootstrapResult.offlineAuthenticated;
    }

    _loggedIn = false;
    return AuthBootstrapResult.unauthenticated;
  }

  /// Automated cache invalidation & migration hook triggered when APK is upgraded
  Future<void> _checkAppVersionUpgrade() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final currentBuild = '${packageInfo.version}+${packageInfo.buildNumber}';
      final storedBuild = _prefs?.getString('veyho_app_build_version');

      if (storedBuild != currentBuild) {
        debugPrint('[AppUpgrade] Parent App update detected: $storedBuild -> $currentBuild');

        // 1. Wipe stale delta sync watermarks to force full fresh sync of broadcasts and notices
        final keys = _prefs?.getKeys() ?? <String>{};
        for (final key in keys) {
          if (key.startsWith('veyho_last_child_broadcast_sync_') ||
              key.startsWith('veyho_last_broadcast_sync_') ||
              key.startsWith('veyho_last_sync_')) {
            await _prefs?.remove(key);
          }
        }

        // 2. Clear stale cached broadcasts so cards re-render cleanly
        await _prefs?.remove('cached_child_broadcasts');

        // 3. Update stored build version
        await _prefs?.setString('veyho_app_build_version', currentBuild);
        debugPrint('[AppUpgrade] Cache migration complete for build $currentBuild');
      }
    } catch (e) {
      debugPrint('[AppUpgrade] Version check error: $e');
    }
  }

  // Load preferences from local storage
  Future<void> _initPreferences() async {
    _prefs = await SharedPreferences.getInstance();
    await _checkAppVersionUpgrade();

    // Load language preference
    _language = _prefs?.getString('veyho_app_language') ?? 'en';

    // Load cached school name & logo
    final cachedSchool = _prefs?.getString('veyho_cached_school_name');
    if (cachedSchool != null && cachedSchool.isNotEmpty) {
      _schoolName = cachedSchool;
    }
    _schoolLogoUrl = _prefs?.getString('veyho_cached_school_logo_url');
    _setSchoolLogoBase64(_prefs?.getString('veyho_cached_school_logo'));

    // Load cached children for instant rendering on cold start
    final cachedChildrenJson = _prefs?.getString('veyho_cached_children');
    if (cachedChildrenJson != null && cachedChildrenJson.isNotEmpty) {
      try {
        final List decoded = json.decode(cachedChildrenJson);
        _children = decoded
            .map((c) => Child.fromJson(c as Map<String, dynamic>))
            .toList();
      } catch (e) {
        debugPrint('Error restoring cached children: $e');
      }
    }

    // Load active child ID
    final savedChildId = _prefs?.getString('veyho_active_child_id');
    if (savedChildId != null && _children.isNotEmpty) {
      final idx = _children.indexWhere((c) => c.id == savedChildId);
      if (idx != -1) {
        _currentChild = _children[idx];
      } else {
        _currentChild = _children[0];
      }
    } else if (_children.isNotEmpty) {
      _currentChild = _children[0];
    }

    // Load login session
    final userJson = _prefs?.getString('veyho_parent_user');
    if (userJson != null) {
      try {
        final Map<String, dynamic> userData = json.decode(userJson);
        final role = userData['role']?.toString();
        // RBAC: Ensure role is parent
        if (role != null && role != 'parent') {
          debugPrint('RBAC: Non-parent user detected in parent app storage. Purging session.');
          await ApiService.clearTokens();
          await _prefs?.remove('veyho_parent_user');
          await _prefs?.remove('veyho_cached_parent_name');
          _loggedIn = false;
        } else {
          _loggedIn = userData['loggedIn'] as bool? ?? false;
          _parentId = userData['userId'] as String?;
          _mobile = userData['mobile'] as String?;
          _parentName = (userData['parentName'] as String?) ?? _prefs?.getString('veyho_cached_parent_name');
          _mustChangePassword = userData['mustChangePassword'] as bool? ?? false;
          final deviceUuid = await _getDeviceUuid();
          final (storedTerms, storedPrivacy) = _readDeviceConsent(
            userId: _parentId,
            legacyMobile: _mobile,
            deviceUuid: deviceUuid,
          );
          _acceptedTermsVersion = userData['acceptedTermsVersion'] as String? ?? storedTerms;
          _acceptedPrivacyVersion = userData['acceptedPrivacyVersion'] as String? ?? storedPrivacy;
        }
      } catch (e) {
        _prefs?.remove('veyho_parent_user');
      }
    }

    // Load cached academic years
    final cachedYearsJson = _prefs?.getString('veyho_cached_academic_years');
    if (cachedYearsJson != null && cachedYearsJson.isNotEmpty) {
      try {
        final List decoded = json.decode(cachedYearsJson);
        _academicYears = decoded
            .map((y) => AcademicYearItem.fromJson(y as Map<String, dynamic>))
            .toList();
        if (_academicYears.isNotEmpty) {
          final current = _academicYears.firstWhere(
            (y) => y.isCurrent,
            orElse: () => _academicYears.first,
          );
          _selectedAcademicYearId = current.id;
        }
      } catch (e) {
        debugPrint('Error restoring cached academic years: $e');
      }
    }

    // Load child avatars
    for (var child in _children) {
      final avatarBase64 = _prefs?.getString('veyho_child_avatar_${child.id}');
      if (avatarBase64 != null) {
        _setChildAvatarBase64(child.id, avatarBase64);
      }
    }

    // Load cached child broadcasts (notices & class updates)
    await _loadCachedChildBroadcasts();

    // Load cached gallery albums
    await _loadCachedAlbums();

    // Load read notices tracking
    await _loadReadNoticeIds();
    await _loadReadClassUpdateIds();

    notifyListeners();

    if (_loggedIn) {
      fetchLiveProfile(silent: true);
    }
  }

  /// Download an image once and cache it as base64 in local device storage
  Future<void> _cacheImageLocally(
    String url,
    String prefKey,
    void Function(String base64Data) onCached,
  ) async {
    try {
      final res = await http.get(Uri.parse(url));
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        final b64 = base64Encode(res.bodyBytes);
        await _prefs?.setString(prefKey, b64);
        onCached(b64);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error caching image locally ($prefKey): $e');
    }
  }

  bool _isLoadingLive = false;
  bool get isLoadingLive => _isLoadingLive;

  
  DateTime? _lastSyncTime;

  /// Automatically synchronizes live data in background with a 3-minute throttle.
  Future<void> syncLiveData({bool force = false}) async {
    if (!_loggedIn) return;

    final now = DateTime.now();
    if (!force && _lastSyncTime != null && now.difference(_lastSyncTime!).inSeconds < 5) {
      debugPrint('[AppState] syncLiveData throttled (${now.difference(_lastSyncTime!).inSeconds}s since last sync)');
      return;
    }

    _lastSyncTime = now;
    debugPrint('[AppState] Auto-refreshing live parent data in background...');
    try {
      await fetchLiveProfile(silent: true);
      if (_children.isNotEmpty && _currentChild != null) {
        await fetchLiveChildData(_currentChild!.id);
      }
    } catch (e) {
      debugPrint('[AppState] Background syncLiveData note: $e');
    }
  }

  Future<void> fetchLiveProfile({bool silent = false}) async {
    if (!_loggedIn) return;
    try {
      if (!silent) {
        _isLoadingLive = true;
        notifyListeners();
      }

      final profile = await ParentApiService.getProfile();
      _examinationsEnabled = profile['examinationsEnabled'] == true &&
          (profile['children'] as List?)?.isNotEmpty == true;
      final fetchedParentId = profile['id']?.toString();
      if (fetchedParentId != null && fetchedParentId.isNotEmpty) {
        _parentId = fetchedParentId;
      }
      final deviceUuid = await _getDeviceUuid();
      final serverTerms = profile['acceptedTermsVersion'] as String?;
      final serverPrivacy = profile['acceptedPrivacyVersion'] as String?;
      if (serverTerms != null && serverTerms.isNotEmpty) {
        _acceptedTermsVersion = serverTerms;
        if (_parentId != null && _parentId!.isNotEmpty) {
          await _prefs?.setString(_deviceConsentKey('terms', _parentId!, deviceUuid), serverTerms);
        }
      }
      if (serverPrivacy != null && serverPrivacy.isNotEmpty) {
        _acceptedPrivacyVersion = serverPrivacy;
        if (_parentId != null && _parentId!.isNotEmpty) {
          await _prefs?.setString(_deviceConsentKey('privacy', _parentId!, deviceUuid), serverPrivacy);
        }
      }
      await _persistParentUserSession();
      if (profile['name'] != null && profile['name'].toString().trim().isNotEmpty) {
        _parentName = profile['name'].toString().trim();
        await _prefs?.setString('veyho_cached_parent_name', _parentName!);
      }

      if (profile['schoolName'] != null && profile['schoolName'].toString().isNotEmpty) {
        _schoolName = profile['schoolName'].toString();
        await _prefs?.setString('veyho_cached_school_name', _schoolName);
      }

      if (profile['schoolLogoUrl'] != null && profile['schoolLogoUrl'].toString().isNotEmpty) {
        _schoolLogoUrl = profile['schoolLogoUrl'].toString();
        await _prefs?.setString('veyho_cached_school_logo_url', _schoolLogoUrl!);

        // Extract clean asset path (before SAS ? query) to detect if image file changed on server
        final cleanLogoPath = _schoolLogoUrl!.split('?').first;
        final cachedLogoPath = _prefs?.getString('veyho_cached_school_logo_path');
        if (_schoolLogoBase64 == null || cachedLogoPath != cleanLogoPath) {
          await _cacheImageLocally(_schoolLogoUrl!, 'veyho_cached_school_logo', (b64) {
            _setSchoolLogoBase64(b64);
          });
          await _prefs?.setString('veyho_cached_school_logo_path', cleanLogoPath);
        }
      }

      if (profile['children'] != null && (profile['children'] as List).isNotEmpty) {
        final List childrenList = profile['children'];
        _children = childrenList.map<Child>((c) {
          final String dobFormatted = DateFormatter.formatDisplayDate(
            c['dateOfBirth'],
            fallback: '—',
          );

          if (c['healthRecord'] != null && c['healthRecord'] is Map<String, dynamic>) {
            _healthRecordsDb[c['id'].toString()] =
                HealthRecord.fromJson(c['healthRecord'] as Map<String, dynamic>);
          }

          return Child(
            id: c['id'].toString(),
            name: c['fullName'] ?? '${c['firstName']} ${c['lastName']}',
            grade: '${c['className']} ${c['sectionName']}'.trim(),
            enrollmentNo: c['grNumber']?.toString() ?? '1001',
            dob: dobFormatted,
            gender: c['gender'] ?? 'Male',
            apaarId: c['apaarId']?.toString() ?? '—',
            penNo: c['penNumber']?.toString() ?? '—',
            studentId: c['id'].toString(),
            photoUrl: c['photoUrl'] as String?,
            rollNumber: (c['rollNumber'] ?? c['rollNo'] ?? c['roll_number'] ?? c['roll_no'])?.toString(),
          );
        }).toList();

        // Save real children to cache for instant rendering next time
        await _prefs?.setString(
          'veyho_cached_children',
          json.encode(_children.map((c) => c.toJson()).toList()),
        );

        // Cache child photos locally with zero egress check (only download if missing or updated)
        for (var child in _children) {
          if (child.photoUrl != null && child.photoUrl!.isNotEmpty) {
            final cleanPhotoPath = child.photoUrl!.split('?').first;
            final cachedPhotoPath = _prefs?.getString('veyho_child_avatar_path_${child.id}');
            if (!_childAvatars.containsKey(child.id) || cachedPhotoPath != cleanPhotoPath) {
              await _cacheImageLocally(child.photoUrl!, 'veyho_child_avatar_${child.id}', (b64) {
                _setChildAvatarBase64(child.id, b64);
              });
              await _prefs?.setString('veyho_child_avatar_path_${child.id}', cleanPhotoPath);
            }
          }
        }

        await _loadCachedChildBroadcasts();
        await _loadCachedAlbums();

        final savedChildId = _prefs?.getString('veyho_active_child_id');
        final idx = _children.indexWhere((c) => c.id == savedChildId);
        _currentChild = idx != -1 ? _children[idx] : _children[0];
        await _prefs?.setString('veyho_active_child_id', currentChild.id);

        await fetchLiveChildData(currentChild.id);
      }
    } catch (e) {
      debugPrint('Live profile fetch note: $e');
      final errStr = e.toString().toLowerCase();
      // If token refresh failed and session is terminated/revoked on server
      if (errStr.contains('unauthorized') || errStr.contains('session expired') || errStr.contains('revoked')) {
        debugPrint('Live profile unauthorized note: $errStr');
      }
    } finally {
      _isLoadingLive = false;
      notifyListeners();
    }
  }

  Future<void> fetchLiveChildData(String studentId, {bool force = false}) async {
    if (studentId.isEmpty) return;
    final now = DateTime.now();
    final lastSync = _lastChildSyncTimes[studentId];
    if (!force &&
        lastSync != null &&
        now.difference(lastSync).inSeconds < 5 &&
        _attendanceDb.containsKey(studentId)) {
      return;
    }
    _lastChildSyncTimes[studentId] = now;
    try {
      final results = await Future.wait([
        ParentApiService.getChildAttendance(studentId).catchError((_) => <String, dynamic>{}),
        _feeTileCache.refresh(studentId, loadFees(studentId, background: true)),
        ParentApiService.getChildTeachers(studentId).catchError((_) => <String, dynamic>{}),
        ParentApiService.getChildEvents(studentId).catchError((_) => <dynamic>[]),
        ParentApiService.getChildHealth(studentId).catchError((_) => <String, dynamic>{}),
        ParentApiService.getChildGallery(studentId).catchError((_) => <Album>[]),
        syncChildBroadcasts(studentId, silent: true),
      ]);

      // 1. Attendance
      try {
        final attData = results[0] as Map<String, dynamic>;
        if (attData['summary'] != null) {
          _attendanceDb[studentId] = _parseAttendanceData(attData);
        }
      } catch (e) {
        debugPrint('Parse attendance note: $e');
      }


      // 3. Teachers
      try {
        final teacherData = results[2] as Map<String, dynamic>;
        List<Teacher> teacherList = [];

        if (teacherData['teachers'] != null && (teacherData['teachers'] as List).isNotEmpty) {
          teacherList = (teacherData['teachers'] as List)
              .map((t) => Teacher.fromJson(t as Map<String, dynamic>))
              .toList();
        } else {
          // Deduplicate and consolidate by teacher id
          final Map<String, Map<String, dynamic>> consolidated = {};

          if (teacherData['classTeacher'] != null) {
            final ct = teacherData['classTeacher'];
            final String id = ct['id'].toString();
            consolidated[id] = {
              'id': id,
              'name': ct['name'].toString(),
              'isClassTeacher': true,
              'subjects': <String>[],
              'class': currentChild.grade,
            };
          }

          if (teacherData['subjectTeachers'] != null) {
            for (var st in teacherData['subjectTeachers']) {
              final String id = st['id'].toString();
              final String subj = (st['subject'] ?? '').toString().trim();
              if (consolidated.containsKey(id)) {
                if (subj.isNotEmpty && !(consolidated[id]!['subjects'] as List<String>).contains(subj)) {
                  (consolidated[id]!['subjects'] as List<String>).add(subj);
                }
              } else {
                consolidated[id] = {
                  'id': id,
                  'name': st['name'].toString(),
                  'isClassTeacher': false,
                  'subjects': subj.isNotEmpty ? <String>[subj] : <String>[],
                  'class': currentChild.grade,
                };
              }
            }
          }

          teacherList = consolidated.values.map((item) {
            final subs = item['subjects'] as List<String>;
            final bool isCT = item['isClassTeacher'] as bool;
            return Teacher(
              id: item['id'] as String,
              staffId: item['id'] as String,
              name: item['name'] as String,
              subject: subs.isNotEmpty ? subs.join(', ') : (isCT ? 'Class Teacher' : 'Subject Teacher'),
              subjects: subs,
              teacherClass: item['class'] as String,
              isClassTeacher: isCT,
            );
          }).toList();
        }

        if (teacherList.isNotEmpty) {
          final existingTeachers = _teachersDb[studentId] ?? [];
          for (final newT in teacherList) {
            Teacher? existing;
            for (final t in existingTeachers) {
              if (t.matches(newT.id) || (newT.staffId != null && t.matches(newT.staffId!))) {
                existing = t;
                break;
              }
            }
            if (existing != null) {
              // Preserve active message history so live chats do not flicker or disappear
              if (existing.messages.isNotEmpty && newT.messages.isEmpty) {
                newT.messages.addAll(existing.messages);
              }
              if ((newT.threadId == null || newT.threadId!.isEmpty) && existing.threadId != null) {
                newT.threadId = existing.threadId;
              }
              if (newT.unreadCount == 0 && existing.unreadCount > 0) {
                newT.unreadCount = existing.unreadCount;
                newT.unread = existing.unread;
              }
            }
          }
          _teachersDb[studentId] = teacherList;
        }
      } catch (e) {
        debugPrint('Parse teachers note: $e');
      }

      // 4. Events
      try {
        final eventsRaw = results[3] as List<dynamic>? ?? [];
        _eventsDb[studentId] = eventsRaw
            .map((e) => Event.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (e) {
        debugPrint('Parse events note: $e');
      }

      // 5. Health Record
      try {
        final healthRaw = results[4] as Map<String, dynamic>? ?? {};
        if (healthRaw.isNotEmpty) {
          _healthRecordsDb[studentId] = HealthRecord.fromJson(healthRaw);
        }
      } catch (e) {
        debugPrint('Parse health record note: $e');
      }

      // 6. Gallery Albums
      try {
        final albumsList = results[5] as List<Album>? ?? [];
        _childAlbumsDb[studentId] = albumsList;
        if (_currentChild?.id == studentId) {
          _albumsDb = albumsList;
        }
        await _saveCachedAlbums(studentId);
      } catch (e) {
        debugPrint('Parse gallery note: $e');
      }

      notifyListeners();
    } catch (e) {
      debugPrint('Live child data fetch note: $e');
    }
  }

  /// Explicitly refresh media gallery albums for child
  Future<void> fetchGallery(String studentId, {bool silent = false}) async {
    try {
      if (!silent) {
        _isGalleryLoading = true;
        notifyListeners();
      }
      final albums = await ParentApiService.getChildGallery(studentId);
      _childAlbumsDb[studentId] = albums;
      if (_currentChild?.id == studentId) {
        _albumsDb = albums;
      }
      await _saveCachedAlbums(studentId);
    } catch (e) {
      debugPrint('Error fetching gallery: $e');
    } finally {
      _isGalleryLoading = false;
      notifyListeners();
    }
  }

  /// Explicitly refresh health record for child
  Future<void> fetchChildHealth(String studentId, {bool silent = false}) async {
    try {
      if (!silent) {
        _isHealthLoading = true;
        notifyListeners();
      }
      final data = await ParentApiService.getChildHealth(studentId);
      _healthRecordsDb[studentId] = HealthRecord.fromJson(data);
    } catch (e) {
      debugPrint('Error fetching child health: $e');
      if (!_healthRecordsDb.containsKey(studentId)) {
        _healthRecordsDb[studentId] = HealthRecord.empty(studentId);
      }
    } finally {
      if (!silent) {
        _isHealthLoading = false;
      }
      notifyListeners();
    }
  }

  void setSelectedAcademicYearId(String yearId) {
    if (_selectedAcademicYearId != yearId) {
      _selectedAcademicYearId = yearId;
      notifyListeners();
      fetchAcademicYearsAndHolidays(yearId: yearId);
    }
  }

  Future<void> fetchAcademicYearsAndHolidays({String? yearId, bool silent = false}) async {
    try {
      if (!silent) {
        _isHolidaysLoading = true;
        notifyListeners();
      }

      // 1. Fetch academic years
      final yearsRaw = await ParentApiService.getAcademicYears();
      if (yearsRaw.isNotEmpty) {
        _academicYears = yearsRaw
            .map((y) => AcademicYearItem.fromJson(y as Map<String, dynamic>))
            .toList();
        await _prefs?.setString('veyho_cached_academic_years', json.encode(yearsRaw));
      }

      // Determine target academic year
      String? targetYearId = yearId ?? _selectedAcademicYearId;
      if (targetYearId == null && _academicYears.isNotEmpty) {
        final current = _academicYears.firstWhere(
          (y) => y.isCurrent,
          orElse: () => _academicYears.first,
        );
        targetYearId = current.id;
      }
      _selectedAcademicYearId = targetYearId;

      // Auto-cleanup locally cached gallery photos belonging to prior academic years
      // and perform academic year cache rollover cleanup
      if (_academicYears.isNotEmpty) {
        final currentActiveYear = _academicYears.firstWhere(
          (y) => y.isCurrent,
          orElse: () => _academicYears.first,
        );
        await _checkAndPurgePriorAcademicYearCache(currentActiveYear);
      }

      // 2. Fetch holidays for the academic year
      final holidaysRaw = await ParentApiService.getHolidays(academicYearId: targetYearId);
      if (holidaysRaw.isNotEmpty) {
        final list = holidaysRaw
            .map((h) => Holiday.fromJson(h as Map<String, dynamic>))
            .toList();
        list.sort((a, b) => a.fullDate.compareTo(b.fullDate));
        if (targetYearId != null) {
          _academicYearHolidaysDb[targetYearId] = list;
        }
        _holidaysDb = list;
      }
    } catch (e) {
      debugPrint('Error fetching academic years / holidays: $e');
    } finally {
      if (!silent) {
        _isHolidaysLoading = false;
      }
      notifyListeners();
    }
  }

  // Change Language
  Future<void> setLanguage(String lang) async {
    _language = lang;
    await _prefs?.setString('veyho_app_language', lang);
    notifyListeners();
  }

  // Change Selected Child
  Future<void> setCurrentChild(Child child) async {
    _currentChild = child;
    _noticesDb = _childNoticesDb[child.id] ?? [];
    _albumsDb = _childAlbumsDb[child.id] ?? [];
    await _prefs?.setString('veyho_active_child_id', child.id);
    notifyListeners();
    fetchLiveChildData(child.id);
  }

  Future<void> switchToChildById(String studentId) async {
    if (studentId.isEmpty) return;
    final idx = _children.indexWhere((c) => c.id == studentId || c.studentId == studentId);
    if (idx != -1 && _children[idx].id != currentChild.id) {
      await setCurrentChild(_children[idx]);
    }
  }

  Future<String> _getDeviceUuid() async {
    if (_cachedDeviceUuid != null && _cachedDeviceUuid!.isNotEmpty) {
      return _cachedDeviceUuid!;
    }
    try {
      final telemetry = await DeviceInfoService.getDeviceTelemetry();
      if (telemetry.deviceUuid.isNotEmpty) {
        _cachedDeviceUuid = telemetry.deviceUuid;
        return telemetry.deviceUuid;
      }
    } catch (_) {}
    return 'unknown-device';
  }

  String _deviceConsentKey(String type, String userId, String deviceUuid) =>
      'veyho_accepted_${type}_${userId}_$deviceUuid';

  (String?, String?) _readDeviceConsent({
    required String? userId,
    required String? legacyMobile,
    required String deviceUuid,
  }) {
    final terms = (userId != null && userId.isNotEmpty
            ? _prefs?.getString(_deviceConsentKey('terms', userId, deviceUuid))
            : null) ??
        (legacyMobile != null && legacyMobile.isNotEmpty
            ? _prefs?.getString('veyho_accepted_terms_$legacyMobile')
            : null);
    final privacy = (userId != null && userId.isNotEmpty
            ? _prefs?.getString(_deviceConsentKey('privacy', userId, deviceUuid))
            : null) ??
        (legacyMobile != null && legacyMobile.isNotEmpty
            ? _prefs?.getString('veyho_accepted_privacy_$legacyMobile')
            : null);
    return (terms, privacy);
  }

  Future<void> _persistParentUserSession() async {
    if (!_loggedIn) return;
    final userData = {
      'loggedIn': true,
      if (_parentId != null && _parentId!.isNotEmpty) 'userId': _parentId,
      'mobile': _mobile,
      'role': 'parent',
      'parentName': _parentName,
      'mustChangePassword': _mustChangePassword,
      'acceptedTermsVersion': _acceptedTermsVersion,
      'acceptedPrivacyVersion': _acceptedPrivacyVersion,
    };
    await _prefs?.setString('veyho_parent_user', json.encode(userData));
  }

  // Legal Consent Check & Agreement
  Future<bool> checkNeedsLegalAssent() async {
    try {
      _activeLegalDocs = await ApiService.fetchActiveLegalDocuments();
      if (_activeLegalDocs == null) return false;

      final terms = _activeLegalDocs?['terms'] as Map<String, dynamic>?;
      final privacy = _activeLegalDocs?['privacy'] as Map<String, dynamic>?;

      final targetTermsVer = terms?['version']?.toString() ?? 'v1.0.0';
      final targetPrivacyVer = privacy?['version']?.toString() ?? 'v1.0.0';
      final termsMajor = terms?['isMajor'] == true;
      final privacyMajor = privacy?['isMajor'] == true;

      final deviceUuid = await _getDeviceUuid();
      final (storedTerms, storedPrivacy) = _readDeviceConsent(
        userId: _parentId,
        legacyMobile: _mobile,
        deviceUuid: deviceUuid,
      );

      final userTerms = _acceptedTermsVersion ?? storedTerms;
      final userPrivacy = _acceptedPrivacyVersion ?? storedPrivacy;

      if (userTerms == null || userPrivacy == null) {
        return true;
      }

      if (termsMajor && userTerms != targetTermsVer) {
        return true;
      }
      if (privacyMajor && userPrivacy != targetPrivacyVer) {
        return true;
      }

      _acceptedTermsVersion ??= userTerms;
      _acceptedPrivacyVersion ??= userPrivacy;

      return false;
    } catch (e) {
      debugPrint('[AppState] checkNeedsLegalAssent error: $e');
      return false;
    }
  }

  Future<void> onLegalConsentAccepted({
    required String termsVersion,
    required String privacyVersion,
  }) async {
    _acceptedTermsVersion = termsVersion;
    _acceptedPrivacyVersion = privacyVersion;

    final deviceUuid = await _getDeviceUuid();
    final keyUserId = (_parentId != null && _parentId!.isNotEmpty) ? _parentId! : (_mobile ?? '');
    if (keyUserId.isNotEmpty) {
      await _prefs?.setString(_deviceConsentKey('terms', keyUserId, deviceUuid), termsVersion);
      await _prefs?.setString(_deviceConsentKey('privacy', keyUserId, deviceUuid), privacyVersion);
    }

    await _persistParentUserSession();
    notifyListeners();
  }

  // User Authentication Sets
  Future<bool> login(String mobileNumber, String password) async {
    try {
      final deviceUuid = await _getDeviceUuid();
      final res = await ApiService.post('/auth/login', {
        'mobile': mobileNumber,
        'password': password,
        'platform': 'mobile',
        'app': 'parent',
        if (deviceUuid.isNotEmpty && deviceUuid != 'unknown-device') 'deviceUuid': deviceUuid,
      }, requireAuth: false);

      if (res is Map<String, dynamic> && res['accessToken'] != null) {
        final user = res['user'] as Map<String, dynamic>?;
        final role = user?['role']?.toString();
        final roles = user?['roles'] is List
            ? (user!['roles'] as List).map((r) => r.toString()).toList()
            : <String>[];
        final isParentRole = role == 'parent' || roles.contains('parent');
        if (!isParentRole) {
          await ApiService.clearTokens();
          throw Exception('Access denied. Only registered parents can log in to this app.');
        }
        final accessToken = res['accessToken'] as String;
        final refreshToken = res['refreshToken'] as String?;
        await ApiService.saveTokens(accessToken: accessToken, refreshToken: refreshToken);

        _loggedIn = true;
        _parentId = user?['id']?.toString();
        _mobile = mobileNumber;
        if (res['user'] != null && res['user']['name'] != null && res['user']['name'].toString().trim().isNotEmpty) {
          _parentName = res['user']['name'].toString().trim();
          await _prefs?.setString('veyho_cached_parent_name', _parentName!);
        }
        _mustChangePassword = res['mustChangePassword'] as bool? ?? false;
        final (storedTerms, storedPrivacy) = _readDeviceConsent(
          userId: _parentId,
          legacyMobile: mobileNumber,
          deviceUuid: deviceUuid,
        );
        _acceptedTermsVersion = res['acceptedTermsVersion'] as String? ??
            res['user']?['acceptedTermsVersion'] as String? ??
            storedTerms;
        _acceptedPrivacyVersion = res['acceptedPrivacyVersion'] as String? ??
            res['user']?['acceptedPrivacyVersion'] as String? ??
            storedPrivacy;

        if (_parentId != null && _parentId!.isNotEmpty) {
          if (_acceptedTermsVersion != null && _acceptedTermsVersion!.isNotEmpty) {
            await _prefs?.setString(
              _deviceConsentKey('terms', _parentId!, deviceUuid),
              _acceptedTermsVersion!,
            );
          }
          if (_acceptedPrivacyVersion != null && _acceptedPrivacyVersion!.isNotEmpty) {
            await _prefs?.setString(
              _deviceConsentKey('privacy', _parentId!, deviceUuid),
              _acceptedPrivacyVersion!,
            );
          }
        }

        await _persistParentUserSession();

        // Reset and load user-scoped read tracking
        _readNoticeIds.clear();
        _readClassUpdateIds.clear();
        await _loadReadNoticeIds();
        await _loadReadClassUpdateIds();

        if (res['user'] != null) {
          if (res['user']['schoolName'] != null && res['user']['schoolName'].toString().isNotEmpty) {
            _schoolName = res['user']['schoolName'].toString();
            await _prefs?.setString('veyho_cached_school_name', _schoolName);
          }
          if (res['user']['children'] != null) {
            final List childrenList = res['user']['children'];
            if (childrenList.isNotEmpty) {
              _children = childrenList.map<Child>((c) {
                final String dobFormatted = DateFormatter.formatDisplayDate(
                  c['dateOfBirth'],
                  fallback: '—',
                );

                return Child(
                  id: c['id'].toString(),
                  name: c['fullName'] ?? '${c['firstName']} ${c['lastName']}',
                  grade: '${c['className']} ${c['sectionName']}'.trim(),
                  enrollmentNo: c['grNumber']?.toString() ?? '1001',
                  dob: dobFormatted,
                  gender: c['gender'] ?? 'Male',
                  apaarId: c['apaarId']?.toString() ?? '—',
                  penNo: c['penNumber']?.toString() ?? '—',
                  studentId: c['id'].toString(),
                  photoUrl: c['photoUrl'] as String?,
                  rollNumber: (c['rollNumber'] ?? c['rollNo'] ?? c['roll_number'] ?? c['roll_no'])?.toString(),
                );
              }).toList();

              _currentChild = _children[0];
              await _prefs?.setString(
                'veyho_cached_children',
                json.encode(_children.map((c) => c.toJson()).toList()),
              );
              await _prefs?.setString('veyho_active_child_id', currentChild.id);
            }
          }
        }

        // Immediately restore any locally cached images for 0ms visual render & zero egress
        for (var child in _children) {
          final avatarBase64 = _prefs?.getString('veyho_child_avatar_${child.id}');
          if (avatarBase64 != null) {
            _setChildAvatarBase64(child.id, avatarBase64);
          }
        }
        final cachedLogo = _prefs?.getString('veyho_cached_school_logo');
        if (cachedLogo != null && cachedLogo.isNotEmpty) {
          _setSchoolLogoBase64(cachedLogo);
        }

        // Synchronize live profile (fetches SAS URLs and caches new/updated assets),
        // deferring dashboard syncs until mandatory password setup completes.
        if (!_mustChangePassword) {
          await fetchLiveProfile();

          if (_children.isNotEmpty) {
            await fetchLiveChildData(currentChild.id);
          }
        }

        notifyListeners();
        return true;
      }
    } catch (e) {
      debugPrint('API Login note: $e');
      rethrow;
    }

    return false;
  }

  // Change Password
  Future<Map<String, dynamic>> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    try {
      final wasMustChangePassword = _mustChangePassword;
      final res = await ApiService.post('/auth/change-password', {
        'currentPassword': currentPassword,
        'newPassword': newPassword,
      });

      if (res != null) {
        _mustChangePassword = false;
        final userJson = _prefs?.getString('veyho_parent_user');
        if (userJson != null) {
          try {
            final Map<String, dynamic> userData = json.decode(userJson);
            userData['mustChangePassword'] = false;
            await _prefs?.setString('veyho_parent_user', json.encode(userData));
          } catch (_) {}
        }
        notifyListeners();
        if (wasMustChangePassword) {
          fetchLiveProfile(silent: true);
        }
        return {'success': true};
      }
    } catch (e) {
      debugPrint('Change password error: $e');
      return {
        'success': false,
        'error': e.toString().replaceAll('Exception: ', ''),
      };
    }
    return {'success': false, 'error': 'Failed to change password'};
  }

  Future<void> logout() async {
    final owner = receiptOwner;
    _feeRequests.clear();
    _receiptIds.clear();
    _loggedIn = false;
    _mustChangePassword = false;
    _parentId = null;
    _examinationsEnabled = false;
    _mobile = null;
    _parentName = null;
    _acceptedTermsVersion = null;
    _acceptedPrivacyVersion = null;
    _activeLegalDocs = null;
    _schoolName = '';
    _schoolLogoUrl = null;
    _setSchoolLogoBase64(null);
    // Clear in-memory active state
    _childAvatars.clear();
    _childAvatarBytes.clear();
    _lastChildSyncTimes.clear();
    _children = [];
    _currentChild = null;
    _childNoticesDb.clear();
    _noticesDb.clear();
    _classUpdatesDb.clear();
    _teachersDb.clear();
    _attendanceDb.clear();
    _eventsDb.clear();
    _healthRecordsDb.clear();
    _feeTileCache.clear();
    if (owner != null) {
      try {
        (await receiptStore).logout(owner);
      } catch (_) {
        debugPrint('Receipt logout cleanup unavailable');
      }
    }
    _albumsDb.clear();
    _childAlbumsDb.clear();
    _readNoticeIds.clear();
    _readClassUpdateIds.clear();

    // Deactivate push device token on server before clearing local session
    await NotificationNavigationService.unregisterDeviceToken();

    // Clear session credentials and active user data
    await ApiService.clearTokens();
    await _prefs?.remove('veyho_parent_user');
    await _prefs?.remove('veyho_cached_school_name');
    await _prefs?.remove('veyho_cached_children');
    await _prefs?.remove('veyho_active_child_id');
    await _prefs?.remove('veyho_cached_parent_name');

    // NOTE: We intentionally retain 'veyho_child_avatar_${child.id}', 'veyho_cached_school_logo',
    // and version tags in SharedPreferences. This guarantees zero Azure egress cost and instant 0ms
    // image rendering on subsequent logins.
    notifyListeners();
  }

  // Update Child Avatar
  Future<void> updateChildAvatar(String childId, String? base64String) async {
    _setChildAvatarBase64(childId, base64String);
    if (base64String != null) {
      await _prefs?.setString('veyho_child_avatar_$childId', base64String);
    } else {
      await _prefs?.remove('veyho_child_avatar_$childId');
    }
    notifyListeners();
  }

  bool _isAttendanceLoading = false;
  bool get isAttendanceLoading => _isAttendanceLoading;

  Attendance _parseAttendanceData(Map<String, dynamic> attData) {
    final summary = attData['summary'] as Map<String, dynamic>? ?? {};
    final records = (attData['records'] as List<dynamic>? ?? []);
    final targetMonth = (attData['month'] as num?)?.toInt() ?? DateTime.now().month;
    final targetYear = (attData['year'] as num?)?.toInt() ?? DateTime.now().year;

    final Map<String, AttendanceCalendarDay> calMap = {};

    // Mark Sundays as Weekend by default
    final daysInMonth = DateTime(targetYear, targetMonth + 1, 0).day;
    int weekendCount = 0;
    for (int d = 1; d <= daysInMonth; d++) {
      final dt = DateTime(targetYear, targetMonth, d);
      if (dt.weekday == DateTime.sunday) {
        calMap[d.toString()] = AttendanceCalendarDay(
          status: 'W',
          reason: 'Sunday',
          date: dt,
        );
        weekendCount++;
      }
    }

    // Map attendance records from the server
    for (var r in records) {
      if (r['date'] != null) {
        final dateStr = r['date'].toString();
        final dt = DateTime.tryParse(dateStr);
        final dayNum = dateStr.split('-').last.replaceAll(RegExp(r'^0'), '');
        final s = (r['status'] ?? '').toString().toLowerCase();

        String charStatus = 'P';
        if (s == 'absent') {
          charStatus = 'A';
        } else if (s == 'late') {
          charStatus = 'L';
        } else if (s == 'half_day' || s == 'halfday') {
          charStatus = 'HD';
        } else if (s == 'school_holiday' || s == 'holiday') {
          charStatus = 'H';
        }

        calMap[dayNum] = AttendanceCalendarDay(
          status: charStatus,
          reason: r['reason']?.toString() ?? '',
          notes: r['notes']?.toString() ?? '',
          date: dt,
        );
      }
    }

    // Overlay school holidays for target month & year from academic year holiday calendar
    int holidayCount = (summary['holiday'] as num?)?.toInt() ?? 0;
    final yearHolidays = (_selectedAcademicYearId != null &&
            _academicYearHolidaysDb.containsKey(_selectedAcademicYearId))
        ? _academicYearHolidaysDb[_selectedAcademicYearId]!
        : _holidaysDb;

    for (final h in yearHolidays) {
      if (h.fullDate.year == targetYear && h.fullDate.month == targetMonth) {
        final dayNum = h.fullDate.day.toString();
        final existing = calMap[dayNum];
        // Overlay if there is no explicit teacher attendance record (or was generic Sunday 'W')
        if (existing == null || existing.status == 'W' || existing.status == '-') {
          calMap[dayNum] = AttendanceCalendarDay(
            status: 'H',
            reason: h.title,
            notes: h.type.isNotEmpty ? '${h.type} Holiday' : 'School Holiday',
            date: h.fullDate,
          );
          if (existing == null || existing.status != 'H') {
            holidayCount++;
          }
        }
      }
    }

    final present = (summary['present'] as num?)?.toInt() ?? 0;
    final absent = (summary['absent'] as num?)?.toInt() ?? 0;
    final late = (summary['late'] as num?)?.toInt() ?? 0;
    final halfDay = (summary['halfDay'] as num?)?.toInt() ?? 0;
    final totalWorkingDays = (summary['totalWorkingDays'] as num?)?.toInt() ?? (present + absent + late + halfDay);
    final percentage = (summary['attendancePercentage'] as num?)?.toInt() ?? (
      totalWorkingDays > 0 ? (((present + late + halfDay * 0.5) / totalWorkingDays) * 100).round() : 100
    );

    final monthName = DateFormat('MMMM yyyy').format(DateTime(targetYear, targetMonth));

    return Attendance(
      month: monthName,
      monthNumber: targetMonth,
      year: targetYear,
      summary: AttendanceSummary(
        present: present,
        absent: absent,
        late: late,
        halfDay: halfDay,
        holiday: holidayCount,
        weekend: weekendCount,
        totalWorkingDays: totalWorkingDays,
        attendancePercentage: percentage,
      ),
      calendar: calMap,
    );
  }

  Future<void> fetchAttendanceForMonth(String studentId, int month, int year) async {
    _isAttendanceLoading = true;
    notifyListeners();
    try {
      if (_holidaysDb.isEmpty) {
        await fetchAcademicYearsAndHolidays(silent: true);
      }
      final attData = await ParentApiService.getChildAttendance(studentId, month: month, year: year);
      if (attData['summary'] != null) {
        _attendanceDb[studentId] = _parseAttendanceData(attData);
      }
    } catch (e) {
      debugPrint('Error fetching attendance for month: $e');
    } finally {
      _isAttendanceLoading = false;
      notifyListeners();
    }
  }

  Future<void> fetchEvents(String studentId) async {
    _isEventsLoading = true;
    notifyListeners();
    try {
      final list = await ParentApiService.getChildEvents(studentId);
      final eventsList = list
          .map((e) => Event.fromJson(e as Map<String, dynamic>))
          .toList();
      _eventsDb[studentId] = eventsList;
    } catch (e) {
      debugPrint('Error fetching events: $e');
    } finally {
      _isEventsLoading = false;
      notifyListeners();
    }
  }

  Future<void> fetchNotices(String studentId, {bool forceFull = false}) async {
    await syncChildBroadcasts(studentId, forceFull: forceFull);
  }

  bool _isClassUpdatesLoading = false;
  bool get isClassUpdatesLoading => _isClassUpdatesLoading;

  Future<void> fetchClassUpdates(String studentId, {bool forceFull = false}) async {
    await syncChildBroadcasts(studentId, forceFull: forceFull);
  }

  Future<void> _loadCachedChildBroadcasts() async {
    if (_mobile == null || _mobile!.isEmpty) return;
    for (final child in _children) {
      // 1. Notices
      final noticeKey = 'veyho_parent_notices_${_mobile}_${child.id}';
      final rawNotices = _prefs?.getString(noticeKey);
      if (rawNotices != null && rawNotices.isNotEmpty) {
        try {
          final List decoded = json.decode(rawNotices);
          final list = decoded.map<Notice>((n) => Notice.fromJson(n as Map<String, dynamic>)).toList();
          _childNoticesDb[child.id] = list;
          if (_currentChild?.id == child.id) {
            _noticesDb = list;
          }
        } catch (e) {
          debugPrint('Error restoring cached notices for child ${child.id}: $e');
        }
      }

      // 2. Class Updates
      final updateKey = 'veyho_parent_class_updates_${_mobile}_${child.id}';
      final rawUpdates = _prefs?.getString(updateKey);
      if (rawUpdates != null && rawUpdates.isNotEmpty) {
        try {
          final List decoded = json.decode(rawUpdates);
          final list = decoded.map<ClassUpdate>((u) => ClassUpdate.fromJson(u as Map<String, dynamic>)).toList();
          _classUpdatesDb[child.id] = list;
        } catch (e) {
          debugPrint('Error restoring cached class updates for child ${child.id}: $e');
        }
      }
    }
  }

  Future<void> _saveCachedChildNotices(String studentId) async {
    if (_mobile == null || _mobile!.isEmpty || studentId.isEmpty) return;
    final key = 'veyho_parent_notices_${_mobile}_$studentId';
    final list = _childNoticesDb[studentId] ?? [];
    await _prefs?.setString(key, json.encode(list.map((n) => n.toJson()).toList()));
  }

  Future<void> _saveCachedChildClassUpdates(String studentId) async {
    if (_mobile == null || _mobile!.isEmpty || studentId.isEmpty) return;
    final key = 'veyho_parent_class_updates_${_mobile}_$studentId';
    final list = _classUpdatesDb[studentId] ?? [];
    await _prefs?.setString(key, json.encode(list.map((u) => u.toJson()).toList()));
  }

  Future<void> _loadCachedAlbums() async {
    if (_mobile == null || _mobile!.isEmpty) return;
    for (final child in _children) {
      final albumKey = 'veyho_parent_albums_${_mobile}_${child.id}';
      final rawAlbums = _prefs?.getString(albumKey);
      if (rawAlbums != null && rawAlbums.isNotEmpty) {
        try {
          final List decoded = json.decode(rawAlbums);
          final list = decoded.map<Album>((a) => Album.fromJson(a as Map<String, dynamic>)).toList();
          _childAlbumsDb[child.id] = list;
          if (_currentChild?.id == child.id) {
            _albumsDb = list;
          }
        } catch (e) {
          debugPrint('Error restoring cached albums for child ${child.id}: $e');
        }
      }
    }
    if (_currentChild != null && _childAlbumsDb.containsKey(_currentChild!.id)) {
      _albumsDb = _childAlbumsDb[_currentChild!.id] ?? [];
    }
  }

  Future<void> _saveCachedAlbums(String studentId) async {
    if (_mobile == null || _mobile!.isEmpty || studentId.isEmpty) return;
    final key = 'veyho_parent_albums_${_mobile}_$studentId';
    final list = _childAlbumsDb[studentId] ?? [];
    await _prefs?.setString(key, json.encode(list.map((a) => a.toJson()).toList()));
  }

  Future<void> _checkAndPurgePriorAcademicYearCache(AcademicYearItem activeYear) async {
    if (_mobile == null || _mobile!.isEmpty) return;

    final storedYearKey = 'veyho_active_academic_year_id_$_mobile';
    final lastKnownYearId = _prefs?.getString(storedYearKey);

    if (lastKnownYearId != null && lastKnownYearId != activeYear.id) {
      debugPrint('[AppState] Academic year rollover detected: $lastKnownYearId -> ${activeYear.id}');

      // 1. Reset delta sync watermarks for all children
      for (final child in _children) {
        await _prefs?.remove('veyho_last_child_broadcast_sync_${_mobile}_${child.id}');
      }

      // 2. Bound local notice & class update caches to current academic year startDate
      final threshold = activeYear.startDate;
      for (final child in _children) {
        final currentNotices = _childNoticesDb[child.id] ?? [];
        _childNoticesDb[child.id] = currentNotices.where((n) {
          return n.dateTime.isAfter(threshold) || n.dateTime.isAtSameMomentAs(threshold);
        }).toList();
        await _saveCachedChildNotices(child.id);

        final currentUpdates = _classUpdatesDb[child.id] ?? [];
        _classUpdatesDb[child.id] = currentUpdates.where((u) {
          return u.dateTime.isAfter(threshold) || u.dateTime.isAtSameMomentAs(threshold);
        }).toList();
        await _saveCachedChildClassUpdates(child.id);
      }

      if (_currentChild != null) {
        _noticesDb = _childNoticesDb[_currentChild!.id] ?? [];
      }

      // 3. Prune read ID sets so removed IDs don't leak memory
      final allValidNoticeIds = _childNoticesDb.values.expand((l) => l.map((n) => n.id)).toSet();
      _readNoticeIds.removeWhere((id) => !allValidNoticeIds.contains(id));
      await _saveReadNoticeIds();

      final allValidUpdateIds = _classUpdatesDb.values.expand((l) => l.map((u) => u.id)).toSet();
      _readClassUpdateIds.removeWhere((id) => !allValidUpdateIds.contains(id));
      await _saveReadClassUpdateIds();

      // 4. Purge prior academic year downloaded attachments and gallery media
      await AttachmentLocalStore.autoCleanupPriorAcademicYear(activeYear.startDate);
      await GalleryLocalStore.autoCleanupPriorAcademicYear(activeYear.startDate);

      await _prefs?.setString(storedYearKey, activeYear.id);
      notifyListeners();
    } else if (lastKnownYearId == null) {
      // First boot with this feature: establish baseline
      await _prefs?.setString(storedYearKey, activeYear.id);
      await AttachmentLocalStore.autoCleanupPriorAcademicYear(activeYear.startDate);
      await GalleryLocalStore.autoCleanupPriorAcademicYear(activeYear.startDate);
    }
  }

  Future<void> syncChildBroadcasts(String studentId, {bool forceFull = false, bool silent = false}) async {
    if (studentId.isEmpty) return;

    if (!silent) {
      _isNoticesLoading = true;
      _isClassUpdatesLoading = true;
      notifyListeners();
    }

    try {
      final watermarkKey = 'veyho_last_child_broadcast_sync_${_mobile}_$studentId';
      final lastSync = forceFull ? null : _prefs?.getString(watermarkKey);

      AcademicYearItem? activeYear;
      if (_academicYears.isNotEmpty) {
        activeYear = _academicYears.firstWhere(
          (y) => y.isCurrent,
          orElse: () => _academicYears.first,
        );
      }

      String? dateFrom;
      String? since;

      if (lastSync == null) {
        // Cold start or forced full refresh: bound to active academic year start date
        if (activeYear != null) {
          dateFrom = activeYear.startDate.toUtc().toIso8601String();
        }
      } else {
        // Delta sync
        since = lastSync;
      }

      final syncStartTime = DateTime.now().toUtc().toIso8601String();

      final result = await ParentApiService.getChildBroadcastsUnified(
        studentId,
        since: since,
        dateFrom: dateFrom,
      );

      // 1. Process Notices
      final incomingNotices = result.notices
          .map<Notice>((n) => Notice.fromJson(n as Map<String, dynamic>))
          .toList();

      List<Notice> mergedNotices;
      if (forceFull || lastSync == null) {
        mergedNotices = incomingNotices;
      } else {
        final existing = _childNoticesDb[studentId] ?? [];
        final Map<String, Notice> noticeMap = {for (var n in existing) n.id: n};
        for (final n in incomingNotices) {
          noticeMap[n.id] = n;
        }
        mergedNotices = noticeMap.values.toList();
      }

      // Sort descending by date/time
      mergedNotices.sort((a, b) => b.dateTime.compareTo(a.dateTime));

      // Bounded scoping: if active academic year is known, prune older than startDate
      if (activeYear != null) {
        final threshold = activeYear.startDate;
        mergedNotices = mergedNotices.where((n) {
          return n.dateTime.isAfter(threshold) || n.dateTime.isAtSameMomentAs(threshold);
        }).toList();
      }

      _childNoticesDb[studentId] = mergedNotices;
      if (_currentChild?.id == studentId) {
        _noticesDb = mergedNotices;
      }
      await _saveCachedChildNotices(studentId);

      // Track read status
      for (final n in mergedNotices) {
        if (n.isRead) {
          _readNoticeIds.add(n.id);
        }
      }
      await _saveReadNoticeIds();

      // 2. Process Class Updates
      final incomingUpdates = result.classUpdates
          .map<ClassUpdate>((u) => ClassUpdate.fromJson(u as Map<String, dynamic>))
          .toList();

      List<ClassUpdate> mergedUpdates;
      if (forceFull || lastSync == null) {
        mergedUpdates = incomingUpdates;
      } else {
        final existing = _classUpdatesDb[studentId] ?? [];
        final Map<String, ClassUpdate> updateMap = {for (var u in existing) u.id: u};
        for (final u in incomingUpdates) {
          updateMap[u.id] = u;
        }
        mergedUpdates = updateMap.values.toList();
      }

      mergedUpdates.sort((a, b) => b.dateTime.compareTo(a.dateTime));

      // Deduplicate by ID and content fingerprint
      final seenIds = <String>{};
      final seenFps = <String>{};
      final dedupedUpdates = <ClassUpdate>[];
      for (final u in mergedUpdates) {
        final fp = '${u.type.trim().toLowerCase()}_${u.subject.trim().toLowerCase()}_${u.title.trim().toLowerCase()}_${u.body.trim().toLowerCase()}_${u.date}';
        if (seenIds.add(u.id) && seenFps.add(fp)) {
          dedupedUpdates.add(u);
        }
      }

      // Bounded scoping
      List<ClassUpdate> finalUpdates = dedupedUpdates;
      if (activeYear != null) {
        final threshold = activeYear.startDate;
        finalUpdates = finalUpdates.where((u) {
          return u.dateTime.isAfter(threshold) || u.dateTime.isAtSameMomentAs(threshold);
        }).toList();
      }

      _classUpdatesDb[studentId] = finalUpdates;
      await _saveCachedChildClassUpdates(studentId);

      for (final u in finalUpdates) {
        if (u.isRead) {
          _readClassUpdateIds.add(u.id);
        }
      }
      await _saveReadClassUpdateIds();

      // Update sync watermark
      if (_mobile != null && _mobile!.isNotEmpty) {
        await _prefs?.setString(watermarkKey, syncStartTime);
      }
    } catch (e) {
      debugPrint('[AppState] Error during syncChildBroadcasts: $e');
    } finally {
      _isNoticesLoading = false;
      _isClassUpdatesLoading = false;
      if (!silent) {
        notifyListeners();
      }
    }
  }

  Future<void> _loadReadNoticeIds() async {
    if (_mobile == null || _mobile!.isEmpty) {
      _readNoticeIds = {};
      return;
    }
    final key = 'veyho_parent_read_notices_$_mobile';
    final list = _prefs?.getStringList(key) ?? [];
    _readNoticeIds = list.toSet();
  }

  Future<void> _saveReadNoticeIds() async {
    if (_mobile == null || _mobile!.isEmpty) return;
    final key = 'veyho_parent_read_notices_$_mobile';
    await _prefs?.setStringList(key, _readNoticeIds.toList());
  }

  Future<void> markNoticeAsRead(String id) async {
    if (id.isEmpty || _readNoticeIds.contains(id)) return;
    _readNoticeIds.add(id);
    await _saveReadNoticeIds();
    notifyListeners();
    ParentApiService.markNoticeRead(id).catchError((_) => false);
  }

  Future<void> markAllNoticesAsRead() async {
    final unread = notices.where((n) => !_readNoticeIds.contains(n.id)).map((n) => n.id).toList();
    if (unread.isEmpty) return;
    _readNoticeIds.addAll(unread);
    await _saveReadNoticeIds();
    notifyListeners();
    if (currentChild.id.isNotEmpty) {
      ParentApiService.markAllNoticesRead(currentChild.id).catchError((_) => false);
    }
  }

  Future<void> _loadReadClassUpdateIds() async {
    if (_mobile == null || _mobile!.isEmpty) {
      _readClassUpdateIds = {};
      return;
    }
    final key = 'veyho_parent_read_class_updates_$_mobile';
    final list = _prefs?.getStringList(key) ?? [];
    _readClassUpdateIds = list.toSet();
  }

  Future<void> _saveReadClassUpdateIds() async {
    if (_mobile == null || _mobile!.isEmpty) return;
    final key = 'veyho_parent_read_class_updates_$_mobile';
    await _prefs?.setStringList(key, _readClassUpdateIds.toList());
  }

  Future<void> markClassUpdateAsRead(String id) async {
    if (id.isEmpty || _readClassUpdateIds.contains(id)) return;
    _readClassUpdateIds.add(id);
    await _saveReadClassUpdateIds();
    notifyListeners();
    ParentApiService.markNoticeRead(id).catchError((_) => false);
  }

  Future<void> markAllClassUpdatesAsRead() async {
    final unread = classUpdates.where((u) => !_readClassUpdateIds.contains(u.id)).map((u) => u.id).toList();
    if (unread.isEmpty) return;
    _readClassUpdateIds.addAll(unread);
    await _saveReadClassUpdateIds();
    notifyListeners();
    for (final id in unread) {
      ParentApiService.markNoticeRead(id).catchError((_) => false);
    }
  }

  SchoolWorkingHours? _schoolWorkingHours;
  SchoolWorkingHours get schoolWorkingHours => _schoolWorkingHours ?? SchoolWorkingHours();

  int get unreadTeacherMessagesCount {
    final list = teachers;
    int count = 0;
    for (final t in list) {
      count += t.unreadCount;
    }
    return count;
  }

  List<Notice> get notices => _childNoticesDb[currentChild.id] ?? _noticesDb;
  List<ClassUpdate> get classUpdates => _classUpdatesDb[currentChild.id] ?? [];
  List<Teacher> get teachers => _teachersDb[currentChild.id] ?? (_teachersDb.values.isNotEmpty ? _teachersDb.values.first : []);
  Attendance get attendance => _attendanceDb[currentChild.id] ?? (_attendanceDb.values.isNotEmpty ? _attendanceDb.values.first : Attendance(month: '—', summary: AttendanceSummary(present: 0, absent: 0, holiday: 0, weekend: 0), calendar: {}));
  List<Event> get events => _eventsDb[currentChild.id] ?? (_eventsDb.values.isNotEmpty ? _eventsDb.values.first : []);
  FeeTile get fees => _feeTileCache.forChild(currentChild.id);
  List<Album> get albums => _childAlbumsDb[currentChild.id] ?? _albumsDb;
  List<Holiday> get holidays => getHolidaysForYear(_selectedAcademicYearId);

  List<Holiday> getHolidaysForYear(String? yearId) {
    if (yearId != null && _academicYearHolidaysDb.containsKey(yearId)) {
      return _academicYearHolidaysDb[yearId]!;
    }
    return _holidaysDb;
  }
  bool get examinationsEnabled => _loggedIn && _examinationsEnabled;
  List<Book> get books => _booksDb[currentChild.id] ?? [];

  // Fetch active chat thread for current child
  Future<void> fetchChatForActiveChild() async {
    if (currentChild.id.isEmpty) return;
    try {
      final res = await ParentApiService.getChatThread(currentChild.id);
      bool workingHoursChanged = false;
      if (res['schoolWorkingHours'] != null) {
        final hadHours = _schoolWorkingHours != null;
        _schoolWorkingHours = SchoolWorkingHours.fromJson(res['schoolWorkingHours'] as Map<String, dynamic>?);
        workingHoursChanged = !hadHours;
      }
      final threadId = res['threadId']?.toString();
      final staffId = (res['teacherId'] ?? res['staffId'])?.toString();
      final teacherName = res['teacherName']?.toString() ?? 'Class Teacher';
      final msgsJson = res['messages'] as List<dynamic>? ?? [];
      final msgs = msgsJson.map((m) => Message.fromJson(m as Map<String, dynamic>)).toList();
      final uCount = res['parentUnreadCount'] as int? ?? 0;

      DateTime? lastMsgAt;
      if (msgs.isNotEmpty) {
        try {
          lastMsgAt = DateTime.parse(msgs.last.timestamp).toLocal();
        } catch (_) {}
      }

      final list = _teachersDb[currentChild.id] ?? [];
      // Standardize teacher lookup by matching both staffId and threadId — DO NOT link to classTeacher
      final idx = list.indexWhere((t) =>
        (staffId != null && t.matches(staffId)) ||
        (threadId != null && t.matches(threadId))
      );

      final existing = idx != -1 ? list[idx] : null;
      final bool unchanged = !workingHoursChanged &&
          existing != null &&
          existing.threadId == (threadId ?? existing.threadId) &&
          existing.staffId == (staffId ?? existing.staffId) &&
          existing.unreadCount == uCount &&
          existing.messages.length == msgs.length &&
          (msgs.isEmpty ||
              (existing.messages.last.id == msgs.last.id &&
                  existing.messages.last.readAt == msgs.last.readAt &&
                  existing.messages.last.isDeleted == msgs.last.isDeleted));

      final resolvedId = existing?.id ?? staffId ?? threadId ?? 'ct_${currentChild.id}';
      final teacherEntry = Teacher(
        id: resolvedId,
        staffId: staffId ?? existing?.staffId,
        threadId: threadId ?? existing?.threadId,
        name: existing != null && existing.name.isNotEmpty ? existing.name : teacherName,
        subject: existing != null && existing.subject.isNotEmpty ? existing.subject : 'Class Teacher',
        subjects: existing?.subjects ?? [],
        teacherClass: existing?.teacherClass ?? currentChild.grade,
        isClassTeacher: existing?.isClassTeacher ?? true,
        lastMessage: msgs.isNotEmpty ? msgs.last.text : existing?.lastMessage,
        lastMessageAt: lastMsgAt ?? existing?.lastMessageAt,
        unreadCount: uCount,
        unread: uCount > 0,
        messages: msgs,
      );

      if (idx != -1) {
        list[idx] = teacherEntry;
      } else {
        list.insert(0, teacherEntry);
      }
      _teachersDb[currentChild.id] = list;
      if (!unchanged) {
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error fetching chat for child: $e');
    }
  }

  // Mark teacher conversation as read
  void markTeacherChatRead(String teacherId) {
    final list = _teachersDb[currentChild.id] ?? [];
    final idx = list.indexWhere((t) => t.matches(teacherId));
    if (idx != -1) {
      list[idx].unreadCount = 0;
      list[idx].unread = false;
      notifyListeners();
    }
    if (currentChild.id.isNotEmpty) {
      ParentApiService.markChatThreadRead(currentChild.id).catchError((_) => false);
    }
  }

  // Delta polling for active teacher chat
  Future<void> pollChatDelta(String teacherId) async {
    if (currentChild.id.isEmpty) return;
    final list = _teachersDb[currentChild.id] ?? [];
    final idx = list.indexWhere((t) => t.matches(teacherId));
    if (idx == -1) return;

    String? latestTime;
    if (list[idx].messages.isNotEmpty) {
      final lastMsg = list[idx].messages.last;
      if (DateTime.tryParse(lastMsg.timestamp) != null) {
        latestTime = lastMsg.timestamp;
      }
    }

    try {
      final res = await ParentApiService.getChatDeltaMessages(currentChild.id, since: latestTime);
      final msgsJson = res['messages'] as List<dynamic>? ?? [];
      if (msgsJson.isNotEmpty) {
        bool hasInbound = false;
        for (var m in msgsJson) {
          final parsed = Message.fromJson(m as Map<String, dynamic>);
          final existingIdx = list[idx].messages.indexWhere((e) => e.id == parsed.id);
          if (existingIdx != -1) {
            list[idx].messages[existingIdx] = parsed;
          } else {
            list[idx].messages.add(parsed);
          }
          if (parsed.sender == 'teacher') {
            hasInbound = true;
          }
          list[idx].lastMessage = parsed.text;
          try {
            list[idx].lastMessageAt = DateTime.parse(parsed.timestamp).toLocal();
          } catch (_) {}
        }
        // Since the parent is actively watching this chat, automatically mark new incoming messages as read
        if (hasInbound) {
          list[idx].unreadCount = 0;
          list[idx].unread = false;
          ParentApiService.markChatThreadRead(currentChild.id).catchError((_) => false);
        }
        notifyListeners();
      }
    } catch (_) {}
  }

  // Soft delete a message
  Future<void> deleteParentMessage(String teacherId, String messageId) async {
    final list = _teachersDb[currentChild.id] ?? [];
    final idx = list.indexWhere((t) => t.matches(teacherId));
    if (idx != -1) {
      final msgIdx = list[idx].messages.indexWhere((m) => m.id == messageId);
      if (msgIdx != -1) {
        final m = list[idx].messages[msgIdx];
        list[idx].messages[msgIdx] = Message(
          id: m.id,
          text: 'This message was deleted',
          sender: m.sender,
          timestamp: m.timestamp,
          readAt: m.readAt,
          isDeleted: true,
          status: m.status,
        );
        notifyListeners();
      }
    }
    if (currentChild.id.isNotEmpty) {
      ParentApiService.deleteChatMessage(currentChild.id, messageId).catchError((_) => false);
    }
  }

  // Message Teacher with optimistic append and status updates
  void addParentMessage(String teacherId, String text) {
    final list = _teachersDb[currentChild.id] ?? [];
    final idx = list.indexWhere((t) => t.matches(teacherId));
    final now = DateTime.now();
    final timeIso = now.toIso8601String();
    
    final tempId = "temp_${now.millisecondsSinceEpoch}";
    final newMsg = Message(
      id: tempId,
      text: text,
      sender: 'parent',
      timestamp: timeIso,
      status: 'sending',
    );

    if (idx != -1) {
      list[idx].messages.add(newMsg);
      list[idx].lastMessage = text;
      list[idx].lastMessageAt = now;
      notifyListeners();
    }

    if (currentChild.id.isNotEmpty) {
      ParentApiService.sendMessage(currentChild.id, text).then((res) {
        final currentList = _teachersDb[currentChild.id] ?? [];
        final currentIdx = currentList.indexWhere((t) => t.matches(teacherId));
        if (currentIdx != -1 && res['id'] != null) {
          final mIdx = currentList[currentIdx].messages.indexWhere((m) => m.id == tempId);
          if (mIdx != -1) {
            currentList[currentIdx].messages[mIdx] = Message(
              id: res['id'].toString(),
              text: text,
              sender: 'parent',
              timestamp: res['createdAt']?.toString() ?? timeIso,
              status: 'sent', // Single Tick once server confirms receipt
            );
            notifyListeners();
          }
        }
      }).catchError((e) {
        debugPrint('API message send note: $e');
      });
    }
  }

  // Reserve Library Book
  void reserveBook(String bookId) {
    final list = _booksDb[currentChild.id] ?? [];
    final idx = list.indexWhere((b) => b.id == bookId);
    if (idx != -1) {
      final now = DateTime.now();
      final dateStr = "${now.day.toString().padLeft(2, '0')}-${now.month.toString().padLeft(2, '0')}-${now.year}";
      
      list[idx].status = 'Reserved';
      final original = list[idx];
      list[idx] = Book(
        id: original.id,
        title: original.title,
        author: original.author,
        status: 'Reserved',
        reserveDate: dateStr,
        issueDate: original.issueDate,
        dueDate: original.dueDate,
      );
      notifyListeners();
    }
  }
}
