import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';
import '../screens/chat_screen.dart';
import '../screens/class_update_screen.dart';
import '../screens/notice_screen.dart';
import '../state/app_state.dart';
import 'api_service.dart';
import 'device_info_service.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
  } catch (_) {}
  debugPrint('[PushBackground] Handling background message: ${message.messageId}');
}

class NotificationNavigationService {
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  static final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  static const AndroidNotificationChannel _highImportanceChannel =
      AndroidNotificationChannel(
    'high_importance_channel',
    'High Importance Notifications',
    description: 'This channel is used for important school notifications.',
    importance: Importance.max,
    playSound: true,
    enableVibration: true,
  );

  static bool _isInitialized = false;

  /// Active chat identifier currently open in view (suppresses foreground notification banners)
  static String? activeChatThreadId;
  static String? activeTeacherId;
  static String? activeChatStudentId;
  static Object? activeChatRoute;

  /// Initializes Firebase and Local Notification subsystems safely
  static Future<void> initialize() async {
    if (_isInitialized) return;

    try {
      // 1. Initialize Firebase App if configured
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

      // 2. Setup Android notification channel
      if (!kIsWeb && Platform.isAndroid) {
        await _localNotifications
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()
            ?.createNotificationChannel(_highImportanceChannel);
      }

      // 3. Initialize Local Notifications Plugin
      const androidSettings =
          AndroidInitializationSettings('@drawable/ic_stat_veyho_v');
      const iosSettings = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );

      const initSettings = InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
      );

      await _localNotifications.initialize(
        initSettings,
        onDidReceiveNotificationResponse: (response) {
          if (response.payload != null && response.payload!.isNotEmpty) {
            try {
              final Map<String, dynamic> data = jsonDecode(response.payload!);
              handleNotificationPayload(data);
            } catch (e) {
              debugPrint('[LocalNotification] Payload parse error: $e');
            }
          }
        },
      );

      // 4. Foreground Message Listener -> Display Heads-Up Banner & Auto-Sync In-App State
      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        debugPrint('[FCM Foreground] Received: ${message.notification?.title}');
        _showForegroundNotification(message);
        _syncAppStateOnNotification(message.data);
      });

      // 5. Background Message Open Listener (App running in background)
      FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
        debugPrint('[FCM OpenedApp] User tapped notification from background');
        handleNotificationPayload(message.data);
      });

      // 6. Token Refresh Listener
      FirebaseMessaging.instance.onTokenRefresh.listen((newToken) async {
        debugPrint('[FCM] Token refreshed');
        final telemetry = await DeviceInfoService.getDeviceTelemetry();
        await ApiService.registerDeviceToken(
          deviceToken: newToken,
          platform: telemetry.platform,
          deviceUuid: telemetry.deviceUuid,
          deviceModel: telemetry.deviceModel,
          deviceManufacturer: telemetry.deviceManufacturer,
          osVersion: telemetry.osVersion,
          appVersion: telemetry.appVersion,
          locale: telemetry.locale,
          timezone: telemetry.timezone,
        );
      });

      _isInitialized = true;
      debugPrint('✓ [NotificationNavigationService] Successfully initialized');
    } catch (e) {
      debugPrint(
        '⚠️ [NotificationNavigationService] Firebase initialization note: $e',
      );
    }
  }

  static bool _initialNotificationHandled = false;

  /// Check if the app was launched by tapping a push notification from terminated state
  static Future<void> checkInitialNotification() async {
    if (_initialNotificationHandled) return;
    try {
      final initialMessage =
          await FirebaseMessaging.instance.getInitialMessage();
      if (initialMessage != null) {
        _initialNotificationHandled = true;
        debugPrint('[FCM Terminated] App launched from notification');
        // Dispatch on the next frame once widget tree and Navigator are ready
        WidgetsBinding.instance.addPostFrameCallback((_) {
          handleNotificationPayload(initialMessage.data);
        });
      }
    } catch (e) {
      debugPrint('[FCM] checkInitialNotification error: $e');
    }
  }

  /// Displays foreground notification heads-up banner
  static void _showForegroundNotification(RemoteMessage message) {
    final notification = message.notification;
    if (notification == null) return;

    // Suppress notification banner if user currently has this chat thread open
    final chatThread = message.data['threadId']?.toString();
    final teacherId = message.data['teacherId']?.toString();
    final type = message.data['type']?.toString().toLowerCase();
    if (type == 'chat' || type == 'parent_chat') {
      final matchesThread = activeChatThreadId != null &&
          (activeChatThreadId == chatThread || activeChatThreadId == teacherId);
      final matchesTeacher = activeTeacherId != null &&
          (activeTeacherId == teacherId || activeTeacherId == chatThread);
      final studentId = message.data['studentId']?.toString();
      final sameChild = studentId == activeChatStudentId && studentId != null;
      if ((sameChild && (matchesThread || matchesTeacher)) ||
          (studentId == null && chatThread != null && activeChatThreadId == chatThread)) {
        debugPrint('[FCM Foreground] Suppressed heads-up banner for active chat thread $chatThread / $teacherId');
        return;
      }
    }

    final androidDetails = AndroidNotificationDetails(
      _highImportanceChannel.id,
      _highImportanceChannel.name,
      channelDescription: _highImportanceChannel.description,
      importance: Importance.max,
      priority: Priority.high,
      icon: '@drawable/ic_stat_veyho_v',
      color: const Color(0xFF2F6B8A), // AppColors.primaryTeal
      playSound: true,
      enableVibration: true,
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    final payloadString =
        message.data.isNotEmpty ? jsonEncode(message.data) : null;

    _localNotifications.show(
      message.hashCode,
      notification.title,
      notification.body,
      details,
      payload: payloadString,
    );
  }

  /// Request push permission and register token with backend.
  /// If already authorized, skips prompt and quietly refreshes token.
  static Future<bool> requestPermissionAndRegister() async {
    try {
      final messaging = FirebaseMessaging.instance;

      // 1. Check current permission status first
      final currentSettings = await messaging.getNotificationSettings();
      if (currentSettings.authorizationStatus == AuthorizationStatus.authorized ||
          currentSettings.authorizationStatus == AuthorizationStatus.provisional) {
        // Already authorized on this device -> register token silently with zero popups
        return await _fetchAndRegisterToken(messaging);
      }

      // 2. If not yet determined, prompt using Android OS native dialog (Screenshot 2)
      final settings = await messaging.requestPermission(
        alert: true,
        announcement: false,
        badge: true,
        carPlay: false,
        criticalAlert: false,
        provisional: false,
        sound: true,
      );

      final isAuthorized =
          settings.authorizationStatus == AuthorizationStatus.authorized ||
              settings.authorizationStatus == AuthorizationStatus.provisional;

      if (!isAuthorized) {
        debugPrint('[FCM] Push permissions denied or dismissed by user');
        return false;
      }

      return await _fetchAndRegisterToken(messaging);
    } catch (e) {
      debugPrint('[FCM] requestPermissionAndRegister error: $e');
    }
    return false;
  }

  static const String _lastRegisteredTokenKey = 'last_registered_fcm_token';
  static const String _lastRegisteredVersionKey = 'last_registered_app_version';

  /// Silently syncs FCM token on app resume only if token or app version changed
  static Future<void> syncTokenIfNeeded() async {
    try {
      final messaging = FirebaseMessaging.instance;
      final settings = await messaging.getNotificationSettings();
      if (settings.authorizationStatus != AuthorizationStatus.authorized &&
          settings.authorizationStatus != AuthorizationStatus.provisional) {
        return;
      }

      final token = await messaging.getToken();
      if (token == null || token.isEmpty) return;

      final telemetry = await DeviceInfoService.getDeviceTelemetry();
      final prefs = await SharedPreferences.getInstance();
      final lastToken = prefs.getString(_lastRegisteredTokenKey);
      final lastVersion = prefs.getString(_lastRegisteredVersionKey);

      if (token == lastToken && telemetry.appVersion == lastVersion) {
        return;
      }

      await ApiService.registerDeviceToken(
        deviceToken: token,
        platform: telemetry.platform,
        deviceUuid: telemetry.deviceUuid,
        deviceModel: telemetry.deviceModel,
        deviceManufacturer: telemetry.deviceManufacturer,
        osVersion: telemetry.osVersion,
        appVersion: telemetry.appVersion,
        locale: telemetry.locale,
        timezone: telemetry.timezone,
      );
      await prefs.setString(_lastRegisteredTokenKey, token);
      await prefs.setString(_lastRegisteredVersionKey, telemetry.appVersion);
      debugPrint('[FCM] Token synced on resume/update');
    } catch (e) {
      debugPrint('[FCM] syncTokenIfNeeded note: $e');
    }
  }

  /// Fetches FCM device token and registers with the backend
  static Future<bool> _fetchAndRegisterToken(FirebaseMessaging messaging) async {
    try {
      String? token;
      try {
        token = await messaging.getToken();
      } catch (e) {
        debugPrint('[FCM] Error fetching APNs/FCM token: $e');
      }

      if (token != null && token.isNotEmpty) {
        debugPrint('[FCM] Token obtained: ${token.substring(0, 15)}...');
        final telemetry = await DeviceInfoService.getDeviceTelemetry();
        await ApiService.registerDeviceToken(
          deviceToken: token,
          platform: telemetry.platform,
          deviceUuid: telemetry.deviceUuid,
          deviceModel: telemetry.deviceModel,
          deviceManufacturer: telemetry.deviceManufacturer,
          osVersion: telemetry.osVersion,
          appVersion: telemetry.appVersion,
          locale: telemetry.locale,
          timezone: telemetry.timezone,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_lastRegisteredTokenKey, token);
        await prefs.setString(_lastRegisteredVersionKey, telemetry.appVersion);
        return true;
      }
    } catch (e) {
      debugPrint('[FCM] _fetchAndRegisterToken error: $e');
    }
    return false;
  }

  /// Deep-Link Routing with Child-Context Auto-Switching
  static Future<void> unregisterDeviceToken() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_lastRegisteredTokenKey);
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        await ApiService.removeDeviceToken(token);
        debugPrint('[FCM] Device token removed on logout');
      }
    } catch (e) {
      debugPrint('[FCM] unregisterDeviceToken note: $e');
    }
  }

  /// Real-time state synchronization when a notification arrives or is opened
  static void _syncAppStateOnNotification(Map<String, dynamic> data) {
    try {
      final context = navigatorKey.currentContext;
      if (context != null) {
        final appState = Provider.of<AppState>(context, listen: false);
        final studentId = data['studentId']?.toString();
        final targetChildId = (studentId != null && studentId.isNotEmpty)
            ? appState.resolveChildId(studentId)
            : appState.currentChild.id;

        if (appState.loggedIn && targetChildId != null && targetChildId.isNotEmpty) {
          final type = data['type']?.toString().toLowerCase();
          final chatThread = data['threadId']?.toString();
          final teacherId = data['teacherId']?.toString();
          final isChat = (type == 'chat' || type == 'parent_chat');
          final matchesChat = isChat &&
              targetChildId == activeChatStudentId && targetChildId == appState.currentChild.id &&
              ((activeChatThreadId != null && (activeChatThreadId == chatThread || activeChatThreadId == teacherId)) ||
               (activeTeacherId != null && (activeTeacherId == teacherId || activeTeacherId == chatThread)));
          if (matchesChat) {
            final target = activeTeacherId ?? teacherId ?? activeChatThreadId;
            if (target != null && target.isNotEmpty) {
              appState.pollChatDelta(target);
            }
          } else if (isChat && targetChildId == appState.currentChild.id) {
            appState.fetchChatForActiveChild();
          } else if (type == 'fees' || type == 'fee_due') {
            appState.refreshFeeTile(targetChildId);
          } else if (type == 'holiday' || type == 'holidays') {
            appState.fetchAcademicYearsAndHolidays(silent: true);
          } else if (type == 'event' || type == 'events') {
            appState.fetchEvents(targetChildId, automatic: true, silent: true);
            appState.fetchGallery(targetChildId, silent: true);
          } else if (const {'notice', 'broadcast', 'school_notice', 'class_notice',
              'homework', 'classwork', 'class_update', 'gallery'}.contains(type)) {
            appState.syncChildBroadcasts(targetChildId, silent: true);
            // Published event media can also create a gallery notice.
            if (!const {'homework', 'classwork', 'class_update'}.contains(type)) {
              appState.fetchGallery(targetChildId, silent: true);
            }
          } else {
            debugPrint('[FCM Sync] Auto-refreshing live data for student: $targetChildId');
            appState.fetchLiveChildData(targetChildId);
          }
        }
      }
    } catch (e) {
      debugPrint('[FCM Sync] Note during auto-refresh: $e');
    }
  }

  /// Resolves the specific module notification type from `data['broadcastType']`
  /// when `data['type']` is generic (`notice`, `broadcast`, or empty).
  static String _resolveEffectiveType(Map<String, dynamic> data) {
    final rawType = data['type']?.toString().toLowerCase().trim() ?? '';
    final broadcastType =
        data['broadcastType']?.toString().toLowerCase().trim() ?? '';
    if ((rawType.isEmpty || rawType == 'notice' || rawType == 'broadcast') &&
        broadcastType.isNotEmpty) {
      return broadcastType;
    }
    return rawType;
  }

  static T? _firstWhereOrNull<T>(Iterable<T> items, bool Function(T) test) {
    for (final item in items) {
      if (test(item)) return item;
    }
    return null;
  }

  static void _resetToHome(NavigatorState nav) {
    nav.popUntil((route) => route.settings.name == '/home' || route.isFirst);
  }

  /// Deep-Link Routing with Child-Context Auto-Switching and List -> Detail stack
  static Future<void> handleNotificationPayload(
      Map<String, dynamic> data) async {
    debugPrint('[NotificationNavigation] Handling payload: $data');

    // Always sync state so data is fresh when navigating
    _syncAppStateOnNotification(data);

    final effectiveType = _resolveEffectiveType(data);
    final studentId = data['studentId']?.toString();
    final broadcastId = data['broadcastId']?.toString();
    final teacherId = data['teacherId']?.toString();
    final threadId = data['threadId']?.toString();

    final context = navigatorKey.currentContext;
    if (context == null) return;
    final appState = Provider.of<AppState>(context, listen: false);
    if (!appState.loggedIn) return;
    final owner = appState.session;
    final targeted = studentId != null && studentId.isNotEmpty;
    if (targeted && appState.resolveChildId(studentId) == null) {
      await appState.fetchLiveProfile(silent: true);
      if (!appState.loggedIn || appState.session != owner) return;
    }
    final childId = targeted ? appState.resolveChildId(studentId) : appState.currentChild.id;
    if (childId == null) return;
    bool stillSelected() => appState.loggedIn && owner == appState.session &&
        appState.currentChild.id == childId;
    if (targeted) {
      try {
        await appState.switchToChildById(studentId);
      } catch (e) {
        debugPrint('[NotificationNavigation] Sibling switch note: $e');
        return;
      }
    }
    if (!stillSelected()) return;

    final nav = navigatorKey.currentState;
    if (nav == null) {
      debugPrint('⚠️ NavigatorState is null. Cannot route.');
      return;
    }

    // 2. Skip pushing duplicate chat screen if user is already viewing this thread
    if (effectiveType == 'chat' || effectiveType == 'parent_chat') {
      final matchesActive = (teacherId != null &&
              teacherId.isNotEmpty &&
              activeTeacherId == teacherId) ||
          (threadId != null &&
              threadId.isNotEmpty &&
              activeChatThreadId == threadId);
      if (matchesActive && activeChatStudentId == childId) {
        return;
      }
    }

    // 3. Reset transient sub-routes (e.g. Health Records) back to /home
    _resetToHome(nav);

    // 4. Route to List -> Detail (falling back to List if item not found)
    switch (effectiveType) {
      case 'chat':
      case 'parent_chat':
        nav.pushNamed('/talk-to-teacher');
        if (((teacherId != null && teacherId.isNotEmpty) ||
                (threadId != null && threadId.isNotEmpty))) {
          Teacher? targetTeacher = _firstWhereOrNull(
            appState.teachers,
            (t) =>
                (teacherId != null && teacherId.isNotEmpty && t.id == teacherId) ||
                (threadId != null &&
                    threadId.isNotEmpty &&
                    (t.threadId == threadId || t.id == threadId)),
          );
          if (targetTeacher == null) {
            await appState.fetchChatForActiveChild();
            if (!stillSelected()) return;
            targetTeacher = _firstWhereOrNull(
              appState.teachers,
              (t) =>
                  (teacherId != null && teacherId.isNotEmpty && t.id == teacherId) ||
                  (threadId != null &&
                      threadId.isNotEmpty &&
                      (t.threadId == threadId || t.id == threadId)),
            );
          }
          if (targetTeacher != null && nav.mounted) {
            nav.push(
              MaterialPageRoute(
                builder: (_) => TeacherChatScreen(teacher: targetTeacher!, studentId: childId),
              ),
            );
          }
        }
        break;
      case 'homework':
      case 'classwork':
      case 'class_update':
        final String? filterArg = effectiveType == 'homework'
            ? 'Homework'
            : (effectiveType == 'classwork' ? 'Classwork' : null);
        nav.pushNamed('/class-update', arguments: filterArg);
        if (broadcastId != null && broadcastId.isNotEmpty) {
          ClassUpdate? targetUpdate = _firstWhereOrNull(
            appState.classUpdates,
            (u) => u.id == broadcastId,
          );
          if (targetUpdate == null && appState.currentChild.id.isNotEmpty) {
            await appState.syncChildBroadcasts(
              appState.currentChild.id,
              forceFull: true,
              targetId: broadcastId,
            );
            if (!stillSelected()) return;
            targetUpdate = _firstWhereOrNull(
              appState.classUpdates,
              (u) => u.id == broadcastId,
            );
          }
          if (targetUpdate != null && nav.mounted) {
            appState.markClassUpdateAsRead(targetUpdate.id);
            nav.push(
              MaterialPageRoute(
                builder: (_) => ClassUpdateDetailScreen(update: targetUpdate!),
              ),
            );
          }
        }
        break;
      case 'notice':
      case 'broadcast':
      case 'school_notice':
      case 'class_notice':
        final String? noticeArg = effectiveType == 'class_notice'
            ? 'Class'
            : (effectiveType == 'school_notice' ? 'School' : null);
        nav.pushNamed('/school-notice', arguments: noticeArg);
        if (broadcastId != null && broadcastId.isNotEmpty) {
          Notice? targetNotice = _firstWhereOrNull(
            appState.notices,
            (n) => n.id == broadcastId,
          );
          if (targetNotice == null && appState.currentChild.id.isNotEmpty) {
            await appState.syncChildBroadcasts(
              appState.currentChild.id,
              forceFull: true,
              targetId: broadcastId,
            );
            if (!stillSelected()) return;
            targetNotice = _firstWhereOrNull(
              appState.notices,
              (n) => n.id == broadcastId,
            );
          }
          if (targetNotice != null && nav.mounted) {
            appState.markNoticeAsRead(targetNotice.id);
            nav.push(
              MaterialPageRoute(
                builder: (_) => NoticeDetailScreen(notice: targetNotice!),
              ),
            );
          }
        }
        break;
      case 'attendance':
        nav.pushNamed('/attendance');
        break;
      case 'fees':
      case 'fee_due':
        nav.pushNamed('/fees');
        break;
      case 'event':
      case 'events':
        nav.pushNamed('/events');
        break;
      case 'gallery':
        nav.pushNamed('/gallery');
        break;
      case 'holiday':
      case 'holidays':
        nav.pushNamed('/holidays');
        break;
      case 'exam':
      case 'exam_results':
        nav.pushNamed('/exam-results');
        break;
      case 'library':
        nav.pushNamed('/all-sections');
        nav.pushNamed('/library');
        break;
      default:
        // _resetToHome already returned cleanly to /home
        break;
    }
  }
}
