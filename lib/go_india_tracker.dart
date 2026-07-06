import 'dart:async';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:app_links/app_links.dart';
import 'package:android_play_install_referrer/android_play_install_referrer.dart';

import 'src/api_client.dart';
import 'src/fingerprinter.dart';

class DeepLinkData {
  final bool matchFound;
  final String? shortCode;
  final String? longUrl;
  final String? targetDestination;
  final Map<String, dynamic>? params;

  DeepLinkData({
    required this.matchFound,
    this.shortCode,
    this.longUrl,
    this.targetDestination,
    this.params,
  });
}

class GoIndiaTracker {
  static late ApiClient _apiClient;
  static late AppLinks _appLinks;
  
  static final StreamController<DeepLinkData> _deepLinkController = StreamController<DeepLinkData>.broadcast();
  static Stream<DeepLinkData> get onDeepLinkReceived => _deepLinkController.stream;

  static Future<void> init({required String sdkKey, String? customDomain}) async {
    // Default to the central SaaS infrastructure URL unless overridden for testing
    final domain = customDomain ?? 'http://192.168.64.4:8082';
    _apiClient = ApiClient(domain: domain, sdkKey: sdkKey);
    _appLinks = AppLinks();

    // 1. Check for Deferred Deep Links (First Launch Only)
    await _checkDeferredDeepLink();

    // 2. Listen for Standard App Links (Direct Launch)
    _appLinks.uriLinkStream.listen((Uri uri) {
      _handleDirectLink(uri);
    });
  }

  static Future<String> getDeviceFingerprint() {
    return Fingerprinter.getDeviceFingerprint();
  }

  static Future<String?> _checkInstallReferrer() async {
    if (!Platform.isAndroid) return null;
    try {
      final referrerDetails = await AndroidPlayInstallReferrer.installReferrer;
      final referrerString = referrerDetails?.installReferrer;
      print('[GoIndiaTracker] Install Referrer string: $referrerString');
      
      if (referrerString != null && referrerString.contains('click_token=')) {
        final uri = Uri.parse('http://dummy.com?$referrerString');
        return uri.queryParameters['click_token'];
      }
    } catch (e) {
      print('[GoIndiaTracker] Failed to get Install Referrer: $e');
    }
    return null;
  }

  static Future<void> _checkDeferredDeepLink() async {
    final prefs = await SharedPreferences.getInstance();
    final isFirstLaunch = prefs.getBool('go_india_tracker_first_launch') ?? true;
    
    if (!isFirstLaunch) return;

    try {
      // 1. Try Deterministic Install Referrer (Android only)
      final sessionId = await _checkInstallReferrer();
      Map<String, dynamic>? result;

      if (sessionId != null) {
        print('[GoIndiaTracker] Resolving deep link with Referrer Session ID: $sessionId');
        result = await _apiClient.resolveDdlSession(sessionId);
      } 
      
      // 2. Fallback to Probabilistic Fingerprint
      if (result == null) {
        final fingerprint = await Fingerprinter.getDeviceFingerprint();
        print('[GoIndiaTracker] Checking DDL with fingerprint: $fingerprint');
        result = await _apiClient.resolveDdl(fingerprint, '127.0.0.1'); // In real env, backend grabs IP
      }

      if (result != null && result['enabled'] == true) {
        _deepLinkController.add(DeepLinkData(
          matchFound: true,
          shortCode: result['shortCode'],
          longUrl: result['longUrl'],
          targetDestination: result['destination'],
          params: result['params'],
        ));
      } else {
        _deepLinkController.add(DeepLinkData(matchFound: false));
      }
      
      await prefs.setBool('go_india_tracker_first_launch', false);
    } catch (e) {
      print('[GoIndiaTracker] DDL Check failed: $e');
      await prefs.setBool('go_india_tracker_first_launch', false);
    }
  }

  static Future<void> _handleDirectLink(Uri uri) async {
    final pathSegments = uri.pathSegments;
    String? shortCode;

    for (int i = 0; i < pathSegments.length; i++) {
      if ((pathSegments[i] == 'r' || pathSegments[i] == 'api' && i + 1 < pathSegments.length && pathSegments[i+1] == 'r') && i + 1 < pathSegments.length) {
        shortCode = pathSegments[i + 1];
        if (pathSegments[i] == 'api') shortCode = pathSegments[i + 2];
        break;
      }
    }

    if (shortCode != null) {
      final result = await _apiClient.resolveDirectDdl(shortCode);
      if (result != null && result['enabled'] == true) {
        _deepLinkController.add(DeepLinkData(
          matchFound: true,
          shortCode: result['shortCode'],
          longUrl: result['longUrl'],
          targetDestination: result['destination'],
          params: result['params'],
        ));
      }
    }
  }
}
