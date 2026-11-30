import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class AppUpdateCheckResult {
  final bool hasUpdate;
  final bool isError;
  final String currentVersion;
  final String latestVersion;
  final String? downloadUrl;
  final String? releaseNotes;
  final String? errorMessage;

  const AppUpdateCheckResult({
    required this.hasUpdate,
    this.isError = false,
    required this.currentVersion,
    required this.latestVersion,
    this.downloadUrl,
    this.releaseNotes,
    this.errorMessage,
  });
}

class AppUpdateService {
  static const String currentVersion = '1.17';

  static const String _githubReleasesUrl =
      'https://api.github.com/repos/jajas-hcdc/BeeWare-CAPSTONE/releases';
  static const String _hostedVersionUrl =
      'https://beeware-beaef.web.app/app-version.json';

  static const MethodChannel _nativeChannel =
      MethodChannel('com.example.beeware_app/emergency_alert');

  /// Checks for a newer Android APK release via GitHub Releases (APK assets only,
  /// ignoring ESP32 firmware releases) and hosted `app-version.json`.
  static Future<AppUpdateCheckResult> checkForUpdates() async {
    bool reachedAnySource = false;
    String bestVersion = currentVersion;
    String? bestDownloadUrl;
    String? bestNotes;

    // 1. Check GitHub Releases that contain an Android .apk asset
    try {
      final res = await http
          .get(
            Uri.parse(_githubReleasesUrl),
            headers: const {'User-Agent': 'BeeWare-App/$currentVersion'},
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        reachedAnySource = true;
        final dynamic decoded = jsonDecode(res.body);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map<String, dynamic>) continue;
            if (item['draft'] == true) continue;
            final assets = item['assets'];
            if (assets is! List) continue;
            Map<String, dynamic>? apkAsset;
            for (final asset in assets) {
              if (asset is Map<String, dynamic>) {
                final name = (asset['name'] ?? '').toString().toLowerCase();
                if (name.endsWith('.apk')) {
                  apkAsset = asset;
                  break;
                }
              }
            }
            if (apkAsset == null) continue;

            final rawTag = (item['tag_name'] ?? item['name'] ?? '').toString();
            final parsedVersion = _extractVersionString(rawTag);
            if (parsedVersion != null && isNewerVersion(parsedVersion, bestVersion)) {
              bestVersion = parsedVersion;
              bestDownloadUrl = (apkAsset['browser_download_url'] ?? item['html_url'])?.toString();
              bestNotes = (item['body'] ?? '').toString().trim();
            }
          }
        }
      }
    } catch (e) {
      debugPrint('GitHub APK release check skipped: $e');
    }

    // 2. Check hosted app-version.json manifest
    try {
      final res = await http
          .get(Uri.parse(_hostedVersionUrl))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        reachedAnySource = true;
        final dynamic decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic>) {
          final rawVer = (decoded['latestVersion'] ?? decoded['version'] ?? '').toString();
          final parsedVersion = _extractVersionString(rawVer);
          if (parsedVersion != null && isNewerVersion(parsedVersion, bestVersion)) {
            bestVersion = parsedVersion;
            bestDownloadUrl = decoded['downloadUrl']?.toString();
            bestNotes = decoded['releaseNotes']?.toString().trim();
          }
        }
      }
    } catch (e) {
      debugPrint('Hosted app-version.json check skipped: $e');
    }

    if (!reachedAnySource) {
      return const AppUpdateCheckResult(
        hasUpdate: false,
        isError: true,
        currentVersion: currentVersion,
        latestVersion: currentVersion,
        errorMessage: 'Unable to check for updates. Please check your internet connection and try again.',
      );
    }

    final hasUpdate = isNewerVersion(bestVersion, currentVersion);
    return AppUpdateCheckResult(
      hasUpdate: hasUpdate,
      currentVersion: currentVersion,
      latestVersion: bestVersion,
      downloadUrl: bestDownloadUrl,
      releaseNotes: bestNotes,
    );
  }

  /// Opens the update download URL in the device browser via Android Intent.
  static Future<bool> openDownloadUrl(String url) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final ok = await _nativeChannel.invokeMethod<bool>('openExternalUrl', <String, dynamic>{
        'url': url,
      });
      return ok ?? false;
    } catch (e) {
      debugPrint('Error opening update URL: $e');
      return false;
    }
  }

  static String? _extractVersionString(String raw) {
    final match = RegExp(r'(\d+(?:\.\d+)+)').firstMatch(raw);
    return match?.group(1);
  }

  static bool isNewerVersion(String candidate, String current) {
    final candParts = candidate.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final currParts = current.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final maxLen = candParts.length > currParts.length ? candParts.length : currParts.length;
    for (int i = 0; i < maxLen; i++) {
      final c = i < candParts.length ? candParts[i] : 0;
      final cur = i < currParts.length ? currParts[i] : 0;
      if (c > cur) return true;
      if (c < cur) return false;
    }
    return false;
  }
}
