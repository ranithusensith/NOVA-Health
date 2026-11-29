// Firebase settings for the NOVA Health Firebase project (nova-health-517f6).
// Same format as `flutterfire configure` output. These values identify the
// Firebase project and app; they are not secrets.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  /// Options for the current platform, or null where Firebase is not set up
  /// (web, desktop and widget tests).
  static FirebaseOptions? get currentPlatform {
    if (kIsWeb) return null;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => android,
      TargetPlatform.iOS => ios,
      _ => null,
    };
  }

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyCmOnh32mnD7x3GcmrnlLxI0HqrJ7ewqps',
    appId: '1:774879219843:android:1ddf0a2006d235f9ce0bb6',
    messagingSenderId: '774879219843',
    projectId: 'nova-health-517f6',
    storageBucket: 'nova-health-517f6.firebasestorage.app',
  );

  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'AIzaSyDTzR5Yy3mWINEoZZTQvSX3jWVumlaQwPs',
    appId: '1:774879219843:ios:df6d52cca12bf74ace0bb6',
    messagingSenderId: '774879219843',
    projectId: 'nova-health-517f6',
    storageBucket: 'nova-health-517f6.firebasestorage.app',
    iosBundleId: 'lk.novahealth.app',
  );
}
