import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/care_models.dart';
import 'api_client.dart';

/// Sample NOVA backend responses for `USE_MOCK_API=true` (debug builds only).
///
/// The whole app still runs against the real Supabase project: sign-in,
/// tracking, medications, history and contacts are real. Only calls to the
/// FastAPI backend (AI, scans, weather, reports, SOS) are answered here, so the
/// app can be shown and tested without running the backend.
///
/// Saving a reviewed prescription, medication or lab report is the one thing
/// that cannot be mocked: the database only accepts those rows from the
/// backend after its safety review.
abstract final class MockBackend {
  static final _random = Random();

  static Future<Map<String, dynamic>> respond(
    String method,
    String path, {
    Map<String, dynamic>? payload,
  }) async {
    await Future<void>.delayed(Duration(milliseconds: 500 + _random.nextInt(500)));
    final uri = Uri.parse('https://mock.nova$path');
    final body = payload ?? const <String, dynamic>{};
    final route = uri.path;

    switch ((method, route)) {
      // ------------------------------------------------------------ privacy
      case ('GET', '/api/v1/privacy/ai'):
        return {
          'enabled': _aiConsent,
          'provider_available': true,
          'disclosure_version': AiPrivacyStatus.disclosureVersion,
        };
      case ('POST', '/api/v1/privacy/ai'):
        _aiConsent = body['enabled'] == true;
        return {'enabled': _aiConsent};
      case ('DELETE', '/api/v1/privacy/ai/chats'):
        return {'deleted': 0};

      // ------------------------------------------------------------ scans
      case ('POST', '/api/v1/scan/medical-text'):
        return {'text': body['lab_report'] == true ? _labText : _prescriptionText};
      case ('POST', '/api/v1/scan/prescription'):
        return _prescription;
      case ('POST', '/api/v1/scan/report'):
        return {
          'scan_id': 'mock-report-${DateTime.now().millisecondsSinceEpoch}',
          'confidence': 0.86,
          'report_type': 'Full blood count',
          'report_date': ymd(DateTime.now().subtract(const Duration(days: 2))),
          'notes': 'Sample results (mock mode). Check every value against your report.',
          'results': const [
            {'test': 'Haemoglobin', 'value_text': '13.4', 'unit': 'g/dL', 'reference_text': '12.0–15.5', 'reported_flag': null},
            {'test': 'White blood cells', 'value_text': '7.2', 'unit': '10^9/L', 'reference_text': '4.0–11.0', 'reported_flag': null},
            {'test': 'Platelets', 'value_text': '412', 'unit': '10^9/L', 'reference_text': '150–400', 'reported_flag': 'H'},
            {'test': 'Fasting glucose', 'value_text': '98', 'unit': 'mg/dL', 'reference_text': '70–100', 'reported_flag': null},
          ],
        };
      case ('POST', '/api/v1/scan/food'):
        return const {
          'description': 'Rice and curry: white rice, dhal, chicken curry and gotukola sambol',
          'calories': 640,
          'nutrients': {'protein_g': 32.0, 'carbs_g': 88.0, 'fat_g': 17.5},
          'confidence': 0.78,
        };
      case ('POST', '/api/v1/scan/prescription/confirm'):
      case ('POST', '/api/v1/medications/confirm'):
        throw ApiException(
            'Mock mode can’t save medicines. Only the NOVA backend can save them after its safety check. '
            'Start the backend and set USE_MOCK_API to false to save.');
      case ('POST', '/api/v1/scan/report/confirm'):
        throw ApiException(
            'Mock mode can’t save lab results. Start the NOVA backend and set USE_MOCK_API to false to save.');

      // ------------------------------------------------------------ assistant
      case ('POST', '/api/v1/symptoms/check'):
        final text = [
          body['name'], body['notes'], body['symptom'], body['description'],
        ].whereType<String>().join(' ');
        return _emergencyCheck(text);
      case ('POST', '/api/v1/assistant/chat'):
        final message = (body['message'] as String?) ?? '';
        if (body['emergency_only'] == true) return _emergencyCheck(message);
        final shared = (body['health_data'] as List?)?.whereType<String>().toList() ?? const <String>[];
        return {
          'reply': _chatReply(message, shared),
          'emergency': false,
          'sources': [
            for (final kind in shared) ...?_sourcesFor[kind],
            if (body['weather'] != null) 'weather',
          ],
        };
      case ('POST', '/api/v1/assistant/comparison'):
        return {
          'reply': 'Sample comparison (mock mode): on the days you logged more sleep, your mood logs were '
              'slightly better. This is a pattern in your own records, not a medical finding.',
          'emergency': false,
          'sources': const ['sleep', 'mood'],
        };

      // ------------------------------------------------------------ weather
      case ('GET', '/api/v1/weather/cities'):
        final query = (uri.queryParameters['query'] ?? '').toLowerCase();
        return {
          'cities': [
            for (final city in _cities)
              if (query.isEmpty || (city['name'] as String).toLowerCase().contains(query)) city,
          ],
        };
      case ('GET', '/api/v1/weather/current'):
        final now = DateTime.now().toUtc();
        final today = DateTime.now();
        return {
          'status': 'live',
          'observed_at': now.toIso8601String(),
          'fetched_at': now.toIso8601String(),
          'fresh_until': now.add(const Duration(minutes: 30)).toIso8601String(),
          'expires_at': now.add(const Duration(hours: 3)).toIso8601String(),
          'current': const {
            'temperature_c': 30,
            'feels_like_c': 34,
            'humidity_pct': 78,
            'condition': 'Partly cloudy',
          },
          'forecast': [
            for (var i = 0; i < 3; i++)
              {
                'date': ymd(today.add(Duration(days: i))),
                'low_c': 25 + i % 2,
                'high_c': 31 - i % 2,
                'precipitation_pct': [40, 70, 20][i],
                'condition': ['Partly cloudy', 'Showers', 'Sunny'][i],
              },
          ],
          'wellness': 'Hot and humid today. Sip water through the day and keep walks to the cooler morning or evening.',
        };
      case ('POST', '/api/v1/weather/outdoor-notice'):
        final now = DateTime.now().toUtc();
        return {
          'status': 'eligible',
          'city_id': body['city_id'],
          'source': 'Open-Meteo',
          'date': ymd(DateTime.now().add(const Duration(days: 1))),
          'precipitation_pct': 70,
          'fetched_at': now.toIso8601String(),
          'valid_until': now.add(const Duration(hours: 3)).toIso8601String(),
        };

      // ------------------------------------------------------------ reports
      case ('GET', '/api/v1/reports/daily'):
        return {
          'report': 'Sample summary (mock mode). Your water, sleep, mood and medication logs for this day are shown '
              'below. Keep a steady routine: regular sleep, water through the day and doses on time. '
              'Start the NOVA backend to get a summary written from your real records.',
        };
      case ('GET', '/api/v1/reports/automatic'):
        return {'enabled': _automaticReports, 'time_zone': _automaticZone, 'reports': const []};
      case ('PUT', '/api/v1/reports/automatic'):
        _automaticReports = body['enabled'] == true;
        _automaticZone = body['time_zone'] as String?;
        return {'enabled': _automaticReports, 'time_zone': _automaticZone};
      case ('POST', '/api/v1/reports/automatic/notice'):
        return {'claimed': false};

      // ------------------------------------------------------------ emergency
      case ('POST', '/api/v1/emergency/trigger'):
        _lastSos = await _simulatedSos();
        return _lastSos!;
    }

    if (method == 'GET' && route.startsWith('/api/v1/reports/automatic/')) {
      throw ApiException('This saved report is unavailable.');
    }
    if (method == 'GET' && route.startsWith('/api/v1/emergency/') && route.endsWith('/status')) {
      return _lastSos ?? await _simulatedSos();
    }
    throw ApiException('This feature needs the NOVA backend. Set USE_MOCK_API to false and start the backend.');
  }

  // ------------------------------------------------------------------ state
  static bool _aiConsent = true;
  static bool _automaticReports = false;
  static String? _automaticZone;
  static Map<String, dynamic>? _lastSos;

  static Future<Map<String, dynamic>> _simulatedSos() async {
    var ids = <String>[];
    try {
      final rows = await Supabase.instance.client.from('emergency_contacts').select('id');
      ids = [for (final row in rows) if (row['id'] is String) row['id'] as String];
    } catch (_) {
      // Contacts are optional for a simulated alert.
    }
    return {
      'status': ids.isEmpty ? 'no_contacts' : 'simulated',
      'attempt_id': 'mock-sos-${DateTime.now().millisecondsSinceEpoch}',
      'contacts_total': ids.length,
      'recipients': [for (final id in ids) {'contact_id': id, 'status': 'simulated'}],
      'can_refresh': false,
    };
  }

  static Map<String, dynamic> _emergencyCheck(String text) {
    final emergency = RegExp(
      r"chest pain|can'?t breathe|cannot breathe|short(ness)? of breath|unconscious|fainted|seizure|"
      r'stroke|severe bleeding|overdose|suicid|kill myself|anaphyla',
      caseSensitive: false,
    ).hasMatch(text);
    return emergency
        ? {
            'emergency': true,
            'reply': 'This could be an emergency. Call 1990 now or go to the nearest hospital. '
                'If someone is with you, ask them to help.',
          }
        : {'emergency': false, 'reply': ''};
  }

  static const _sourcesFor = {
    'logs': ['water', 'sleep', 'mood', 'meals', 'symptoms'],
    'medications': ['medications', 'allergies', 'medicine safety'],
    'lab_results': ['lab results'],
    'profile': ['profile'],
    'heart_rate': ['heart rate'],
    'wearable_activity': ['wearable activity'],
    'cycle': ['cycle'],
  };

  static String _chatReply(String message, List<String> shared) {
    final q = message.toLowerCase();
    final hasLogs = shared.contains('logs');
    if (q.contains('water') || q.contains('drink') || q.contains('hydrat')) {
      return hasLogs
          ? 'Sample answer (mock mode): I checked your water logs for today. Aim to spread drinks across the day, '
              'and a glass with each meal makes it easier to stay on track.'
          : 'Share your logs with me to check how much water you logged. In general, sip water through the day '
              'and have a little more on hot, humid days.';
    }
    if (q.contains('sleep')) {
      return hasLogs
          ? 'Sample answer (mock mode): your recent sleep logs show some short nights. A fixed bedtime and less '
              'screen time in the last hour before bed usually helps.'
          : 'Share your logs so I can summarise your sleep. Most adults feel best with 7 to 9 hours.';
    }
    if (q.contains('meal') || q.contains('food') || q.contains('eat')) {
      return hasLogs
          ? 'Sample answer (mock mode): your recent meals were mostly rice and curry. Adding a portion of '
              'vegetables or fruit to one meal a day is an easy win.'
          : 'Share your logs so I can look at your recent meals.';
    }
    if (q.contains('medic') || q.contains('dose') || q.contains('pill')) {
      return shared.contains('medications')
          ? 'Sample answer (mock mode): your medicines are listed in Medications with today’s dose times. '
              'Always follow your doctor or pharmacist’s instructions.'
          : 'Share your medications so I can answer questions about your doses.';
    }
    return 'Sample answer (mock mode). Start the NOVA backend to get real answers based on the records you share. '
        'NOVA gives guidance, not medical advice.';
  }

  static const _prescriptionText = '''Dr. A. Perera — General Practice
Patient: (name hidden)
1. Amoxicillin 500 mg capsule — 1 capsule three times a day for 5 days, after meals
2. Paracetamol 500 mg tablet — 2 tablets when needed for fever, no more than 4 times a day''';

  static const _labText = '''Full blood count
Haemoglobin 13.4 g/dL (12.0–15.5)
White blood cells 7.2 10^9/L (4.0–11.0)
Platelets 412 10^9/L (150–400) H
Fasting glucose 98 mg/dL (70–100)''';

  static final _prescription = <String, dynamic>{
    'scan_id': 'mock-rx',
    'confidence': 0.91,
    'notes': 'Sample prescription (mock mode). Check every medicine against your prescription.',
    'safety_check_status': 'completed',
    'warnings': const [],
    'medications': const [
      {
        'name': 'Amoxicillin',
        'dosage': '500 mg',
        'frequency': 'Three times a day',
        'duration_days': 5,
        'duration_text': '5 days',
        'instructions': 'After meals',
      },
      {
        'name': 'Paracetamol',
        'dosage': '1 g (2 × 500 mg)',
        'frequency': 'When needed, up to 4 times a day',
        'instructions': 'For fever. Leave at least 4 hours between doses.',
      },
    ],
  };

  static const _cities = [
    {'id': 1248991, 'name': 'Colombo', 'region': 'Western', 'country': 'Sri Lanka'},
    {'id': 1235846, 'name': 'Matara', 'region': 'Southern', 'country': 'Sri Lanka'},
    {'id': 1241622, 'name': 'Galle', 'region': 'Southern', 'country': 'Sri Lanka'},
    {'id': 1241964, 'name': 'Kandy', 'region': 'Central', 'country': 'Sri Lanka'},
    {'id': 1244926, 'name': 'Homagama', 'region': 'Western', 'country': 'Sri Lanka'},
  ];
}
