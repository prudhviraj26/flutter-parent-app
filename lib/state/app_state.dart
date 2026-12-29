import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';


import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/monthly_feed_store.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../models/broadcast_snapshot.dart';
import '../models/fee_tile.dart';
import '../utils/date_formatter.dart';
import '../services/api_service.dart';
import '../services/receipt_storage_service.dart';
import '../services/device_info_service.dart';
import '../services/parent_api_service.dart';
import '../services/media_cache.dart';
import '../services/notification_navigation_service.dart';

enum AuthBootstrapResult {
  authenticated,
  offlineAuthenticated,
  unauthenticated,
}

enum LoadIssue { failed, denied }

enum _Resource { profile, teachers, calendar, dashboard, attendance, month, events, health, gallery, broadcasts, chat, delta }

class _ProfileRefresh {
  final done = Completer<void>();
  bool manual = false;
  bool visible = false;
  String? dashboardChild;
}

class _FeedRefresh {
  _FeedRefresh(this.scope, this.full, this.targetId, this.manual);

  final String? scope;
  final bool full;
  final bool manual;
  final String? targetId;
  final done = Completer<void>();
}

class AppState extends ChangeNotifier {
  Object _session = Object();
  Object get session => _session;
  _ProfileRefresh? _profileRequest;
  final _dashboards = <String, Future<void>>{};
  final _feedRequests = <String, _FeedRefresh>{};
  final _latest = <(String, _Resource), Object>{};
  final _loading = <(String, _Resource)>{};

  // One outstanding read per child and resource. A different filter replaces
  // the slot so returning to the first filter never joins a superseded request.
  final _reads = <(String, _Resource), (Object?, Future<void>)>{};

  Future<void> _read(String id, _Resource part, Future<void> Function() start, {
    Object? filter,
    bool join = true,
    bool visible = false,
  }) {
    if (!_linked(id)) return Future.value();
    final key = (id, part);
    final pending = _reads[key];
    if (join && pending != null && pending.$1 == filter) {
      if (visible && _loading.add(key)) notifyListeners();
      return pending.$2;
    }
    final done = Completer<void>();
    _reads[key] = (filter, done.future);
    Future<void> run() async {
      try {
        await start();
        done.complete();
      } catch (error, stack) {
        done.completeError(error, stack);
      } finally {
        if (_reads[key]?.$2 == done.future) _reads.remove(key);
      }
    }
    unawaited(run());
    return done.future;
  }

  final _issues = <(String, _Resource), LoadIssue>{};

  // Keep failures scoped like the reads themselves. Empty successful responses
  // clear a previous error just as populated responses do.
  void _failed(String id, _Resource part, Object error) {
    final key = (id, part);
    if (error is ApiFailure && error.denied) {
      _issues[key] = LoadIssue.denied;
    } else {
      // A connectivity error cannot restore previously denied access.
      _issues.putIfAbsent(key, () => LoadIssue.failed);
    }
  }

  LoadIssue? _issue(_Resource part) => _issues[(currentChild.id, part)];
  LoadIssue? get profileIssue => _issues[('', _Resource.profile)];
  LoadIssue? get holidayIssue => _issues[('', _Resource.calendar)];
  LoadIssue? get eventsIssue => _issue(_Resource.events);
  LoadIssue? get teachersIssue => _issue(_Resource.teachers);
  LoadIssue? get galleryIssue => _issue(_Resource.gallery);
  LoadIssue? get healthIssue => _issue(_Resource.health);
  bool get hasHealthData => _healthRecordsDb.containsKey(currentChild.id);
  LoadIssue? get feedIssue => _issue(_Resource.broadcasts);
  LoadIssue? get chatIssue {
    final thread = _issue(_Resource.chat), delta = _issue(_Resource.delta);
    if (thread == LoadIssue.denied || delta == LoadIssue.denied) return LoadIssue.denied;
    return thread ?? delta;
  }
  LoadIssue? attendanceIssue(int year, int month) =>
      _issue(_isCurrentMonth(year, month) ? _Resource.attendance : _Resource.month);
  LoadIssue? get homeIssue => profileIssue ?? feedIssue ?? eventsIssue ?? galleryIssue ??
      _issue(_Resource.attendance) ?? teachersIssue ?? healthIssue ?? holidayIssue;

  bool _linked(String id) =>
      _loggedIn && id.isNotEmpty && _children.any((c) => c.id == id);

  String? resolveChildId(String id) {
    if (!_loggedIn || id.isEmpty) return null;
    if (_linked(id)) return id;
    for (final child in _children) {
      if (child.studentId == id) return child.id;
    }
    return null;
  }

  // Keep the last token even after completion so an older dashboard response
  // cannot overwrite a more recent screen refresh.
  Object _begin(String id, _Resource part, {bool visible = false}) {
    final key = (id, part);
    final token = _latest[key] = Object();
    if (visible) {
      _loading.add(key);
      notifyListeners();
    }
    return token;
  }

  bool _owns(String id, _Resource part, Object token) =>
      _latest[(id, part)] == token && _linked(id);

  void _finish(String id, _Resource part, Object token) {
    if (_latest[(id, part)] != token) return;
    _loading.remove((id, part));
    notifyListeners();
  }

  void _invalidateRequests() {
    _session = Object();
    _issues.clear();
    _profileRequest = null;
    _calendarLoad = null;
    _calendarRequest = null;
    _reads.clear();
    _dashboards.clear();
    _feedRequests.clear();
    _latest.clear();
    _loading.clear();
    _feeLoads.clear();
    _feeRequests.clear();
    _isHolidaysLoading = false;
    _lastSyncTime = null;
  }

  SharedPreferences? _prefs;

  // Language & Session
  String _language = 'en';
  bool _loggedIn = false;
  String? _parentId;
  String? _feedSchoolId;
  MonthlyFeedStore? get _feedStore {
    final school = _feedSchoolId, parent = _parentId;
    if (!_loggedIn || school == null || school.isEmpty || parent == null || parent.isEmpty) return null;
    return MonthlyFeedStore(school, parent);
  }
  String? _mobile;
  String? _parentName;
  String? _cachedDeviceUuid;

  // Selected Child Specs
  Child? _currentChild;
  List<Child> _children = [];

  // Child Avatars mapping
  final Map<String, String> _childAvatars = {};


  final _feeds = <String, BroadcastSnapshot>{};
  bool get hasCommunicationFeed => _feedFor(currentChild.id) != null;
  String? _liveScope;
  Object? _calendarRequest;
  bool get isNoticesLoading => _loading.contains((currentChild.id, _Resource.broadcasts));
  final Set<String> _readNoticeIds = {};
  Set<String> get readNoticeIds => _readNoticeIds;
  bool isNoticeRead(String id) => _readNoticeIds.contains(id);
  int get unreadNoticesCount => notices.where((n) => !isNoticeRead(n.id)).length;
  final Set<String> _readClassUpdateIds = {};
  Set<String> get readClassUpdateIds => _readClassUpdateIds;
  bool isClassUpdateRead(String id) => _readClassUpdateIds.contains(id);
  int get unreadClassUpdatesCount => classUpdates.where((u) => !isClassUpdateRead(u.id)).length;
  final Map<String, List<Teacher>> _teachersDb = {};
  final Map<String, Attendance> _attendanceDb = {};
  final Map<String, List<Event>> _eventsDb = {};
  bool get isEventsLoading => _loading.contains((currentChild.id, _Resource.events));
  final Map<String, HealthRecord> _healthRecordsDb = {};
  bool get isHealthLoading => _loading.contains((currentChild.id, _Resource.health));
  HealthRecord getChildHealthRecord(String studentId) =>
      _healthRecordsDb[studentId] ?? HealthRecord.empty(studentId);
  final FeeTileCache _feeTileCache = FeeTileCache();

  final Map<String, List<Album>> _childAlbumsDb = {};
  bool get isGalleryLoading => _loading.contains((currentChild.id, _Resource.gallery));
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
  final _feeLoads = <String, Future<Map<String, dynamic>>>{};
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
    _invalidateRequests();
    _lifecycle.dispose();
    _feeUpdates.close();
    super.dispose();
  }

  Future<Map<String, dynamic>> loadFees(String student, {bool background = false}) async {
    final pending = _feeLoads[student] ??= _loadFees(student);
    final token = _feeRequests[student];
    try {
      final result = await pending;
      if (background && receiptOwner != null && !_feeUpdates.isClosed &&
          _feeRequests[student] == token) {
        _feeUpdates.add(result);
      }
      return result;
    } finally {
      if (_feeLoads[student] == pending) _feeLoads.remove(student);
    }
  }

  Future<Map<String, dynamic>> _loadFees(String student) async {
    final owner = _session;
    final parent = receiptOwner;
    final request = _feeRequests[student] = Object();
    final revision = _yearRevision;
    final result = await ParentApiService.getChildFees(student);
    if (revision != _yearRevision) throw StateError("Academic year changed");
    if (owner != _session) throw StateError('Session ended');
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
    }
    if (owner != _session || revision != _yearRevision || _feeRequests[student] != request) {
      throw StateError('Fee request expired');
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
    final owner = _session;
    final refreshToken = await ApiService.getRefreshToken();
    if (owner != _session) return AuthBootstrapResult.unauthenticated;
    if (refreshToken == null || refreshToken.isEmpty) {
      _loggedIn = false;
      return AuthBootstrapResult.unauthenticated;
    }

    try {
      final refreshed = await ApiService.refreshTokenSilently();
      if (owner != _session) return AuthBootstrapResult.unauthenticated;
      if (refreshed) {
        _loggedIn = true;
        // Silent session re-hydration: Proactively pull ground-truth profile so new fields/models reflect immediately
        try {
          await fetchLiveProfile(silent: true).timeout(const Duration(seconds: 4));
        } on TimeoutException {
          // The original refresh continues while the home screen opens.
        }
        if (owner != _session) return AuthBootstrapResult.unauthenticated;
        return AuthBootstrapResult.authenticated;
      }
    } catch (e) {
      debugPrint('[AppState] Splash proactive refresh error: $e');
    }

    // Offline tolerance check: if refresh failed due to network, check if we have cached user info
    final checkToken = await ApiService.getRefreshToken();
    if (owner != _session) return AuthBootstrapResult.unauthenticated;
    if (checkToken != null && checkToken.isNotEmpty && _loggedIn) {
      return AuthBootstrapResult.offlineAuthenticated;
    }

    _loggedIn = false;
    return AuthBootstrapResult.unauthenticated;
  }

  void _restoreProfile() {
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

  }

  // Load preferences from local storage
  Future<void> _initPreferences() async {
    _prefs = await SharedPreferences.getInstance();


    // Load language preference
    _language = _prefs?.getString('veyho_app_language') ?? 'en';

    final rawSession = _prefs?.getString('veyho_parent_user');
    if (rawSession != null) {
      try {
        final data = jsonDecode(rawSession);
        if (data['loggedIn'] == true && data['role'] == 'parent' &&
            data['schoolId'] != null && data['userId'] != null &&
            _prefs?.getString('veyho_profile_owner') ==
                MonthlyFeedStore(data['schoolId'], data['userId']).owner) {
          _restoreProfile();
        } else {
          await _clearProfilePreferences();
        }
      } catch (_) {
        await _clearProfilePreferences();
      }
    } else {
      await _clearProfilePreferences();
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
          _feedSchoolId = userData['schoolId'] as String?;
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
        final active = _acceptCalendar(decoded);
        if (active != null) {
          _liveScope = _yearScope(active);
        } else {
          _noYear();
        }
      } catch (e) {
        debugPrint('Error restoring cached academic years: $e');
      }
    }

    // Load child avatars
    for (var child in _children) {
      final avatarBase64 = _prefs?.getString('veyho_${_feedStore?.owner}_child_avatar_${child.id}');
      if (avatarBase64 != null) {
        _setChildAvatarBase64(child.id, avatarBase64);
      }
    }

    // Load cached child broadcasts (notices & class updates)
    await _loadCachedChildBroadcasts();

    // Load cached gallery albums
    await _loadCachedAlbums();

    notifyListeners();

    if (_loggedIn) {
      fetchLiveProfile(silent: true);
    }
  }

  /// Download an image once and cache it as base64 in local device storage
  Future<bool> _cacheImageLocally(
    String url,
    String prefKey,
    void Function(String base64Data) onCached,
  ) async {
    final request = _profileRequest;
    try {
      final res = await ApiService.transfer(
        const Duration(seconds: 15), (client) => client.get(Uri.parse(url)),
      );
      if (request != _profileRequest) return false;
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        final b64 = base64Encode(res.bodyBytes);
        await _prefs?.setString(prefKey, b64);
        if (request != _profileRequest) return false;
        onCached(b64);
        notifyListeners();
        return true;
      }
    } catch (e) {
      debugPrint('Profile image unavailable');
    }
    return false;
  }

  bool get isLoadingLive => _profileRequest?.visible ?? false;
  DateTime? _lastSyncTime;

  /// Automatic resumes can reuse a recent refresh. Pull-to-refresh bypasses
  /// the cooldown, but still awaits equivalent work already in progress.
  Future<void> syncLiveData({bool force = false}) async {
    if (!_loggedIn) return;
    if (!force &&
        _profileRequest == null &&
        _lastSyncTime != null &&
        DateTime.now().difference(_lastSyncTime!).inSeconds < 5) {
      await _dashboards[currentChild.id];
      return;
    }
    await fetchLiveProfile(silent: !force, forceChild: force);
  }

  Future<void> fetchLiveProfile({
    bool silent = false,
    bool forceChild = false,
  }) async {
    if (!_loggedIn) return;
    final active = _profileRequest;
    // Profile data belongs to the account. Once it has loaded, only join
    // the remaining dashboard work if it belongs to the selected child.
    if (active != null &&
        (active.dashboardChild == null || active.dashboardChild == currentChild.id)) {
      if (forceChild) active.manual = true;
      if (!silent && !active.visible) {
        active.visible = true;
        notifyListeners();
      }
      return active.done.future;
    }

    final request = _profileRequest = _ProfileRefresh()
      ..manual = forceChild
      ..visible = !silent;
    try {
      if (!silent) notifyListeners();
      await _loadProfile(request);
      if (request != _profileRequest || _children.isEmpty) return;
      final id = currentChild.id;
      request.dashboardChild = id;
      await fetchLiveChildData(id, force: request.manual);
    } finally {
      request.done.complete();
      if (request == _profileRequest) {
        _profileRequest = null;
        notifyListeners();
      }
    }
  }

  Future<void> _loadProfile(_ProfileRefresh request) async {
    try {
      final healthRequests = {
        for (final child in _children) child.id: _latest[(child.id, _Resource.health)],
      };
      final profile = await ParentApiService.getProfile();
      if (request != _profileRequest) return;
      if (profile['children'] is! List) throw const FormatException('Missing linked children');
      _issues.remove(('', _Resource.profile));
      _examinationsEnabled = profile['examinationsEnabled'] == true &&
          (profile['children'] as List?)?.isNotEmpty == true;
      final oldStore = _feedStore;
      _feedSchoolId = profile['schoolId']?.toString();
      final fetchedParentId = profile['id']?.toString();
      if (fetchedParentId != null && fetchedParentId.isNotEmpty) {
        _parentId = fetchedParentId;
      }
      if (oldStore != null && oldStore.owner != _feedStore?.owner) {
        _issues.clear();
        _invalidateYear();
        _yearUnavailable = false;
        _selectedAcademicYearId = null;
        _calendarRequest = null;
        _calendarLoad = null;
        _isHolidaysLoading = false;
        _latest.clear();
        _loading.clear();
        _reads.clear();
        _dashboards.clear();
        unawaited(MediaCache(oldStore.owner).clear());
        _childAvatars.clear();
        _childAvatarBytes.clear();
        _academicYears = [];
        _academicYearHolidaysDb.clear();
        _holidaysDb = [];
        _setSchoolLogoBase64(null);
        await _clearProfilePreferences();
        if (request != _profileRequest) return;
        _feeds.clear();
        _liveScope = null;
        _readNoticeIds.clear();
        _readClassUpdateIds.clear();
        _feedRequests.clear();
        _latest.removeWhere((key, _) => key.$2 == _Resource.broadcasts);
        _loading.removeWhere((key) => key.$2 == _Resource.broadcasts);
      }
      final deviceUuid = await _getDeviceUuid();
      if (request != _profileRequest) return;
      final serverTerms = profile['acceptedTermsVersion'] as String?;
      final serverPrivacy = profile['acceptedPrivacyVersion'] as String?;
      if (serverTerms != null && serverTerms.isNotEmpty) {
        _acceptedTermsVersion = serverTerms;
        if (_parentId != null && _parentId!.isNotEmpty) {
          await _prefs?.setString(_deviceConsentKey('terms', _parentId!, deviceUuid), serverTerms);
          if (request != _profileRequest) return;
        }
      }
      if (serverPrivacy != null && serverPrivacy.isNotEmpty) {
        _acceptedPrivacyVersion = serverPrivacy;
        if (_parentId != null && _parentId!.isNotEmpty) {
          await _prefs?.setString(_deviceConsentKey('privacy', _parentId!, deviceUuid), serverPrivacy);
          if (request != _profileRequest) return;
        }
      }
      final profileOwner = _feedStore?.owner;
      if (profileOwner != null) await _prefs?.setString('veyho_profile_owner', profileOwner);
      if (request != _profileRequest) return;
      await _persistParentUserSession();
      if (request != _profileRequest) return;
      if (profile['name'] != null && profile['name'].toString().trim().isNotEmpty) {
        _parentName = profile['name'].toString().trim();
        await _prefs?.setString('veyho_cached_parent_name', _parentName!);
        if (request != _profileRequest) return;
      }

      if (profile['schoolName'] != null && profile['schoolName'].toString().isNotEmpty) {
        _schoolName = profile['schoolName'].toString();
        await _prefs?.setString('veyho_cached_school_name', _schoolName);
        if (request != _profileRequest) return;
      }

      if (profile['schoolLogoUrl'] != null && profile['schoolLogoUrl'].toString().isNotEmpty) {
        _schoolLogoUrl = profile['schoolLogoUrl'].toString();
        await _prefs?.setString('veyho_cached_school_logo_url', _schoolLogoUrl!);
        if (request != _profileRequest) return;

        // Extract clean asset path (before SAS ? query) to detect if image file changed on server
        final cleanLogoPath = _schoolLogoUrl!.split('?').first;
        final cachedLogoPath = _prefs?.getString('veyho_cached_school_logo_path');
        if (_schoolLogoBase64 == null || cachedLogoPath != cleanLogoPath) {
          final saved = await _cacheImageLocally(_schoolLogoUrl!, 'veyho_cached_school_logo', (b64) {
            _setSchoolLogoBase64(b64);
          });
          if (request != _profileRequest) return;
          if (saved) await _prefs?.setString('veyho_cached_school_logo_path', cleanLogoPath);
          if (request != _profileRequest) return;
        }
      }

      if (profile['children'] is List) {
        final selectedId = _currentChild?.id ?? _prefs?.getString('veyho_active_child_id');
        final previousIds = _children.map((child) => child.id).toSet();
        final List childrenList = profile['children'];
        _children = childrenList.map<Child>((c) {
          final String dobFormatted = DateFormatter.formatDisplayDate(
            c['dateOfBirth'],
            fallback: '—',
          );

          final id = c['id'].toString();
          if (healthRequests[id] == _latest[(id, _Resource.health)] &&
              c['healthRecord'] is Map<String, dynamic>) {
            _healthRecordsDb[c['id'].toString()] =
                HealthRecord.fromJson(c['healthRecord'] as Map<String, dynamic>);
          }

          return Child(
            id: c['id'].toString(),
            name: c['fullName'] ?? '${c['firstName']} ${c['lastName']}',
            grade: '${c['className']} ${c['sectionName']}'.trim(),
            enrollmentNo: c['grNumber']?.toString() ?? '',
            dob: dobFormatted,
            gender: c['gender'] ?? 'Male',
            apaarId: c['apaarId']?.toString() ?? '—',
            penNo: c['penNumber']?.toString() ?? '—',
            studentId: c['id'].toString(),
            photoUrl: c['photoUrl'] as String?,
            rollNumber: (c['rollNumber'] ?? c['rollNo'] ?? c['roll_number'] ?? c['roll_no'])?.toString(),
          );
        }).toList();
        final idx = _children.indexWhere((c) => c.id == selectedId);
        _currentChild = _children.isEmpty ? null : _children[idx < 0 ? 0 : idx];
        final linkedIds = _children.map((c) => c.id).toSet();
        final removed = previousIds.difference(linkedIds);
        if (removed.isNotEmpty) {
          _feeTileCache.clear();
          final owner = _feedStore?.owner;
          for (final id in removed) {
            _childAvatars.remove(id);
            _childAvatarBytes.remove(id);
            _teachersDb.remove(id);
            _eventsDb.remove(id);
            _booksDb.remove(id);
            _feedRequests.remove(id);
            if (owner != null) {
              await _prefs?.remove('veyho_${owner}_child_avatar_$id');
              await _prefs?.remove('veyho_${owner}_child_avatar_path_$id');
              if (request != _profileRequest) return;
            }
          }
        }
        _childAlbumsDb.removeWhere((id, _) => !linkedIds.contains(id));
        _images.removeWhere((id, _) => !linkedIds.contains(id));
        _documents.removeWhere((id, _) => !linkedIds.contains(id));
        await _media?.prune(linkedIds, null, () => request == _profileRequest);
        if (request != _profileRequest) return;
        _issues.removeWhere((key, _) => key.$1.isNotEmpty && !linkedIds.contains(key.$1));
        _reads.removeWhere((key, _) => !linkedIds.contains(key.$1));
        _latest.removeWhere((key, _) => !linkedIds.contains(key.$1));
        _loading.removeWhere((key) => !linkedIds.contains(key.$1));
        _dashboards.removeWhere((id, _) => !linkedIds.contains(id));
        _feeLoads.removeWhere((id, _) => !linkedIds.contains(id));
        _feeRequests.removeWhere((id, _) => !linkedIds.contains(id));
        _otherMonth.removeWhere((id, _) => !linkedIds.contains(id));
        _healthRecordsDb.removeWhere((id, _) => !linkedIds.contains(id));
        _attendanceDb.removeWhere((id, _) => !linkedIds.contains(id));
        _lastChildSyncTimes.removeWhere((id, _) => !linkedIds.contains(id));
        _outsideYear.removeWhere((key, _) => !linkedIds.contains(key.$1));
        _feeds.removeWhere((id, _) => !linkedIds.contains(id));
        notifyListeners();
        try {
          await _feedStore?.prune(linkedIds, () => request == _profileRequest);
        } catch (_) {
          debugPrint('Unable to prune unlinked communication files');
        }
        if (request != _profileRequest) return;
        if (_children.isEmpty) {
          await _prefs?.remove('veyho_active_child_id');
          if (request != _profileRequest) return;
          await _prefs?.remove('veyho_cached_children');
          return;
        }

        // Save real children to cache for instant rendering next time
        await _prefs?.setString(
          'veyho_cached_children',
          json.encode(_children.map((c) => c.toJson()).toList()),
        );
        if (request != _profileRequest) return;

        // Cache child photos locally with zero egress check (only download if missing or updated)
        for (var child in _children) {
          if (child.photoUrl != null && child.photoUrl!.isNotEmpty) {
            final cleanPhotoPath = child.photoUrl!.split('?').first;
            final cachedPhotoPath = _prefs?.getString('veyho_${_feedStore?.owner}_child_avatar_path_${child.id}');
            if (!_childAvatars.containsKey(child.id) || cachedPhotoPath != cleanPhotoPath) {
              final saved = await _cacheImageLocally(child.photoUrl!, 'veyho_${_feedStore?.owner}_child_avatar_${child.id}', (b64) {
                _setChildAvatarBase64(child.id, b64);
              });
              if (request != _profileRequest) return;
              if (saved) {
                await _prefs?.setString('veyho_${_feedStore?.owner}_child_avatar_path_${child.id}', cleanPhotoPath);
              }
              if (request != _profileRequest) return;
            }
          }
        }

        await _loadCachedChildBroadcasts();
        if (request != _profileRequest) return;
        await _loadCachedAlbums();
        if (request != _profileRequest) return;

        await _prefs?.setString('veyho_active_child_id', currentChild.id);
        if (request != _profileRequest) return;
      }
      _lastSyncTime = DateTime.now();
    } catch (e) {
      if (_profileRequest != request) return;
      _failed('', _Resource.profile, e);
      if (e is ApiFailure && e.denied) {
        _profileRequest = null;
        notifyListeners();
      }
    }
  }

  Future<void> refreshFeeTile(String id) async {
    if (!_linked(id)) return;
    final owner = _session;
    final revision = _yearRevision;
    await _feeTileCache.refresh(id, loadFees(id, background: true));
    if (owner == _session && revision == _yearRevision && _linked(id)) notifyListeners();
  }

  Future<void> fetchLiveChildData(String studentId, {bool force = false}) async {
    if (!_linked(studentId)) return;
    final active = _dashboards[studentId];
    if (active != null) return active;
    final now = DateTime.now();
    final lastSync = _lastChildSyncTimes[studentId];
    if (!force &&
        lastSync != null &&
        now.difference(lastSync).inSeconds < 5 &&
        _attendanceDb.containsKey(studentId)) {
      return;
    }
    final pending = _loadDashboard(studentId, manual: force);
    _dashboards[studentId] = pending;
    try {
      await pending;
    } finally {
      if (_dashboards[studentId] == pending) _dashboards.remove(studentId);
    }
  }

  Future<void> _loadDashboard(String studentId, {required bool manual}) async {
    final request = _begin(studentId, _Resource.dashboard);
    bool valid() => _owns(studentId, _Resource.dashboard, request);
    final today = DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
    try {
      // Commit each result independently. Pull-to-refresh still awaits the batch.
      await Future.wait<void>([
        _loadAttendance(studentId, today.month, today.year, dashboard: true),
        refreshFeeTile(studentId),
        _loadTeachers(studentId, valid),
        fetchEvents(studentId, automatic: true, silent: true),
        fetchChildHealth(studentId, silent: true),
        fetchGallery(studentId, silent: true),
        syncChildBroadcasts(studentId, silent: true, manual: manual),
      ]);
      if (valid()) _lastChildSyncTimes[studentId] = DateTime.now();
    } catch (e) {
      debugPrint('Live child data fetch note: $e');
    } finally {
      if (valid()) notifyListeners();
    }
  }

  Future<void> _loadTeachers(String studentId, bool Function() valid) async {
    try {
      final teacherData = await ParentApiService.getChildTeachers(studentId);
      if (!valid()) return;
      if (teacherData['teachers'] is! List && !teacherData.containsKey('classTeacher')) {
        throw const FormatException('Missing teachers');
      }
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

      if (teacherList.isNotEmpty || teacherData['teachers'] is List ||
          teacherData.containsKey('classTeacher')) {
        final existingTeachers = _teachersDb[studentId] ?? [];
        for (final newT in teacherList) {
          Teacher? existing;
          for (final t in existingTeachers) {
            if (t.matches(newT.id) || (newT.staffId != null && t.matches(newT.staffId!))) {
              existing = t;
              break;
            }
          }
          if (existing != null &&
              (newT.threadId == null || newT.threadId!.isEmpty ||
                  newT.threadId == existing.threadId)) {
            newT.chatThrough = existing.chatThrough;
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
        _issues.remove((studentId, _Resource.teachers));
      }
    } catch (e) {
      if (valid()) _failed(studentId, _Resource.teachers, e);
    }
    if (valid()) notifyListeners();
  }

  /// Explicitly refresh media gallery albums for child
  Future<void> fetchGallery(String studentId, {bool silent = false, bool renew = false}) =>
      _read(studentId, _Resource.gallery, () => _fetchGallery(studentId, silent),
          join: !renew, visible: !silent);

  Future<void> _fetchGallery(String studentId, bool silent) async {
    if (!_linked(studentId)) return;
    final request = _begin(studentId, _Resource.gallery, visible: !silent);
    final initialScope = _liveScope;
    try {
      final albums = await ParentApiService.getChildGallery(studentId);
      if (!_owns(studentId, _Resource.gallery, request)) return;
      if (initialScope != null && initialScope != _liveScope) return;
      _setAlbums(studentId, albums);
      _issues.remove((studentId, _Resource.gallery));

      await _saveCachedAlbums(studentId);
    } catch (e) {
      if (_owns(studentId, _Resource.gallery, request)) _failed(studentId, _Resource.gallery, e);
    } finally {
      _finish(studentId, _Resource.gallery, request);
    }
  }

  /// Explicitly refresh health record for child
  Future<void> fetchChildHealth(String studentId, {bool silent = false}) =>
      _read(studentId, _Resource.health, () => _fetchChildHealth(studentId, silent), visible: !silent);

  Future<void> _fetchChildHealth(String studentId, bool silent) async {
    if (!_linked(studentId)) return;
    final request = _begin(studentId, _Resource.health, visible: !silent);
    try {
      final data = await ParentApiService.getChildHealth(studentId);
      if (!_owns(studentId, _Resource.health, request)) return;
      if (data.isEmpty || (data['studentId'] != null && data['studentId'] != studentId)) {
        throw const FormatException('Invalid health record');
      }
      _healthRecordsDb[studentId] = HealthRecord.fromJson(data);
      _issues.remove((studentId, _Resource.health));
    } catch (e) {
      if (_owns(studentId, _Resource.health, request)) _failed(studentId, _Resource.health, e);
    } finally {
      _finish(studentId, _Resource.health, request);
    }
  }

  int _yearRevision = 0;
  int get yearRevision => _yearRevision;
  bool _yearUnavailable = false;
  bool get yearUnavailable => _yearUnavailable;
  final _otherMonth = <String, Attendance>{};
  final _outsideYear = <(String, _Resource), (int, int)>{};
  bool attendanceUnavailable(int year, int month) {
    final part = _isCurrentMonth(year, month) ? _Resource.attendance : _Resource.month;
    return _yearUnavailable || _outsideYear[(currentChild.id, part)] == (year, month);
  }

  bool allowsDay(int year, int month, int day) {
    if (_yearUnavailable) return false;
    final active = _academicYears.firstOrNull;
    if (active == null) return true;
    final date = DateTime.utc(year, month, day);
    return !date.isBefore(active.startDate) && !date.isAfter(active.endDate);
  }

  bool allowsMonth(int year, int month) {
    if (_yearUnavailable) return false;
    final active = _academicYears.firstOrNull;
    return active == null || (!DateTime.utc(year, month + 1, 0).isBefore(active.startDate) &&
        !DateTime.utc(year, month).isAfter(active.endDate));
  }

  void _invalidateYear() {
    _yearRevision++;
    _issues.removeWhere((key, _) => key.$2 != _Resource.health && key.$2 != _Resource.profile);
    _clearMedia();
    _teachersDb.clear();
    _attendanceDb.clear();
    _otherMonth.clear();
    _outsideYear.clear();
    _eventsDb.clear();
    _holidaysDb = [];
    _academicYearHolidaysDb.clear();
    _feeTileCache.clear();
    _receiptIds.clear();
    _feeLoads.clear();
    _feeRequests.clear();
    _lastChildSyncTimes.clear();
    _lastSyncTime = null;
    _latest.removeWhere((k, _) => k.$2 != _Resource.broadcasts && k.$2 != _Resource.health);
    _loading.removeWhere((k) => k.$2 != _Resource.broadcasts && k.$2 != _Resource.health);
    _reads.removeWhere((key, _) => key.$2 != _Resource.health);
    _dashboards.clear();
  }

  void _noYear() {
    if (!_yearUnavailable) _invalidateYear();
    _yearUnavailable = true;
    _academicYears = [];
    _selectedAcademicYearId = null;
    _liveScope = null;
    _feeds.clear();
    _feedRequests.clear();
    _latest.removeWhere((k, _) => k.$2 == _Resource.broadcasts);
    _loading.removeWhere((k) => k.$2 == _Resource.broadcasts);
  }

  void _applyAttendance(String id, Map<String, dynamic> data, _Resource part) {
    final db = part == _Resource.attendance ? _attendanceDb : _otherMonth;
    if (data['unavailable'] != null) {
      db.remove(id);
      _outsideYear[(id, part)] = (data['year'] as int, data['month'] as int);
    } else if (data['summary'] != null && !_yearUnavailable) {
      _outsideYear.remove((id, part));
      db[id] = _parseAttendanceData(data);
    }
  }

  // A cached calendar can populate the UI but must never trigger cleanup.
  String _yearScope(AcademicYearItem year) => [
    year.id,
    year.startDate.toUtc().toIso8601String(),
    year.endDate.toUtc().toIso8601String(),
  ].join('/');

  AcademicYearItem? _acceptCalendar(List<dynamic> rows, {String? requiredScope}) {
    final current = rows.whereType<Map<String, dynamic>>().where(
      (row) => row['isCurrent'] == true && row['status'] == 'active',
    ).singleOrNull;
    if (current == null || current['id'] is! String ||
        (current['id'] as String).trim().isEmpty ||
        (current['schoolId'] != null && current['schoolId'] != _feedSchoolId)) {
      return null;
    }
    DateTime? schoolDate(Object? raw) {
      if (raw is! String || raw.length < 10) return null;
      final date = DateTime.tryParse(raw.length == 10 ? '${raw}T00:00:00Z' : raw);
      if (date == null || !date.isUtc || date.toIso8601String() != '${raw.substring(0, 10)}T00:00:00.000Z') {
        return null;
      }
      return date;
    }
    final start = schoolDate(current['startDate']);
    final end = schoolDate(current['endDate']);
    if (start == null || end == null || start.isAfter(end)) return null;
    final active = AcademicYearItem(id: current['id'], name: current['name']?.toString() ?? '',
        startDate: start, endDate: end, isCurrent: true);
    if (requiredScope != null && _yearScope(active) != requiredScope) return null;
    _academicYears = [active];
    if (_selectedAcademicYearId != active.id) _holidaysDb = [];
    _selectedAcademicYearId = active.id;
    return active;
  }

  Future<void>? _calendarLoad;
  Future<void> fetchAcademicYearsAndHolidays({String? yearId, bool silent = false}) async {
    // The parent endpoint only accepts the verified active school calendar.
    if (!_loggedIn) return;
    final pending = _calendarLoad ??= _fetchCalendar();
    if (!silent && !_isHolidaysLoading) {
      _isHolidaysLoading = true;
      notifyListeners();
    }
    try {
      await pending;
    } finally {
      if (_calendarLoad == pending) _calendarLoad = null;
    }
  }

  Future<void> _fetchCalendar() async {
    final owner = _session;
    final token = _calendarRequest = Object();
    final priorScope = _liveScope;
    final school = _feedSchoolId;
    bool valid() => owner == _session && token == _calendarRequest &&
        (school == null || school == _feedSchoolId);
    try {
      final yearsRaw = await ParentApiService.getAcademicYears();
      if (!valid()) return;
      final active = _acceptCalendar(
        yearsRaw,
        requiredScope: priorScope != _liveScope ? _liveScope : null,
      );
      if (active == null) {
        if (priorScope != _liveScope) return;
        _noYear();
        _issues.remove(('', _Resource.calendar));
        notifyListeners();
        if (_prefs?.getString('veyho_cached_academic_years') != '[]') {
          await _prefs?.setString('veyho_cached_academic_years', '[]');
        }
        return;
      }
      final targetYearId = active.id;
      final scope = _yearScope(active);
      _setScope(scope);
      final encoded = json.encode(yearsRaw);
      if (_prefs?.getString('veyho_cached_academic_years') != encoded) {
        await _prefs?.setString('veyho_cached_academic_years', encoded);
      }
      if (!valid() || scope != _liveScope) return;
      await _checkAndPurgePriorAcademicYearCache(active);
      if (!valid() || scope != _liveScope) return;
      final holidaysRaw = await ParentApiService.getHolidays(academicYearId: targetYearId);
      if (!valid() || scope != _liveScope) return;
      final list = holidaysRaw
          .map((h) => Holiday.fromJson(h as Map<String, dynamic>))
          .toList();
      list.sort((a, b) => a.fullDate.compareTo(b.fullDate));
      _academicYearHolidaysDb[targetYearId] = list;
      _holidaysDb = list;
      _issues.remove(('', _Resource.calendar));
    } catch (e) {
      if (valid()) _failed('', _Resource.calendar, e);
    } finally {
      if (valid()) {
        _isHolidaysLoading = false;
        notifyListeners();
      }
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
    if (!_linked(child.id)) return;
    final owner = _session;
    _currentChild = _children.firstWhere((c) => c.id == child.id);
    notifyListeners();
    await _prefs?.setString('veyho_active_child_id', child.id);
    if (owner == _session && currentChild.id == child.id) {
      fetchLiveChildData(child.id);
    }
  }

  Future<void> switchToChildById(String studentId) async {
    final id = resolveChildId(studentId);
    final idx = _children.indexWhere((c) => c.id == id);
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
      if (_feedSchoolId != null) 'schoolId': _feedSchoolId,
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
    final previousSession = _session;
    try {
      final deviceUuid = await _getDeviceUuid();
      if (previousSession != _session) return false;
      final res = await ApiService.post('/auth/login', {
        'mobile': mobileNumber,
        'password': password,
        'platform': 'mobile',
        'app': 'parent',
        if (deviceUuid.isNotEmpty && deviceUuid != 'unknown-device') 'deviceUuid': deviceUuid,
      }, requireAuth: false);
      if (previousSession != _session) return false;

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
        if (previousSession != _session) return false;

        final changedAccount = _parentId != user?['id']?.toString() || _feedSchoolId != user?['schoolId']?.toString();
        final previousMedia = _media;
        if (changedAccount && previousMedia != null) unawaited(previousMedia.clear());
        _resetAccount();
        final owner = _session;
        if (changedAccount) {
          await _clearProfilePreferences();
          if (owner != _session) return false;
        }
        _loggedIn = true;
        _parentId = user?['id']?.toString();
        _feedSchoolId = user?['schoolId']?.toString();
        _mobile = mobileNumber;
        if (res['user'] != null && res['user']['name'] != null && res['user']['name'].toString().trim().isNotEmpty) {
          _parentName = res['user']['name'].toString().trim();
          await _prefs?.setString('veyho_cached_parent_name', _parentName!);
          if (owner != _session) return false;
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
            if (owner != _session) return false;
          }
          if (_acceptedPrivacyVersion != null && _acceptedPrivacyVersion!.isNotEmpty) {
            await _prefs?.setString(
              _deviceConsentKey('privacy', _parentId!, deviceUuid),
              _acceptedPrivacyVersion!,
            );
            if (owner != _session) return false;
          }
        }

        await _persistParentUserSession();
        if (owner != _session) return false;

        if (res['user'] != null) {
          if (res['user']['schoolName'] != null && res['user']['schoolName'].toString().isNotEmpty) {
            _schoolName = res['user']['schoolName'].toString();
            await _prefs?.setString('veyho_cached_school_name', _schoolName);
            if (owner != _session) return false;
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
                  enrollmentNo: c['grNumber']?.toString() ?? '',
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
              if (owner != _session) return false;
              await _prefs?.setString('veyho_active_child_id', currentChild.id);
              if (owner != _session) return false;
            }
          }
        }

        // Immediately restore any locally cached images for 0ms visual render & zero egress
        for (var child in _children) {
          final avatarBase64 = _prefs?.getString('veyho_${_feedStore?.owner}_child_avatar_${child.id}');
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
          if (owner != _session) return false;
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
          await fetchLiveProfile(silent: true);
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

  void _resetAccount() {
    _invalidateRequests();
    _yearUnavailable = false;
    _outsideYear.clear();
    _yearRevision++;
    _receiptIds.clear();
    _loggedIn = false;
    _mustChangePassword = false;
    _parentId = null;
    _feedSchoolId = null;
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
    _feeds.clear();
    _liveScope = null;
    _teachersDb.clear();
    _attendanceDb.clear();
    _otherMonth.clear();
    _eventsDb.clear();
    _healthRecordsDb.clear();
    _feeTileCache.clear();
    _schoolWorkingHours = null;
    _booksDb.clear();
    _clearMedia();
    _readNoticeIds.clear();
    _readClassUpdateIds.clear();
    _holidaysDb = [];
    _academicYearHolidaysDb.clear();
    _academicYears = [];
    _selectedAcademicYearId = null;
  }

  Future<void> _clearProfilePreferences() async {
    for (final key in const [
      'veyho_profile_owner', 'veyho_cached_school_name', 'veyho_cached_children', 'veyho_active_child_id',
      'veyho_cached_parent_name', 'veyho_cached_academic_years',
      'veyho_cached_school_logo', 'veyho_cached_school_logo_path', 'veyho_cached_school_logo_url',
    ]) {
      await _prefs?.remove(key);
    }
  }

  Future<void> logout() async {
    final owner = receiptOwner;
    final store = _feedStore;
    _resetAccount();
    try {
      if (store != null) await MediaCache(store.owner).clear();
      await store?.clear();
    } catch (_) {
      debugPrint('Unable to clear local communications on logout');
    }
    if (owner != null) {
      try {
        (await receiptStore).logout(owner);
      } catch (_) {
        debugPrint('Receipt logout cleanup unavailable');
      }
    }


    // Deactivate push device token on server before clearing local session
    await NotificationNavigationService.unregisterDeviceToken();

    // Clear session credentials and active user data
    await ApiService.clearTokens();
    await _prefs?.remove('veyho_parent_user');
    await _clearProfilePreferences();
    notifyListeners();
  }

  // Update Child Avatar
  Future<void> updateChildAvatar(String childId, String? base64String) async {
    _setChildAvatarBase64(childId, base64String);
    if (base64String != null) {
      await _prefs?.setString('veyho_${_feedStore?.owner}_child_avatar_$childId', base64String);
    } else {
      await _prefs?.remove('veyho_${_feedStore?.owner}_child_avatar_$childId');
    }
    notifyListeners();
  }

  bool get isAttendanceLoading => _loading.contains((currentChild.id, _Resource.attendance)) ||
      _loading.contains((currentChild.id, _Resource.month));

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
      if (allowsDay(targetYear, targetMonth, d) && dt.weekday == DateTime.sunday) {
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

  Future<void> fetchAttendanceForMonth(String id, int month, int year) =>
      _loadAttendance(id, month, year, dashboard: false);

  bool _isCurrentMonth(int year, int month) {
    final today = DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
    return today.year == year && today.month == month;
  }

  Attendance? attendanceFor(int year, int month) {
    final id = currentChild.id;
    final value = _isCurrentMonth(year, month) ? _attendanceDb[id] : _otherMonth[id];
    return value?.monthNumber == month && value?.year == year ? value : null;
  }

  Future<void> _loadAttendance(String id, int month, int year, {required bool dashboard}) {
    if (!_linked(id)) return Future.value();
    final part = dashboard || _isCurrentMonth(year, month) ? _Resource.attendance : _Resource.month;
    return _read(id, part, () async {
      final request = _begin(id, part, visible: !dashboard);
      try {
        // Attendance includes school holidays. An empty holiday list is valid.
        final data = await ParentApiService.getChildAttendance(id, month: month, year: year);
        if (!_owns(id, part, request)) return;
        final summary = data['summary'];
        if (data['month'] != month || data['year'] != year || data['studentId'] != id ||
            (data['unavailable'] == null && (summary is! Map || summary['present'] is! num ||
                summary['absent'] is! num || data['records'] is! List))) {
          throw const FormatException('Invalid attendance response');
        }
        _applyAttendance(id, data, part);
        _issues.remove((id, part));
      } catch (e) {
        if (_owns(id, part, request)) _failed(id, part, e);
      } finally {
        _finish(id, part, request);
      }
    }, filter: (year, month), visible: !dashboard);
  }

  Future<void> fetchEvents(String studentId, {bool automatic = false, bool silent = false}) =>
      _read(studentId, _Resource.events, () => _fetchEvents(studentId, silent),
          join: automatic, visible: !silent);

  Future<void> _fetchEvents(String studentId, bool silent) async {
    if (!_linked(studentId)) return;
    final request = _begin(studentId, _Resource.events, visible: !silent);
    try {
      final list = await ParentApiService.getChildEvents(studentId);
      if (!_owns(studentId, _Resource.events, request)) return;
      final eventsList = list
          .map((e) => Event.fromJson(e as Map<String, dynamic>))
          .toList();
      _eventsDb[studentId] = eventsList;
      _issues.remove((studentId, _Resource.events));
    } catch (e) {
      if (_owns(studentId, _Resource.events, request)) _failed(studentId, _Resource.events, e);
    } finally {
      _finish(studentId, _Resource.events, request);
    }
  }

  Future<void> fetchNotices(String studentId, {bool forceFull = false}) async {
    await syncChildBroadcasts(studentId, forceFull: forceFull);
  }

  bool get isClassUpdatesLoading => _loading.contains((currentChild.id, _Resource.broadcasts));

  Future<void> fetchClassUpdates(String studentId, {bool forceFull = false}) async {
    await syncChildBroadcasts(studentId, forceFull: forceFull);
  }

  Future<void> _loadCachedChildBroadcasts() async {
    if (_yearUnavailable) return;
    final store = _feedStore;
    if (store == null) return;
    final owner = _session;
    for (final child in _children) {
      if (_feeds.containsKey(child.id)) continue;
      try {
        final cached = await store.load(child.id);
        if (owner != _session || store.owner != _feedStore?.owner) return;
        if (cached == null || !_linked(child.id) || _feeds.containsKey(child.id)) continue;
        final feed = cached.feed;
        if (_yearUnavailable || (_liveScope != null && _liveScope != feed.scope)) continue;
        _liveScope = feed.scope;
        _feeds[child.id] = feed;
        _applyServerReads(feed);
        _readNoticeIds.addAll(feed.notices.map((n)=>n.id).where(cached.pending.contains));
        _readClassUpdateIds.addAll(feed.updates.map((u)=>u.id).where(cached.pending.contains));
      } catch (e) {
        debugPrint('A full communication sync is required: $e');
      }
    }
  }

  MediaCache? get _media {
    final owner = _feedStore?.owner;
    return owner == null ? null : MediaCache(owner);
  }

  MediaFolder? _folder(String id) {
    final scope = _liveScope;
    return scope == null || !_linked(id) ? null : _media?.folder(id, scope);
  }

  final _images = <String, Map<String, MediaAsset>>{};
  final _documents = <String, Map<String, MediaAsset>>{};
  final _renewals = <(String, bool), Future<void>>{};

  void _setAlbums(String id, List<Album> list) {
    _childAlbumsDb[id] = list;
    final index = _images[id] = {};
    void add(String mediaId, String url) {
      if (url.isEmpty) return;
      final asset = MediaAsset.image(mediaId, url);
      index[asset.fileName] = asset;
    }
    for (final album in list) {
      add(album.coverPhotoId, album.coverPhoto);
      for (final photo in album.photos) {
        add(photo.id, photo.thumbnailUrl);
        if (photo.thumbnailUrl != photo.url) add(photo.id, photo.url);
      }
    }
  }

  Map<String, MediaAsset> _indexDocuments(String id) {
    final feed = _feedFor(id);
    final index = <String, MediaAsset>{};
    if (feed != null) {
      void add(bool update, String post, List<NoticeAttachment> items) {
        for (final a in items) {
          final asset = MediaAsset.document(update, post, a);
          index[asset.fileName] = asset;
        }
      }
      for (final n in feed.notices) {
        add(false, n.id, n.displayAttachments);
      }
      for (final u in feed.updates) {
        add(true, u.id, u.attachments);
      }
    }
    return index;
  }

  MediaAccess? mediaAccess(MediaAsset asset, {required bool gallery}) {
    final id = currentChild.id;
    final folder = _folder(id);
    if (folder == null) return null;
    final session = _session;
    final scope = _liveScope;
    final school = _feedSchoolId, parent = _parentId;
    MediaAsset? resolve() {
      if (session != _session || scope != _liveScope || school != _feedSchoolId ||
          parent != _parentId || !_linked(id) || currentChild.id != id) {
        return null;
      }
      if ((gallery ? galleryIssue : feedIssue) == LoadIssue.denied ||
          profileIssue == LoadIssue.denied) {
        return null;
      }
      final index = gallery ? _images[id] : (_documents[id] ??= _indexDocuments(id));
      return index?[asset.fileName];
    }
    if (resolve() == null) return null;
    Future<void> renew() async {
      if (resolve() == null) return;
      final key = (id, gallery);
      final active = _renewals[key];
      if (active != null) return active;
      final pending = _renewals[key] = gallery
          ? fetchGallery(id, silent: true, renew: true)
          : syncChildBroadcasts(id, forceFull: true, silent: true);
      try {
        await pending;
      } finally {
        if (_renewals[key] == pending) _renewals.remove(key);
      }
    }
    return MediaAccess(folder, session, asset.fileName, resolve, renew);
  }

  Future<void> _loadCachedAlbums() async {
    final session = _session;
    for (final child in _children) {
      final id = child.id;
      final folder = _folder(id);
      if (folder == null || _childAlbumsDb.containsKey(id)) continue;
      final list = await folder.readAlbums();
      if (session != _session) return;
      if (list != null && !_childAlbumsDb.containsKey(id) && _folder(id)?.key == folder.key) {
        _setAlbums(id, list);
      }
    }
  }

  Future<void> _saveCachedAlbums(String id) async {
    final list = _childAlbumsDb[id]!;
    await _folder(id)?.reconcile(_images[id]!, () => identical(_childAlbumsDb[id], list), albums: list);
  }

  void _setScope(String scope) {
    final firstScope = _liveScope == null && !_yearUnavailable;
    final changed = _yearUnavailable || (_liveScope != null && scope != _liveScope);
    if (changed) _invalidateYear();
    _yearUnavailable = false;
    _liveScope = scope;
    // A fast gallery response may precede the first verified calendar/feed.
    // Publish those in-memory albums only once the owner has a year folder.
    if (firstScope) {
      for (final id in _childAlbumsDb.keys) {
        unawaited(_saveCachedAlbums(id));
      }
    }
    if (_academicYears.isNotEmpty && _yearScope(_academicYears.first) != scope) {
      _academicYears = [];
      _selectedAcademicYearId = null;
    }
    if (changed) {
      _discardOtherWindows(scope);
      notifyListeners();
      final session = _session;
      // A rollover invalidates the placement as well as year-bound lists.
      unawaited(Future<void>.microtask(() async {
        final pending = _profileRequest;
        if (pending != null) await pending.done.future;
        if (session != _session || scope != _liveScope) return;
        await fetchLiveProfile(silent: true, forceChild: true);
      }));
    }
  }

  void _clearMedia() {
    _childAlbumsDb.clear();
    _images.clear();
    _documents.clear();
    _renewals.clear();
  }

  Future<void> _pruneMedia(String scope) async {
    final session = _session;
    final children = _children;
    await _media?.prune(children.map((c) => c.id).toSet(), scope,
        () => session == _session && scope == _liveScope && children == _children);
  }

  // Both calendar activation and a server-directed full refresh can be
  // the first indication of rollover, including on a sibling's dashboard.
  void _discardOtherWindows(String scope) {
    _feeds.removeWhere((_, feed) => feed.scope != scope);
    _readNoticeIds.retainAll(_feeds.values.expand((f) => f.notices.map((n) => n.id)));
    _readClassUpdateIds.retainAll(_feeds.values.expand((f) => f.updates.map((u) => u.id)));
  }

  Future<void> _checkAndPurgePriorAcademicYearCache(AcademicYearItem activeYear) async {
    final owner = _session;
    final scope = _yearScope(activeYear);
    bool valid() => owner == _session && scope == _liveScope;
    _discardOtherWindows(scope);
    await _feedStore?.activate(scope, valid);
    if (!valid()) return;
    await _pruneMedia(scope);
  }
  Future<void> syncChildBroadcasts(
    String studentId, {
    bool manual = false,
    bool forceFull = false,
    bool silent = false,
    String? targetId,
  }) async {
    if (!_linked(studentId)) return;
    final active = _feedRequests[studentId];
    if (active != null && active.scope == _liveScope &&
        active.full == forceFull && active.targetId == targetId &&
        active.manual == manual) {
      if (!silent && _loading.add((studentId, _Resource.broadcasts))) {
        notifyListeners();
      }
      return active.done.future;
    }
    final refresh = _FeedRefresh(_liveScope, forceFull, targetId, manual);
    _feedRequests[studentId] = refresh;
    final request = _begin(studentId, _Resource.broadcasts, visible: !silent);
    try {
      final store = _feedStore;
      if (store == null) return;
      final priorScope = _liveScope;
      final cached = _feedFor(studentId);
      final needsFull = forceFull || cached?.revision == null ||
          (manual && cached!.attachmentExpiry.unknown);
      final previous = needsFull ? null : cached;
      final result = await ParentApiService.getChildBroadcastsUnified(
        studentId,
        scope: previous?.scope ?? 'full',
        revision: previous?.revision,
        linksExpireAt: previous?.attachmentExpiry.earliest,
      );
      bool owns() => _owns(studentId, _Resource.broadcasts, request) &&
          store.owner == _feedStore?.owner;
      if (!owns()) return;
      final next = BroadcastSnapshot.merge(result, previous);
      bool valid() => owns() && (priorScope == _liveScope || next.scope == _liveScope);
      if (!valid()) return;
      final sync = result['sync'] as Map<String, dynamic>;
      await store.save(
        studentId, next, valid,
        verifyFiles: manual,
        metadataOnly: cached != null && sync['full'] == false &&
            (result['notices'] as List).isEmpty && (result['classUpdates'] as List).isEmpty,
      );
      if (!valid()) return;
      final needsCalendar = _yearUnavailable || (priorScope != null && priorScope != next.scope);
      _setScope(next.scope);
      if (needsCalendar) {
        _calendarLoad = null;
        _calendarRequest = null;
        await _prefs?.remove('veyho_cached_academic_years');
        if (!valid()) return;
        unawaited(fetchAcademicYearsAndHolidays(silent: true));
      }
      _feeds[studentId] = next;
      _issues.remove((studentId, _Resource.broadcasts));
      if (!identical(next, cached)) _documents.remove(studentId);
      if (priorScope != next.scope) _discardOtherWindows(next.scope);
      _applyServerReads(next);
      final pending = [
        for (final n in next.notices)
          if (!n.isRead && isNoticeRead(n.id)) n.id,
        for (final u in next.updates)
          if (!u.isRead && isClassUpdateRead(u.id)) u.id,
      ];
      if (pending.isNotEmpty) unawaited(_sendReads(studentId, pending));
      if (priorScope != next.scope || !identical(next, cached)) {
        if (priorScope != next.scope) await _pruneMedia(next.scope);
        if (!valid()) return;
        final assets = _documents[studentId] = _indexDocuments(studentId);
        await _folder(studentId)?.reconcile(assets, () => valid() && _documents[studentId] == assets);
        await store.prune(_children.map((c) => c.id).toSet(), valid, confirmedScope: next.scope);
      }
    } catch (e) {
      if (_owns(studentId, _Resource.broadcasts, request) && refresh.scope == _liveScope) {
        _failed(studentId, _Resource.broadcasts, e);
      }
    } finally {
      if (_feedRequests[studentId] == refresh) _feedRequests.remove(studentId);
      refresh.done.complete();
      _finish(studentId, _Resource.broadcasts, request);
    }
  }

  void _applyServerReads(BroadcastSnapshot feed) {
    _readNoticeIds.addAll(feed.notices.where((n) => n.isRead).map((n) => n.id));
    _readClassUpdateIds.addAll(feed.updates.where((u) => u.isRead).map((u) => u.id));
  }

  Future<void> _sendReads(String studentId, List<String> ids) async {
    final owner = _session;
    for (var offset = 0; offset < ids.length; offset += 1000) {
      if (owner != _session || !_linked(studentId)) return;
      final batch = ids.skip(offset).take(1000).toList();
      if (!await ParentApiService.markBroadcastsRead(studentId, batch)) return;
    }
  }

  // Only acknowledge items actually visible to this child. A new post
  // arriving during Mark All must remain unread.
  Future<void> _markFeedRead({required bool updates, String? id}) async {
    final owner = _session;
    final studentId = currentChild.id;
    if (!_linked(studentId)) return;
    final visible = updates ? classUpdates.map((u) => u.id) : notices.map((n) => n.id);
    final read = updates ? _readClassUpdateIds : _readNoticeIds;
    final ids = visible.where((key) => (id == null || id == key) && !read.contains(key)).toList();
    if (ids.isEmpty) return;
    read.addAll(ids);
    final scope = _liveScope;
    if (scope != null) {
      try {
        await _feedStore?.mark(studentId, scope, ids,
          () => owner == _session && _linked(studentId) && _liveScope == scope);
      } catch (_) {
        debugPrint('Unable to persist local read state');
      }
    }
    if (owner != _session || scope != _liveScope || !_linked(studentId)) return;
    notifyListeners();
    unawaited(_sendReads(studentId, ids));
  }

  Future<void> markNoticeAsRead(String id) => _markFeedRead(updates: false, id: id);

  Future<void> markAllNoticesAsRead() => _markFeedRead(updates: false);
  Future<void> markClassUpdateAsRead(String id) => _markFeedRead(updates: true, id: id);

  Future<void> markAllClassUpdatesAsRead() => _markFeedRead(updates: true);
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

  BroadcastSnapshot? _feedFor(String id) {
    final feed = _feeds[id];
    return _liveScope == null || feed?.scope == _liveScope ? feed : null;
  }

  List<Notice> get notices => feedIssue == LoadIssue.denied ? [] : _feedFor(currentChild.id)?.notices ?? [];
  List<ClassUpdate> get classUpdates => feedIssue == LoadIssue.denied ? [] : _feedFor(currentChild.id)?.updates ?? [];
  List<Teacher> get teachers => _yearUnavailable ? [] : _teachersDb[currentChild.id] ?? [];
  Attendance get attendance => _attendanceDb[currentChild.id] ?? Attendance(month: '—', summary: AttendanceSummary(present: 0, absent: 0, holiday: 0, weekend: 0), calendar: {});
  List<Event> get events => _yearUnavailable || eventsIssue == LoadIssue.denied ? [] : _eventsDb[currentChild.id] ?? [];
  FeeTile get fees => _feeTileCache.forChild(currentChild.id);
  List<Album> get albums => _yearUnavailable || galleryIssue == LoadIssue.denied ? [] : _childAlbumsDb[currentChild.id] ?? [];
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
  Future<void> fetchChatForActiveChild() =>
      _read(currentChild.id, _Resource.chat, _fetchChatForActiveChild);

  Future<void> _fetchChatForActiveChild() async {
    if (_yearUnavailable) return;
    final studentId = currentChild.id;
    if (!_linked(studentId)) return;
    final request = _begin(studentId, _Resource.chat);
    try {
      final res = await ParentApiService.getChatThread(studentId);
      if (!_owns(studentId, _Resource.chat, request) || currentChild.id != studentId) return;
      bool workingHoursChanged = false;
      if (res['schoolWorkingHours'] != null) {
        final hadHours = _schoolWorkingHours != null;
        _schoolWorkingHours = SchoolWorkingHours.fromJson(res['schoolWorkingHours'] as Map<String, dynamic>?);
        workingHoursChanged = !hadHours;
      }
      final threadId = res['threadId']?.toString();
      final staffId = (res['teacherId'] ?? res['staffId'])?.toString();
      final teacherName = res['teacherName']?.toString() ?? 'Class Teacher';
      final msgsJson = res['messages'] as List<dynamic>;
      final msgs = msgsJson.map((m) => Message.fromJson(m as Map<String, dynamic>)).toList();
      final uCount = res['parentUnreadCount'] as int? ?? 0;

      DateTime? lastMsgAt;
      if (msgs.isNotEmpty) {
        try {
          lastMsgAt = DateTime.parse(msgs.last.timestamp).toLocal();
        } catch (_) {}
      }

      final list = _teachersDb[studentId] ?? [];
      // Standardize teacher lookup by matching both staffId and threadId — DO NOT link to classTeacher
      final idx = list.indexWhere((t) =>
        (staffId != null && t.matches(staffId)) ||
        (threadId != null && t.matches(threadId))
      );

      final existing = idx != -1 ? list[idx] : null;
      final sameThread = threadId != null && existing?.threadId == threadId;
      final through = sameThread ? existing?.chatThrough : null;
      final pageEnd = msgs.lastOrNull;
      // The conversation list refresh only covers the first 100 messages.
      if (sameThread && existing != null && existing.messages.isNotEmpty) {
        final ids = msgs.map((m) => m.id).toSet();
        msgs.addAll(existing.messages.where((m) => ids.add(m.id)));
        msgs.sort(_chatOrder);
        lastMsgAt = DateTime.tryParse(msgs.last.timestamp)?.toLocal();
      }
      final bool unchanged = !workingHoursChanged &&
          existing != null &&
          existing.threadId == (threadId ?? existing.threadId) &&
          existing.staffId == (staffId ?? existing.staffId) &&
          existing.unreadCount == uCount &&
          existing.messages.length == msgs.length &&
          msgs.asMap().entries.every((e) =>
              _sameChatMessage(existing.messages[e.key], e.value));

      final resolvedId = existing?.id ?? staffId ?? threadId ?? 'ct_$studentId';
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
      )..chatThrough = through ?? (pageEnd == null ? null : (
        time: pageEnd.timestamp,
        id: pageEnd.id,
        observed: DateTime.now(),
      ));

      if (idx != -1) {
        list[idx] = teacherEntry;
      } else {
        list.insert(0, teacherEntry);
      }
      _teachersDb[studentId] = list;
      final recovered = _issues.remove((studentId, _Resource.chat)) != null;
      final deltaRecovered = _issues.remove((studentId, _Resource.delta)) != null;
      if (recovered || deltaRecovered || !unchanged) notifyListeners();
    } catch (e) {
      if (_owns(studentId, _Resource.chat, request)) {
        _failed(studentId, _Resource.chat, e);
        notifyListeners();
      }
    }
  }

  // Mark teacher conversation as read
  void markTeacherChatRead(String teacherId) {
    final studentId = currentChild.id;
    final list = _teachersDb[studentId] ?? [];
    final idx = list.indexWhere((t) => t.matches(teacherId));
    if (idx != -1) {
      list[idx].unreadCount = 0;
      list[idx].unread = false;
      notifyListeners();
    }
    if (studentId.isNotEmpty) {
      ParentApiService.markChatThreadRead(studentId).catchError((_) => false);
    }
  }

  // Delta polling for active teacher chat
  static int _chatOrder(Message a, Message b) {
    final byTime = a.timestamp.compareTo(b.timestamp);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  static bool _sameChatMessage(Message a, Message b) =>
      a.id == b.id && a.readAt == b.readAt && a.isDeleted == b.isDeleted &&
      a.text == b.text && a.status == b.status;

  Future<void> pollChatDelta(String teacherId) async {
    final studentId = currentChild.id;
    if (_yearUnavailable || !_linked(studentId)) return;
    final list = _teachersDb[studentId] ?? [];
    final idx = list.indexWhere((t) => t.matches(teacherId));
    if (idx == -1) return;
    final teacher = list[idx];
    final thread = teacher.threadId;
    return _read(studentId, _Resource.delta, () async {
      final request = _begin(studentId, _Resource.delta);
      bool current() => _owns(studentId, _Resource.delta, request) &&
          currentChild.id == studentId && _teachersDb[studentId] == list &&
          idx < list.length && identical(list[idx], teacher) &&
          teacher.threadId == thread;
      try {
        // Replay a small overlap for late commits. Within a batch use strict
        // keyset pagination so even a whole page of equal times progresses.
        final cursor = teacher.chatThrough;
        const overlap = Duration(seconds: 5);
        // Once the cursor settles, avoid downloading the same burst every poll.
        final replay = cursor != null && DateTime.now().difference(cursor.observed) < overlap;
        var since = replay
            ? DateTime.tryParse(cursor.time)?.toUtc().subtract(overlap).toIso8601String()
            : cursor?.time;
        String? afterId = replay || thread == null ? null : cursor?.id;
        var expectedThread = thread;
        final incoming = <String, Message>{};
        while (true) {
          final res = await ParentApiService.getChatDeltaMessages(
            studentId, since: since, afterId: afterId, threadId: expectedThread,
          );
          if (!current()) return;
          final received = res['threadId'] as String?;
          expectedThread ??= received;
          if (received != null && received != expectedThread) {
            throw const FormatException('Chat thread changed');
          }
          final page = (res['messages'] as List)
              .map((m) => Message.fromJson(m as Map<String, dynamic>)).toList();
          for (final m in page) {
            incoming[m.id] = m;
          }
          if (res['hasMore'] != true) break;
          final last = page.lastOrNull;
          if (last == null || expectedThread == null || last.id.isEmpty ||
              DateTime.tryParse(last.timestamp) == null ||
              (afterId != null && (last.timestamp.compareTo(since!) < 0 ||
                  (last.timestamp == since && last.id.compareTo(afterId) <= 0)))) {
            throw const FormatException('Invalid chat continuation');
          }
          since = last.timestamp;
          afterId = last.id;
        }
        // Commit once, only after every page succeeded. Include sends that
        // completed while waiting for the server.
        if (incoming.isNotEmpty) {
          final merged = {for (final m in teacher.messages) m.id: m};
          var hasInbound = false;
          var changed = false;
          for (final m in incoming.values) {
            final old = merged[m.id];
            if (old == null && m.sender == 'teacher') hasInbound = true;
            if (old == null || !_sameChatMessage(old, m)) changed = true;
            merged[m.id] = m;
            final high = teacher.chatThrough;
            if (high == null || m.timestamp.compareTo(high.time) > 0 ||
                (m.timestamp == high.time && m.id.compareTo(high.id) > 0)) {
              teacher.chatThrough = (time: m.timestamp, id: m.id, observed: DateTime.now());
            }
          }
          if (changed) {
            teacher.messages
              ..clear()
              ..addAll(merged.values)
              ..sort(_chatOrder);
            final last = teacher.messages.last;
            teacher.lastMessage = last.text;
            teacher.lastMessageAt = DateTime.tryParse(last.timestamp)?.toLocal();
            if (hasInbound) {
              teacher.unreadCount = 0;
              teacher.unread = false;
              ParentApiService.markChatThreadRead(studentId).catchError((_) => false);
            }
            notifyListeners();
          }
        }
        if (_issues[(studentId, _Resource.delta)] != LoadIssue.denied &&
            _issues.remove((studentId, _Resource.delta)) != null) {
          notifyListeners();
        }
      } catch (e) {
        if (_owns(studentId, _Resource.delta, request)) {
          _failed(studentId, _Resource.delta, e);
          notifyListeners();
        }
      }
    }, filter: (teacherId, list, thread));
  }

  // Soft delete a message
  Future<void> deleteParentMessage(String teacherId, String messageId) async {
    final studentId = currentChild.id;
    final list = _teachersDb[studentId] ?? [];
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
    if (studentId.isNotEmpty) {
      ParentApiService.deleteChatMessage(studentId, messageId).catchError((_) => false);
    }
  }

  // Message Teacher with optimistic append and status updates
  void addParentMessage(String teacherId, String text) {
    if (_yearUnavailable) return;
    final owner = _session;
    final studentId = currentChild.id;
    final list = _teachersDb[studentId] ?? [];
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

    if (studentId.isNotEmpty) {
      ParentApiService.sendMessage(studentId, text).then((res) {
        if (owner != _session) return;
        final currentList = _teachersDb[studentId] ?? [];
        final currentIdx = currentList.indexWhere((t) => t.matches(teacherId));
        if (currentIdx != -1 && res['id'] != null) {
          final mIdx = currentList[currentIdx].messages.indexWhere((m) => m.id == tempId);
          if (mIdx != -1) {
            if (currentList[currentIdx].messages.any((m) => m.id == res['id'])) {
              currentList[currentIdx].messages.removeAt(mIdx);
              notifyListeners();
              return;
            }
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
        if (owner != _session) return;
        final teachers = _teachersDb[studentId] ?? [];
        for (final teacher in teachers) {
          final index = teacher.messages.indexWhere((m) => m.id == tempId);
          if (index < 0) continue;
          teacher.messages[index] = Message(id: tempId, text: text, sender: 'parent',
              timestamp: timeIso, status: 'unconfirmed');
          notifyListeners();
          break;
        }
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
