import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, HttpClient, Platform;
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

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

class AppUpdateDownloadCancelled implements Exception {
  const AppUpdateDownloadCancelled();
}

class AppUpdateService {
  static const String currentVersion = '1.22';

  static const String _githubReleasesUrl =
      'https://api.github.com/repos/jajas-hcdc/BeeWare-CAPSTONE/releases';
  static const String _hostedVersionUrl =
      'https://beeware-beaef.web.app/app-version.json';

  static const MethodChannel _nativeChannel =
      MethodChannel('com.example.beeware_app/emergency_alert');

  /// Checks for a newer Android APK release via GitHub Releases (direct `.apk` assets only)
  /// and hosted `app-version.json` (verified reachable without login).
  static Future<AppUpdateCheckResult> checkForUpdates() async {
    bool reachedAnySource = false;
    String bestVersion = currentVersion;
    String? bestDownloadUrl;
    String? bestNotes;

    // 1. Check GitHub Releases that actually have an Android .apk asset attached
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
            final directUrl = apkAsset['browser_download_url']?.toString();
            final parsedVersion = _extractVersionString(rawTag);
            if (parsedVersion != null &&
                directUrl != null &&
                directUrl.isNotEmpty &&
                isNewerVersion(parsedVersion, bestVersion)) {
              bestVersion = parsedVersion;
              bestDownloadUrl = directUrl;
              bestNotes = (item['body'] ?? '').toString().trim();
            }
          }
        }
      }
    } catch (e) {
      debugPrint('GitHub APK release check skipped: $e');
    }

    // 2. Check hosted app-version.json manifest and verify its direct APK URL is live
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
          final candidateUrl = decoded['downloadUrl']?.toString();
          if (parsedVersion != null &&
              candidateUrl != null &&
              candidateUrl.toLowerCase().endsWith('.apk') &&
              isNewerVersion(parsedVersion, bestVersion)) {
            final isReachable = await _verifyDirectApkUrl(candidateUrl);
            if (isReachable) {
              bestVersion = parsedVersion;
              bestDownloadUrl = candidateUrl;
              bestNotes = decoded['releaseNotes']?.toString().trim();
            }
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

    final hasUpdate = isNewerVersion(bestVersion, currentVersion) &&
        bestDownloadUrl != null &&
        bestDownloadUrl.isNotEmpty;
    return AppUpdateCheckResult(
      hasUpdate: hasUpdate,
      currentVersion: currentVersion,
      latestVersion: hasUpdate ? bestVersion : currentVersion,
      downloadUrl: hasUpdate ? bestDownloadUrl : null,
      releaseNotes: bestNotes,
    );
  }

  /// Verifies that [url] responds with HTTP 200/206/302 for an APK binary without requiring login.
  static Future<bool> _verifyDirectApkUrl(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.followRedirects = true;
      request.maxRedirects = 5;
      request.headers.set('User-Agent', 'BeeWare-App/$currentVersion');
      request.headers.set('Range', 'bytes=0-1');
      final response = await request.close().timeout(const Duration(seconds: 6));
      final ct = (response.headers.contentType?.mimeType ?? '').toLowerCase();
      await response.drain<void>();
      return (response.statusCode == 200 || response.statusCode == 206) &&
          !ct.contains('text/html');
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads the APK directly inside the app into temporary cache without opening
  /// any browser or GitHub login page, returning the verified local `.apk` file path.
  static Future<String> downloadApkInApp(
    String downloadUrl, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    bool Function()? isCancelled,
  }) async {
    if (kIsWeb || !Platform.isAndroid) {
      throw Exception('In-app APK installation is supported on Android only.');
    }

    final tempRoot = await getTemporaryDirectory();
    final updatesDir = Directory('${tempRoot.path}/updates');
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }

    final finalFile = File('${updatesDir.path}/BeeWare-update.apk');
    final partFile = File('${updatesDir.path}/BeeWare-update.apk.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30);

    try {
      final request = await client.getUrl(Uri.parse(downloadUrl));
      request.followRedirects = true;
      request.maxRedirects = 8;
      request.headers.set('User-Agent', 'BeeWare-App/$currentVersion');

      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('Update download failed (HTTP ${response.statusCode}).');
      }

      final ct = (response.headers.contentType?.mimeType ?? '').toLowerCase();
      if (ct.contains('text/html')) {
        throw Exception('Received a web page instead of the APK package.');
      }

      final int totalBytes = response.contentLength > 0 ? response.contentLength : 0;
      int receivedBytes = 0;
      final List<int> headerBytes = [];
      final sink = partFile.openWrite();

      try {
        await for (final chunk in response) {
          if (isCancelled != null && isCancelled()) {
            await sink.close();
            if (await partFile.exists()) await partFile.delete();
            throw const AppUpdateDownloadCancelled();
          }
          if (headerBytes.length < 2) {
            headerBytes.addAll(chunk.take(2 - headerBytes.length));
          }
          sink.add(chunk);
          receivedBytes += chunk.length;
          onProgress(receivedBytes, totalBytes);
        }
        await sink.flush();
        await sink.close();
      } catch (e) {
        try {
          await sink.close();
        } catch (_) {}
        rethrow;
      }

      // Verify APK ZIP magic header ("PK") and sane minimum size (> 1 MB)
      if (headerBytes.length < 2 || headerBytes[0] != 0x50 || headerBytes[1] != 0x4B || receivedBytes < 1024 * 1024) {
        if (await partFile.exists()) await partFile.delete();
        throw Exception('Downloaded file is not a valid Android APK package.');
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(finalFile.path);
      return finalFile.path;
    } finally {
      client.close(force: true);
    }
  }

  /// Launches Android's native app update installer on the locally downloaded [filePath].
  /// Returns `'STARTED'`, `'PERMISSION_REQUIRED'`, or throws on failure.
  static Future<String> installApk(String filePath) async {
    if (kIsWeb || !Platform.isAndroid) {
      throw Exception('APK installation is supported on Android only.');
    }
    final status = await _nativeChannel.invokeMethod<String>('installApk', <String, dynamic>{
      'filePath': filePath,
    });
    return status ?? 'STARTED';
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
