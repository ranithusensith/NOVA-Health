import 'dart:async';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../firebase_options.dart';
import 'privacy_diagnostics.dart';

/// Push messages that arrive while the app is in the background or closed.
/// Notification messages are shown by the system; nothing else is needed here.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundMessage(RemoteMessage message) async {
  final options = DefaultFirebaseOptions.currentPlatform;
  if (options != null && Firebase.apps.isEmpty) await Firebase.initializeApp(options: options);
}

/// Firebase for NOVA Health: push notifications (Cloud Messaging), usage
/// analytics and crash reports.
///
/// Privacy rules, matching the rest of the app:
/// * no health data, names or account IDs are ever sent to Firebase;
/// * analytics records only which tab or feature was opened;
/// * crash reports carry the error type and stack trace only, never the
///   error message (it can contain patient data, see privacy_diagnostics);
/// * the user can turn analytics and crash reports off in Profile.
class FirebaseService {
  FirebaseService._();
  static final FirebaseService instance = FirebaseService._();

  /// Shows push messages that arrive while the app is open (Android).
  final messengerKey = GlobalKey<ScaffoldMessengerState>();

  bool _ready = false;
  bool get ready => _ready;
  bool _shareUsage = true;
  StreamSubscription<AuthState>? _auth;
  StreamSubscription<String>? _tokenRefresh;
  String? _registeredToken;

  /// Starts Firebase. Never throws: the app works the same without it.
  Future<void> init({required bool shareUsage}) async {
    final options = DefaultFirebaseOptions.currentPlatform;
    if (options == null || _ready) return;
    try {
      await Firebase.initializeApp(options: options).timeout(const Duration(seconds: 10));
      _ready = true;
      await setUsageSharing(shareUsage);
      await FirebaseAnalytics.instance.setConsent(
        adStorageConsentGranted: false,
        adUserDataConsentGranted: false,
        adPersonalizationSignalsConsentGranted: false,
      );
      _installCrashReporting();
      FirebaseMessaging.onBackgroundMessage(firebaseBackgroundMessage);
      await FirebaseMessaging.instance.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );
      FirebaseMessaging.onMessage.listen(_showForegroundMessage);
    } catch (_) {
      logAppEvent('Firebase could not start.');
    }
  }

  /// Registers this device for push messages while someone is signed in.
  /// Call after Supabase has started.
  void attachAccount() {
    if (!_ready || _auth != null) return;
    final auth = Supabase.instance.client.auth;
    if (auth.currentUser != null) unawaited(_registerDevice());
    _auth = auth.onAuthStateChange.listen((state) {
      switch (state.event) {
        case AuthChangeEvent.signedIn:
          unawaited(_registerDevice());
        case AuthChangeEvent.signedOut:
          unawaited(_forgetDevice());
        default:
          break;
      }
    });
  }

  /// Turns analytics and crash reports on or off (Profile → Privacy).
  Future<void> setUsageSharing(bool enabled) async {
    _shareUsage = enabled;
    if (!_ready) return;
    try {
      await FirebaseAnalytics.instance.setAnalyticsCollectionEnabled(enabled);
      // Crash reports from debug runs on developer machines are just noise.
      await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(enabled && !kDebugMode);
    } catch (_) {
      logAppEvent('Could not update usage sharing.');
    }
  }

  /// Records which tab or screen was opened. Never pass user data here.
  void logScreen(String name) {
    if (!_ready || !_shareUsage) return;
    unawaited(FirebaseAnalytics.instance.logScreenView(screenName: name).catchError((_) {}));
  }

  /// Records that a feature was used, for example `scan_started`.
  /// Parameters must be fixed labels, never user data.
  void logFeature(String name, [Map<String, String>? labels]) {
    if (!_ready || !_shareUsage) return;
    unawaited(FirebaseAnalytics.instance.logEvent(name: name, parameters: labels).catchError((_) {}));
  }

  void _installCrashReporting() {
    final previousFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      previousFlutter?.call(details);
      _recordCrash(details.exception, details.stack, fatal: true);
    };
    final dispatcher = PlatformDispatcher.instance;
    final previousDispatcher = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      previousDispatcher?.call(error, stack);
      _recordCrash(error, stack, fatal: true);
      return true;
    };
  }

  void _recordCrash(Object error, StackTrace? stack, {required bool fatal}) {
    if (!_shareUsage) return;
    unawaited(FirebaseCrashlytics.instance
        .recordError(_RedactedError(error.runtimeType.toString()), stack, fatal: fatal, printDetails: false)
        .catchError((_) {}));
  }

  Future<void> _registerDevice() async {
    try {
      final messaging = FirebaseMessaging.instance;
      final permission = await messaging.requestPermission();
      if (permission.authorizationStatus == AuthorizationStatus.denied) return;
      final token = await messaging.getToken();
      if (token != null) await _saveToken(token);
      await messaging.subscribeToTopic('nova-announcements');
      _tokenRefresh ??= messaging.onTokenRefresh.listen((token) => unawaited(_saveToken(token)));
    } catch (_) {
      // The iOS simulator and phones without Google Play services have no
      // push token. Reminders still work through local notifications.
      logAppEvent('Push notifications are unavailable on this device.');
    }
  }

  Future<void> _saveToken(String token) async {
    if (Supabase.instance.client.auth.currentUser == null || token == _registeredToken) return;
    try {
      await Supabase.instance.client.rpc('register_push_token', params: {
        'push_token': token,
        'device_platform': defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
      });
      _registeredToken = token;
    } catch (_) {
      logAppEvent('Could not save the push token.');
    }
  }

  /// After sign-out the old token is deleted, so the previous account's
  /// messages can no longer reach this phone.
  Future<void> _forgetDevice() async {
    _registeredToken = null;
    await _tokenRefresh?.cancel();
    _tokenRefresh = null;
    try {
      await FirebaseMessaging.instance.unsubscribeFromTopic('nova-announcements');
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {
      logAppEvent('Could not remove the push token.');
    }
  }

  void _showForegroundMessage(RemoteMessage message) {
    // iOS shows the banner itself (see setForegroundNotificationPresentationOptions).
    if (defaultTargetPlatform == TargetPlatform.iOS) return;
    final notification = message.notification;
    if (notification == null) return;
    final text = [notification.title, notification.body].whereType<String>().join(': ');
    if (text.isEmpty) return;
    messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
  }
}

/// Carries only the error type to Crashlytics.
class _RedactedError implements Exception {
  const _RedactedError(this.type);
  final String type;

  @override
  String toString() => type;
}
