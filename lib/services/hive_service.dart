import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/audio_recording_model.dart';
import '../models/hive_data.dart';
import 'auth_service.dart';
import 'connectivity_service.dart';
import 'audio_service.dart';

class HiveService extends ChangeNotifier {
  static final HiveService _instance = HiveService._internal();

  factory HiveService() => _instance;

  HiveService._internal() {
    _hives = [];
    _loadFromCache();
    _listenToAuthChanges();
  }

  List<HiveData> _hives = [];
  final Map<String, HiveData> _unpairedNodes = {};
  final Map<String, ({int epoch, String conditionLabel, int confidence, int frequencyHz, String? recordedTime, String explanation})> _latestModelPredictions = {};
  final Set<String> _initialAudioSyncDone = {};
  StreamSubscription<QuerySnapshot>? _hivesSubscription;
  StreamSubscription? _authSubscription;
  Timer? _debounceTimer;
  bool _isRefreshing = false;

  List<HiveData> get hives => List.unmodifiable(_hives);
  List<HiveData> get unpairedNodes => List.unmodifiable(_unpairedNodes.values.toList());

  /// Call before a batch refresh to suppress intermediate UI rebuilds.
  void beginBatchRefresh() {
    _isRefreshing = true;
  }

  /// Call after a batch refresh to emit a single consolidated UI update.
  void endBatchRefresh() {
    _isRefreshing = false;
    _debounceTimer?.cancel();
    notifyListeners();
  }

  void _debouncedNotify() {
    if (_isRefreshing) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      notifyListeners();
    });
  }

  Future<void> _saveToCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonList = _hives.map((h) => h.toJson()).toList();
      final encoded = jsonEncode(jsonList);
      await prefs.setString('beeware_cached_shared_apiary_hives', encoded);
      await prefs.setString('beeware_cached_hives_latest', encoded);
    } catch (e) {
      debugPrint('Error saving hives to cache: $e');
    }
  }

  /// Hard start timestamp for when IoT monitoring began (August 1, 2026 00:00:00 GMT+8)
  static final int kIotStartCutoffMs =
      DateTime.utc(2026, 8, 1).subtract(const Duration(hours: 8)).millisecondsSinceEpoch;

  static bool isBeforeIotStartDate(DateTime phtDt) {
    return phtDt.isBefore(DateTime(2026, 8, 1));
  }

  /// Strips only invalid undated or pre-August 1, 2026 placeholder entries from a HiveData's history arrays.
  static HiveData _sanitizeHiveHistory(HiveData hive) {
    if (hive.historyDates.isEmpty &&
        hive.temperatureHistory.isEmpty &&
        hive.humidityHistory.isEmpty &&
        hive.acousticHistory.isEmpty) {
      return hive.conditionTimeline.isEmpty ? hive : hive.copyWith(conditionTimeline: const []);
    }

    final minLen = [
      hive.historyDates.length,
      hive.temperatureHistory.length,
      hive.humidityHistory.length,
      hive.acousticHistory.length,
    ].reduce(min);

    final cleanDates = <String>[];
    final cleanTemps = <double>[];
    final cleanHums = <double>[];
    final cleanAcoustics = <double>[];

    for (int i = 0; i < minLen; i++) {
      final d = hive.historyDates[i].trim();
      if (!d.contains(',') || (!d.contains('AM') && !d.contains('PM'))) {
        continue;
      }
      final dt = parseHistoryLabelToDateTime(d);
      if (dt == null || isBeforeIotStartDate(dt)) {
        continue;
      }
      if (!cleanDates.contains(d)) {
        cleanDates.add(d);
        cleanTemps.add(hive.temperatureHistory[i]);
        cleanHums.add(hive.humidityHistory[i]);
        cleanAcoustics.add(hive.acousticHistory[i]);
      }
    }

    return hive.copyWith(
      historyDates: cleanDates,
      temperatureHistory: cleanTemps,
      humidityHistory: cleanHums,
      acousticHistory: cleanAcoustics,
      conditionTimeline: const [],
    );
  }

  Future<void> _loadFromCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw = prefs.getString('beeware_cached_shared_apiary_hives');
      raw ??= prefs.getString('beeware_cached_hives_latest');

      if (raw != null && raw.isNotEmpty) {
        final List<dynamic> decoded = jsonDecode(raw);
        final cached = decoded
            .map((item) => _sanitizeHiveHistory(HiveData.fromJson(Map<String, dynamic>.from(item as Map))))
            .toList();
        _hives = cached;
        notifyListeners();
        return;
      }
    } catch (e) {
      debugPrint('Error loading cached hives: $e');
    }
  }

  void _listenToAuthChanges() {
    try {
      // Connect to Firestore stream immediately on app startup
      _initFirestoreStream();

      _authSubscription = AuthService().authStateChanges().listen((user) {
        // Ensure stream is active and refresh from cloud
        _initFirestoreStream();
        refreshFromCloud();
      });
    } catch (e) {
      debugPrint('Auth listener init skipped: $e');
    }
  }

  List<HiveData> _mergeFirestoreDocs(List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final existingMap = {
      for (var h in _hives) h.id: h,
      for (var h in _hives) h.deviceId: h,
      for (var h in _hives) h.deviceId.trim().toUpperCase(): h,
    };
    final parsed = docs.map((doc) {
      final cloudHive = _sanitizeHiveHistory(HiveData.fromFirestore(doc.id, doc.data()));
      final existing = existingMap[cloudHive.id] ??
          existingMap[cloudHive.deviceId] ??
          existingMap[cloudHive.deviceId.trim().toUpperCase()];
      final int existingEpoch = existing?.lastAudioCreatedAt ?? 0;
      final int cloudEpoch = cloudHive.lastAudioCreatedAt ?? 0;
      final bool existingHasTelemetry = existing != null &&
          (existingEpoch >= cloudEpoch &&
              (existing.temperature != '--' || existingEpoch > 0));

      if (existingHasTelemetry) {
        return _sanitizeHiveHistory(cloudHive.copyWith(
          acoustic: existing.acoustic,
          acousticStatus: existing.acousticStatus,
          temperature: existing.temperature,
          humidity: existing.humidity,
          batteryLevel: existing.batteryLevel,
          wifiStatus: existing.wifiStatus,
          signalBars: existing.signalBars,
          updated: existing.updated,
          conditionLabel: existing.conditionLabel,
          healthScore: existing.healthScore,
          confidence: existing.confidence,
          explanation: existing.explanation,
          isAlert: existing.isAlert,
          alertSeverity: existing.alertSeverity,
          alertLabel: existing.alertLabel,
          alertMessage: existing.alertMessage,
          queenPresentDetected: existing.queenPresentDetected,
          queenAbsentDetected: existing.queenAbsentDetected,
          queenAcceptedDetected: existing.queenAcceptedDetected,
          queenRejectedDetected: existing.queenRejectedDetected,
          temperatureHistory: existing.temperatureHistory.isNotEmpty
              ? existing.temperatureHistory
              : cloudHive.temperatureHistory,
          humidityHistory: existing.humidityHistory.isNotEmpty
              ? existing.humidityHistory
              : cloudHive.humidityHistory,
          acousticHistory: existing.acousticHistory.isNotEmpty
              ? existing.acousticHistory
              : cloudHive.acousticHistory,
          historyDates: existing.historyDates.isNotEmpty
              ? existing.historyDates
              : cloudHive.historyDates,
          lastAudioRecordedTime: existing.lastAudioRecordedTime ?? cloudHive.lastAudioRecordedTime,
          lastAudioTrigger: existing.lastAudioTrigger ?? cloudHive.lastAudioTrigger,
          lastAudioCreatedAt: existing.lastAudioCreatedAt ?? cloudHive.lastAudioCreatedAt,
          qrCodeUrl: cloudHive.qrCodeUrl ?? existing.qrCodeUrl,
        ));
      }
      return cloudHive;
    }).toList();

    // Deduplicate by deviceId so multiple docs for the same device (e.g. manual add + cloud sync) merge into one
    final Map<String, HiveData> deduplicated = {};
    for (final h in parsed) {
      final key = h.deviceId.trim().isNotEmpty
          ? h.deviceId.trim().toUpperCase()
          : h.id.trim();
      if (!deduplicated.containsKey(key)) {
        deduplicated[key] = h;
      } else {
        final current = deduplicated[key]!;
        final preferH = (current.name.isEmpty || current.name.toUpperCase() == current.deviceId.toUpperCase()) &&
            h.name.isNotEmpty &&
            h.name.toUpperCase() != h.deviceId.toUpperCase();
        final int hEpoch = h.lastAudioCreatedAt ?? 0;
        final int curEpoch = current.lastAudioCreatedAt ?? 0;
        final bool hHasRealTelemetry = h.temperature != '--' && !h.acoustic.startsWith('0');
        final bool curHasRealTelemetry = current.temperature != '--' && !current.acoustic.startsWith('0');
        final HiveData newerTelemetry = (hEpoch > curEpoch || (hEpoch == curEpoch && hHasRealTelemetry && !curHasRealTelemetry))
            ? h
            : current;
        if (preferH) {
          deduplicated[key] = h.copyWith(
            conditionLabel: newerTelemetry.conditionLabel,
            healthScore: newerTelemetry.healthScore,
            confidence: newerTelemetry.confidence,
            explanation: newerTelemetry.explanation,
            queenPresentDetected: newerTelemetry.queenPresentDetected,
            queenAbsentDetected: newerTelemetry.queenAbsentDetected,
            queenAcceptedDetected: newerTelemetry.queenAcceptedDetected,
            queenRejectedDetected: newerTelemetry.queenRejectedDetected,
            wifiStatus: newerTelemetry.wifiStatus,
            signalBars: newerTelemetry.signalBars,
            updated: newerTelemetry.updated,
            batteryLevel: newerTelemetry.batteryLevel,
            temperature: newerTelemetry.temperature != '--' ? newerTelemetry.temperature : current.temperature,
            humidity: newerTelemetry.humidity != '--' ? newerTelemetry.humidity : current.humidity,
            acoustic: newerTelemetry.acoustic,
            acousticStatus: newerTelemetry.acousticStatus,
            isAlert: newerTelemetry.isAlert,
            alertSeverity: newerTelemetry.alertSeverity,
            alertLabel: newerTelemetry.alertLabel,
            alertMessage: newerTelemetry.alertMessage,
            lastAudioCreatedAt: newerTelemetry.lastAudioCreatedAt ?? current.lastAudioCreatedAt,
            qrCodeUrl: h.qrCodeUrl ?? current.qrCodeUrl,
          );
        } else {
          deduplicated[key] = current.copyWith(
            conditionLabel: newerTelemetry.conditionLabel,
            healthScore: newerTelemetry.healthScore,
            confidence: newerTelemetry.confidence,
            explanation: newerTelemetry.explanation,
            queenPresentDetected: newerTelemetry.queenPresentDetected,
            queenAbsentDetected: newerTelemetry.queenAbsentDetected,
            queenAcceptedDetected: newerTelemetry.queenAcceptedDetected,
            queenRejectedDetected: newerTelemetry.queenRejectedDetected,
            wifiStatus: newerTelemetry.wifiStatus,
            signalBars: newerTelemetry.signalBars,
            updated: newerTelemetry.updated,
            batteryLevel: newerTelemetry.batteryLevel,
            temperature: newerTelemetry.temperature != '--' ? newerTelemetry.temperature : h.temperature,
            humidity: newerTelemetry.humidity != '--' ? newerTelemetry.humidity : h.humidity,
            acoustic: newerTelemetry.acoustic,
            acousticStatus: newerTelemetry.acousticStatus,
            isAlert: newerTelemetry.isAlert,
            alertSeverity: newerTelemetry.alertSeverity,
            alertLabel: newerTelemetry.alertLabel,
            alertMessage: newerTelemetry.alertMessage,
            lastAudioCreatedAt: newerTelemetry.lastAudioCreatedAt ?? h.lastAudioCreatedAt,
            audioFilePath: current.audioFilePath ?? h.audioFilePath,
            qrCodeUrl: current.qrCodeUrl ?? h.qrCodeUrl,
          );
        }
      }
    }
    return deduplicated.values.toList();
  }

  void _initFirestoreStream() {
    _hivesSubscription?.cancel();
    try {
      _hivesSubscription = FirebaseFirestore.instance
          .collection('hives')
          .snapshots()
          .listen((snapshot) {
        if (snapshot.docs.isNotEmpty) {
          _hives = _mergeFirestoreDocs(snapshot.docs);
        } else {
          // If Firestore collection is empty, keep it empty for clean public use
          _hives = [];
        }

        _saveToCache();
        ConnectivityService().recordSyncEvent();
        _debouncedNotify();
      }, onError: (e) {
        debugPrint('Firestore shared hives stream error: $e');
      });
    } catch (e) {
      debugPrint('Firestore stream init skipped: $e');
    }
  }

  /// Manually trigger a fresh cloud fetch (e.g. pull to refresh or reconnection)
  Future<void> refreshFromCloud({bool notify = true}) async {
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('hives')
          .get()
          .timeout(const Duration(seconds: 6));

      if (snapshot.docs.isNotEmpty) {
        _hives = _mergeFirestoreDocs(snapshot.docs);

        _saveToCache();
        ConnectivityService().recordSyncEvent();
        if (notify) notifyListeners();
      } else {
        _hives = [];
        _saveToCache();
        ConnectivityService().recordSyncEvent();
        if (notify) notifyListeners();
      }
    } catch (e) {
      debugPrint('Cloud refresh skipped or offline: $e');
    }
  }

  void addHive(HiveData hive) {
    // Remove from discovered unpaired nodes if present
    _unpairedNodes.remove(hive.deviceId.trim().toUpperCase());
    _unpairedNodes.remove(hive.id.trim().toUpperCase());

    // Add or replace locally for instant responsive UI
    final existingIdx = _hives.indexWhere((h) =>
        h.id == hive.id ||
        (h.deviceId.trim().isNotEmpty &&
            h.deviceId.trim().toUpperCase() == hive.deviceId.trim().toUpperCase()));
    if (existingIdx != -1) {
      _hives[existingIdx] = hive;
    } else {
      _hives.add(hive);
    }
    _saveToCache();
    notifyListeners();

    // Push to shared Firestore collection so all users receive it in real-time
    try {
      FirebaseFirestore.instance.collection('hives').doc(hive.id).set({
        ...hive.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)).catchError((e) {
        debugPrint('Firestore add shared hive error: $e');
      });
    } catch (e) {
      debugPrint('Firestore add shared hive skipped: $e');
    }
  }

  /// Pairs an active discovered node from the detection phase and adds it to the user's hives
  void pairDiscoveredNode(
    HiveData node, {
    String? customName,
    String? customLocation,
    String? customNotes,
  }) {
    final devId = node.deviceId.trim().toUpperCase();
    _unpairedNodes.remove(devId);

    final hiveToAdd = node.copyWith(
      name: (customName != null && customName.trim().isNotEmpty) ? customName.trim() : node.name,
      location: (customLocation != null && customLocation.trim().isNotEmpty)
          ? customLocation.trim()
          : node.location,
      notes: (customNotes != null && customNotes.trim().isNotEmpty) ? customNotes.trim() : node.notes,
    );

    addHive(hiveToAdd);
  }

  /// Dismisses a discovered node from the detection list without pairing
  void dismissDiscoveredNode(String deviceId) {
    _unpairedNodes.remove(deviceId.trim().toUpperCase());
    notifyListeners();
  }

  /// Clears all currently detected unpaired nodes
  void clearDiscoveredNodes() {
    _unpairedNodes.clear();
    notifyListeners();
  }

  void updateHive(HiveData hive) {
    final index = _hives.indexWhere((h) => h.id == hive.id);
    if (index != -1) {
      _hives[index] = hive;
      _saveToCache();
      notifyListeners();
    }

    // Push update to shared Firestore collection
    try {
      FirebaseFirestore.instance.collection('hives').doc(hive.id).set({
        ...hive.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)).catchError((e) {
        debugPrint('Firestore update shared hive error: $e');
      });
    } catch (e) {
      debugPrint('Firestore update shared hive skipped: $e');
    }
  }

  Future<void> deleteHive(String id) async {
    final hive = getHiveById(id);
    final String devId = hive?.deviceId.trim() ?? '';

    _hives.removeWhere((h) =>
        h.id == id ||
        (devId.isNotEmpty && h.deviceId.trim().toUpperCase() == devId.toUpperCase()));
    if (devId.isNotEmpty) {
      _unpairedNodes.remove(devId.toUpperCase());
    }
    _saveToCache();
    notifyListeners();

    // Delete from shared Firestore collection so it reflects to all users and website immediately
    try {
      final col = FirebaseFirestore.instance.collection('hives');
      // 1. Delete by document ID
      await col.doc(id).delete().catchError((e) {
        debugPrint('Firestore delete shared hive error: $e');
      });

      // 2. Also delete any other Firestore docs associated with this deviceId
      if (devId.isNotEmpty) {
        final querySnap = await col.where('deviceId', isEqualTo: devId).get();
        for (final doc in querySnap.docs) {
          await doc.reference.delete().catchError((_) {});
        }
        final querySnapUpper = await col.where('deviceId', isEqualTo: devId.toUpperCase()).get();
        for (final doc in querySnapUpper.docs) {
          await doc.reference.delete().catchError((_) {});
        }
        await col.doc(devId).delete().catchError((_) {});
        await col.doc(devId.toUpperCase()).delete().catchError((_) {});
        final canonicalId = 'hive_${devId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_').toLowerCase()}';
        await col.doc(canonicalId).delete().catchError((_) {});
      }
    } catch (e) {
      debugPrint('Firestore delete shared hive skipped: $e');
    }
  }

  HiveData? getHiveById(String id) {
    try {
      return _hives.firstWhere((h) => h.id == id);
    } catch (_) {
      return null;
    }
  }

  HiveData? getHiveByDeviceId(String deviceId) {
    try {
      final clean = deviceId.trim().toUpperCase();
      return _hives.firstWhere((h) => h.deviceId.trim().toUpperCase() == clean);
    } catch (_) {
      return null;
    }
  }

  /// Returns true ONLY if [deviceOrHiveId] belongs to an ESP32 node that is
  /// actively powered on and has transmitted telemetry within the last 22 minutes.
  bool isDeviceActivelyOnline(String? deviceOrHiveId) {
    if (deviceOrHiveId == null || deviceOrHiveId.trim().isEmpty) return false;
    final clean = deviceOrHiveId.trim().toUpperCase();

    // 1. Check active discovered nodes (already verified <= 22 min freshness)
    if (_unpairedNodes.containsKey(clean)) {
      final node = _unpairedNodes[clean]!;
      if (node.wifiStatus.toLowerCase() != 'offline') {
        return true;
      }
    }

    // 2. Check paired hives
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final h in _hives) {
      final matchId = h.id.trim().toUpperCase() == clean ||
          h.deviceId.trim().toUpperCase() == clean ||
          h.name.trim().toUpperCase() == clean;
      if (matchId) {
        if (h.wifiStatus.toLowerCase() == 'offline' ||
            h.updated.toLowerCase() == 'offline' ||
            h.updated.contains('min ago') ||
            h.updated.contains('hr ago') ||
            h.updated.contains('days ago')) {
          return false;
        }
        final lastEpoch = h.lastAudioCreatedAt ?? 0;
        if (lastEpoch > 1700000000000) {
          final ageMs = nowMs - lastEpoch;
          return ageMs >= -60000 && ageMs <= 22 * 60 * 1000;
        }
        return false;
      }
    }

    return false;
  }

  /// Returns true if any ESP32 node is currently online and transmitting.
  bool get hasAnyActiveDevice {
    if (_unpairedNodes.values.any((n) => n.wifiStatus.toLowerCase() != 'offline')) {
      return true;
    }
    for (final h in _hives) {
      if (isDeviceActivelyOnline(h.deviceId)) return true;
    }
    return false;
  }

  /// Converts a Unix epoch (ms or sec) to GMT+8 (Philippine Time, matching the ESP32 NTP clock)
  /// regardless of the phone or emulator's local OS timezone setting.
  static DateTime epochToHiveDateTime(int epochMs) {
    int ms = epochMs;
    if (ms > 0 && ms < 1700000000000 && ms >= 1700000000) {
      ms *= 1000;
    }
    final pht = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).add(const Duration(hours: 8));
    return DateTime(pht.year, pht.month, pht.day, pht.hour, pht.minute, pht.second);
  }

  /// Converts a GMT+8 wall-clock DateTime back into an exact Unix epoch (ms).
  static int hiveDateTimeToEpoch(DateTime phtDt) {
    return DateTime.utc(phtDt.year, phtDt.month, phtDt.day, phtDt.hour, phtDt.minute, phtDt.second)
        .subtract(const Duration(hours: 8))
        .millisecondsSinceEpoch;
  }

  /// Parses a formatted time ("01:43:04 AM" or "Oct 11, 04:23 PM") and optional date ("Oct 03, 2026") into Unix epoch ms (GMT+8)
  static int _parseTimeAndDateToEpoch(String? recTime, String? recDate) {
    if (recTime == null || recTime.isEmpty || recTime == 'Just now' || recTime == 'null' || recTime == 'Now') {
      return 0;
    }
    try {
      const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
      final nowPht = epochToHiveDateTime(DateTime.now().millisecondsSinceEpoch);
      int year = nowPht.year;
      int month = nowPht.month;
      int day = nowPht.day;
      bool hasExplicitDate = false;

      String timePortion = recTime.trim();
      if (timePortion.contains(',')) {
        final commaParts = timePortion.split(',');
        final potentialDate = commaParts.first.trim();
        final dp = potentialDate.split(RegExp(r'\s+'));
        if (dp.length >= 2 && dp[0].length >= 3) {
          final mIdx = months.indexOf(dp[0].toLowerCase().substring(0, 3));
          if (mIdx != -1) {
            month = mIdx + 1;
            day = int.tryParse(dp[1]) ?? day;
            if (dp.length >= 3) year = int.tryParse(dp[2]) ?? year;
            hasExplicitDate = true;
            timePortion = commaParts.sublist(1).join(',').trim();
          }
        }
      }

      if (recDate != null && recDate.isNotEmpty && recDate != 'null') {
        final cleanDate = recDate.replaceAll(',', '').trim();
        final dateParts = cleanDate.split(RegExp(r'\s+'));
        if (dateParts.length >= 2 && dateParts[0].length >= 3) {
          final mIdx = months.indexOf(dateParts[0].toLowerCase().substring(0, 3));
          if (mIdx != -1) {
            month = mIdx + 1;
            day = int.tryParse(dateParts[1]) ?? day;
            if (dateParts.length >= 3) {
              year = int.tryParse(dateParts[2]) ?? year;
            }
            hasExplicitDate = true;
          }
        }
      }

      final cleanTime = timePortion.trim();
      final timeParts = cleanTime.split(RegExp(r'\s+'));
      final hms = timeParts[0].split(':');
      if (hms.length >= 2) {
        int hour = int.tryParse(hms[0]) ?? 0;
        final int minute = int.tryParse(hms[1]) ?? 0;
        final int second = hms.length >= 3 ? (int.tryParse(hms[2]) ?? 0) : 0;
        if (timeParts.length >= 2) {
          final period = timeParts[1].toUpperCase();
          if (period == 'PM' && hour < 12) hour += 12;
          if (period == 'AM' && hour == 12) hour = 0;
        }
        var parsedUtcPlus8 = DateTime.utc(year, month, day, hour, minute, second);
        final nowUtcPlus8 = DateTime.fromMillisecondsSinceEpoch(
          DateTime.now().millisecondsSinceEpoch,
          isUtc: true,
        ).add(const Duration(hours: 8));
        // If no date was provided and the parsed time is in the future by > 5 minutes, it was from yesterday
        if (!hasExplicitDate && parsedUtcPlus8.difference(nowUtcPlus8).inMinutes > 5) {
          parsedUtcPlus8 = parsedUtcPlus8.subtract(const Duration(days: 1));
        }
        return parsedUtcPlus8.subtract(const Duration(hours: 8)).millisecondsSinceEpoch;
      }
    } catch (_) {}
    return 0;
  }

  /// Formats an epoch (ms) or fallback timestamp into "MMM dd, hh:mm a" in GMT+8 (e.g., "Oct 11, 04:23 PM")
  static String formatEpochToHistoryLabel(int epochMs, {String? fallbackTs, String? fallbackDate}) {
    const monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    int resolvedMs = epochMs;
    if (resolvedMs > 0 && resolvedMs < 1700000000000 && resolvedMs >= 1700000000) {
      resolvedMs *= 1000;
    }
    if (resolvedMs <= 1700000000000 && fallbackTs != null && fallbackTs.isNotEmpty) {
      resolvedMs = _parseTimeAndDateToEpoch(fallbackTs, fallbackDate);
    }
    if (resolvedMs > 1700000000000) {
      final dt = epochToHiveDateTime(resolvedMs);
      final mon = monthNames[dt.month - 1];
      final day = dt.day.toString().padLeft(2, '0');
      final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
      final hrStr = hour12.toString().padLeft(2, '0');
      final minStr = dt.minute.toString().padLeft(2, '0');
      final ampm = dt.hour >= 12 ? 'PM' : 'AM';
      return '$mon $day, $hrStr:$minStr $ampm';
    }
    if (fallbackTs != null && fallbackTs.trim().isNotEmpty && fallbackTs != 'Now') {
      return fallbackTs.trim();
    }
    final now = epochToHiveDateTime(DateTime.now().millisecondsSinceEpoch);
    final mon = monthNames[now.month - 1];
    final day = now.day.toString().padLeft(2, '0');
    final hour12 = now.hour % 12 == 0 ? 12 : now.hour % 12;
    final hrStr = hour12.toString().padLeft(2, '0');
    final minStr = now.minute.toString().padLeft(2, '0');
    final ampm = now.hour >= 12 ? 'PM' : 'AM';
    return '$mon $day, $hrStr:$minStr $ampm';
  }

  /// Parses a history label ("Oct 11, 04:23 PM" or "04:23 PM") into GMT+8 DateTime for timeframe filtering
  static DateTime? parseHistoryLabelToDateTime(String label) {
    final epoch = _parseTimeAndDateToEpoch(label, null);
    if (epoch > 1700000000000) {
      return epochToHiveDateTime(epoch);
    }
    return null;
  }

  /// Updates local hive instances with fresh SQLite telemetry data from FastAPI backend
  void updateFromBackendTelemetry(List<Map<String, dynamic>> records) {
    if (records.isEmpty) {
      if (_unpairedNodes.isNotEmpty) {
        _unpairedNodes.clear();
      }
      _debouncedNotify();
      return;
    }

    // Group records by deviceId
    final Map<String, List<Map<String, dynamic>>> grouped = {};
    for (final r in records) {
      final devId = (r['device_id'] ?? r['deviceId'] ?? 'BW-001-ALPHA').toString();
      grouped.putIfAbsent(devId, () => []).add(r);
    }

    bool hasChanged = false;

    // Remove any previously discovered unpaired nodes that are no longer present in cloud telemetry
    final activeKeys = grouped.keys.map((k) => k.trim().toUpperCase()).toSet();
    final staleKeys = _unpairedNodes.keys.where((k) => !activeKeys.contains(k)).toList();
    for (final k in staleKeys) {
      _unpairedNodes.remove(k);
      hasChanged = true;
    }

    double parseNumToDouble(dynamic val, double fallback) {
      if (val == null) return fallback;
      if (val is num) return val.toDouble();
      return double.tryParse(val.toString()) ?? fallback;
    }

    int parseNumToInt(dynamic val, int fallback) {
      if (val == null) return fallback;
      if (val is num) return val.toInt();
      return int.tryParse(val.toString()) ?? fallback;
    }

    int resolveRecordEpoch(Map<String, dynamic> r) {
      final raw = parseNumToInt(
        r['epoch'] ?? r['last_audio_epoch'] ?? r['created_at'] ?? r['last_audio_created_at'],
        0,
      );
      if (raw > 1700000000000) return raw;
      if (raw >= 1700000000 && raw <= 4000000000) return raw * 1000;
      final tsCandidate = (r['timestamp'] ?? r['last_audio_recorded_time'] ?? r['lastAudioRecordedTime'])?.toString();
      final dateCandidate = (r['recorded_date'] ?? r['recordedDate'])?.toString();
      return _parseTimeAndDateToEpoch(tsCandidate, dateCandidate);
    }

    grouped.forEach((deviceId, devRecords) {
      if (devRecords.isEmpty) return;
      final latest = devRecords.first;
      final temp = parseNumToDouble(latest['temperature'], 0.0);
      final hum = parseNumToDouble(latest['humidity'], 0.0);
      final powerSource = (latest['power_source'] ?? latest['battery_status'] ?? latest['powerSource'])?.toString();
      final batt = parseNumToInt(latest['battery_level'], 100);
      final bool isPluggedIn = powerSource?.toLowerCase().contains('plug') == true ||
          powerSource?.toLowerCase().contains('outlet') == true ||
          powerSource?.toLowerCase().contains('ac') == true ||
          batt == 100 ||
          batt == 0;
      final String batteryStr = isPluggedIn ? 'Plugged In' : '$batt%';
      final rssi = parseNumToInt(latest['wifi_rssi'], -65);
      final audioPath = latest['audio_file_path'] as String?;
      final qrUrl = (latest['qr_code_url'] ?? latest['qr_url'] ?? latest['qrCodeUrl']) as String?;

      int signalBars = 4;
      if (rssi >= -60) {
        signalBars = 4;
      } else if (rssi >= -70) {
        signalBars = 3;
      } else if (rssi >= -80) {
        signalBars = 2;
      } else {
        signalBars = 1;
      }

      // Extract real-time temperature, humidity, dates & acoustic history from backend records
      // Filter out raw uninitialized sensor records where temp & hum are 0.0 if valid records exist
      final validSensorRecords = devRecords.where((r) {
        final t = parseNumToDouble(r['temperature'], 0.0);
        final h = parseNumToDouble(r['humidity'], 0.0);
        return t > 0.0 || h > 0.0;
      }).toList();
      final rawRecordsToProcess = List<Map<String, dynamic>>.from(
        validSensorRecords.isNotEmpty ? validSensorRecords : devRecords,
      );

      // Sort chronologically from oldest to newest by resolved epoch
      rawRecordsToProcess.sort((a, b) => resolveRecordEpoch(a).compareTo(resolveRecordEpoch(b)));

      // Deduplicate records that share the same formatted minute timestamp ("MMM dd, hh:mm a")
      final Map<String, Map<String, dynamic>> dedupedByMinute = {};
      for (final r in rawRecordsToProcess) {
        final ep = resolveRecordEpoch(r);
        if (ep > 1700000000000 && ep < kIotStartCutoffMs) {
          continue;
        }
        final ts = (r['timestamp'] ?? r['last_audio_recorded_time'] ?? r['created_at'])?.toString();
        final dtStr = (r['recorded_date'] ?? r['recordedDate'])?.toString();
        if ((ts == 'Now' || ts == 'Just now') && ep == 0 && rawRecordsToProcess.length > 1) {
          continue;
        }
        final label = formatEpochToHistoryLabel(ep, fallbackTs: ts, fallbackDate: dtStr);
        dedupedByMinute[label] = r;
      }

      final dedupedEntries = dedupedByMinute.entries.toList();
      final recentEntries = dedupedEntries.length > 500
          ? dedupedEntries.sublist(dedupedEntries.length - 500)
          : dedupedEntries;

      final cleanDevId = deviceId.trim().toUpperCase();
      final cachedClips = AudioService().getCachedRecordings(deviceId);
      final bool isHistoryCleared = latest['_historyCleared'] == true;

      // Find existing hive to get current history for merging
      final existingIdx = _hives.indexWhere((h) =>
          h.deviceId.trim().toUpperCase() == cleanDevId ||
          h.id.trim().toUpperCase() == cleanDevId ||
          (h.name.trim().isNotEmpty && h.name.trim().toUpperCase() == cleanDevId));

      final Map<String, ({int sortEpoch, double t, double h, double a})> combinedPoints = {};

      // Retain valid dated history entries ("MMM dd, hh:mm a") from Oct 9, 2026 onward so multi-day
      // 24/7 readings persist even after rotating out of the ESP32's 20-slot RTDB ring buffer
      if (existingIdx != -1 && !isHistoryCleared) {
        final existing = _hives[existingIdx];
        final minExistingLen = [
          existing.historyDates.length,
          existing.temperatureHistory.length,
          existing.humidityHistory.length,
          existing.acousticHistory.length,
        ].reduce(min);

        for (int i = 0; i < minExistingLen; i++) {
          final d = existing.historyDates[i];
          if (d.contains(',') && (d.contains('AM') || d.contains('PM'))) {
            final parsedDt = parseHistoryLabelToDateTime(d);
            final ep = parsedDt != null ? hiveDateTimeToEpoch(parsedDt) : 0;
            if (ep >= kIotStartCutoffMs) {
              combinedPoints[d] = (
                sortEpoch: ep,
                t: existing.temperatureHistory[i],
                h: existing.humidityHistory[i],
                a: existing.acousticHistory[i],
              );
            }
          }
        }
      }

      for (final entry in recentEntries) {
        final dateLabel = entry.key;
        final r = entry.value;
        final tVal = parseNumToDouble(r['temperature'], 0.0);
        final hVal = parseNumToDouble(r['humidity'], 0.0);
        double freqVal = parseNumToDouble(r['frequency'] ?? r['frequency_hz'], 0.0);
        if (freqVal <= 0) {
          final peak = parseNumToDouble(r['peak_audio'], 0.0);
          if (peak > 60) {
            freqVal = (peak / 6500.0).round().clamp(12, 88).toDouble();
          }
        }
        final ep = resolveRecordEpoch(r);
        final parsedDt = ep <= 0 ? parseHistoryLabelToDateTime(dateLabel) : null;
        final resolvedEp = ep > 0 ? ep : (parsedDt != null ? hiveDateTimeToEpoch(parsedDt) : 0);
        if (resolvedEp > 1700000000000 && resolvedEp < kIotStartCutoffMs) continue;
        combinedPoints[dateLabel] = (sortEpoch: resolvedEp, t: tVal, h: hVal, a: freqVal);
      }

      if (cachedClips.isNotEmpty) {
        for (final clip in cachedClips.reversed) {
          final clipLabel = formatEpochToHistoryLabel(
            clip.createdAt,
            fallbackTs: clip.formattedRecordedTime,
            fallbackDate: clip.formattedRecordedDate,
          );
          int ep = clip.createdAt;
          if (ep > 0 && ep < 1700000000000 && ep >= 1700000000) ep *= 1000;
          final parsedDt = ep <= 1700000000000 ? parseHistoryLabelToDateTime(clipLabel) : null;
          final resolvedEp = ep > 1700000000000
              ? ep
              : (parsedDt != null ? hiveDateTimeToEpoch(parsedDt) : 0);
          if (resolvedEp > 1700000000000 && resolvedEp < kIotStartCutoffMs) continue;
          combinedPoints[clipLabel] = (
            sortEpoch: resolvedEp,
            t: clip.temperature,
            h: clip.humidity,
            a: clip.frequency.toDouble(),
          );
        }
      }

      final sortedCombined = combinedPoints.entries.toList()
        ..sort((a, b) => a.value.sortEpoch.compareTo(b.value.sortEpoch));

      const int maxHistoryPoints = 500;
      final cappedCombined = sortedCombined.length > maxHistoryPoints
          ? sortedCombined.sublist(sortedCombined.length - maxHistoryPoints)
          : sortedCombined;

      final List<String> datesHist = <String>[];
      final List<double> tempHist = <double>[];
      final List<double> humHist = <double>[];
      final List<double> acousticHist = <double>[];

      for (final entry in cappedCombined) {
        datesHist.add(entry.key);
        tempHist.add(entry.value.t);
        humHist.add(entry.value.h);
        acousticHist.add(entry.value.a);
      }

      // Extract acoustic frequency (Hz)
      final rawFreq = latest['frequency'] ?? latest['frequency_hz'];
      int freqHz = 0;
      if (rawFreq is num) {
        freqHz = rawFreq.toInt();
      } else if (rawFreq is String) {
        freqHz = int.tryParse(rawFreq.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      }
      final cachedPred = _latestModelPredictions[cleanDevId];
      final rawLastAudioRecTime = (latest['last_audio_recorded_time'] ?? latest['lastAudioRecordedTime'])?.toString();
      final int rawEpoch = parseNumToInt(
        latest['last_audio_epoch'] ??
        latest['epoch'] ??
        latest['created_at'] ??
        latest['last_audio_created_at'],
        0,
      );
      final bool hasVerifiedClipForTelemetry = cachedPred != null &&
          cachedPred.frequencyHz >= 80 &&
          ((rawEpoch > 1700000000000 && (rawEpoch - cachedPred.epoch).abs() <= 10 * 60 * 1000) ||
              (rawLastAudioRecTime != null &&
                  rawLastAudioRecTime.isNotEmpty &&
                  rawLastAudioRecTime == cachedPred.recordedTime));
      if (freqHz > 0 && (freqHz >= 80 || hasVerifiedClipForTelemetry) && cachedPred != null && cachedPred.frequencyHz >= 80) {
        // Prefer the verified TFLite/FFT audio clip frequency over unverified ESP32 zero-crossing readings
        freqHz = cachedPred.frequencyHz;
      } else if (freqHz > 0 &&
          freqHz < 80 &&
          cachedClips.isNotEmpty &&
          cachedClips.first.frequency >= 80 &&
          (rawEpoch == 0 || (rawEpoch - cachedClips.first.createdAt).abs() <= 10 * 60 * 1000)) {
        freqHz = cachedClips.first.frequency;
      } else if (freqHz <= 0) {
        final cachedHz = cachedPred?.frequencyHz ?? 0;
        if (cachedHz > 0 && cachedHz != 8) {
          freqHz = cachedHz;
        } else {
          final peakAudio = parseNumToDouble(latest['peak_audio'], 0.0);
          if (peakAudio > 60) {
            // INMP441 microphone is active and detecting background signal in the 1-89 Hz (No Buzz) band
            freqHz = (peakAudio / 6500.0).round().clamp(12, 88);
          }
        }
      }
      if (freqHz > 0 && freqHz <= 8 && existingIdx != -1) {
        final existingHive = _hives[existingIdx];
        final existingHz = int.tryParse(existingHive.acoustic.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
        if (existingHz > 8) {
          freqHz = existingHz;
        }
      }
      final bool hasAcoustic = freqHz > 0;
      final String acousticStr = hasAcoustic ? '$freqHz Hz' : '0 Hz';
      final String acousticStatusStr = !hasAcoustic
          ? 'Not Detected (0 Hz)'
          : (freqHz < 80 ? 'No Buzz ($freqHz Hz)' : 'Normal');

      // Extract last audio recording metadata
      final String? lastAudioRecTime = (cachedPred?.recordedTime != null &&
              cachedPred!.recordedTime!.isNotEmpty &&
              freqHz == cachedPred.frequencyHz)
          ? cachedPred.recordedTime
          : rawLastAudioRecTime;
      final lastAudioTrig = (latest['last_audio_trigger'] ?? latest['lastAudioTrigger'])?.toString();
      final lastAudioEpoch = parseNumToInt(latest['last_audio_epoch'] ?? latest['last_audio_created_at'], 0);

      // Dynamically compute telemetry freshness (Live vs In Cooldown vs Offline)
      int telemetryEpoch = 0;
      if (rawEpoch > 1700000000000) {
        telemetryEpoch = rawEpoch;
      } else if (rawEpoch >= 1700000000 && rawEpoch <= 4000000000) {
        telemetryEpoch = rawEpoch * 1000;
      }
      if (telemetryEpoch == 0) {
        final tsStr = (latest['timestamp'] ?? latest['created_at'])?.toString();
        if (tsStr != null && tsStr.isNotEmpty) {
          final dt = DateTime.tryParse(tsStr);
          if (dt != null && dt.millisecondsSinceEpoch > 1700000000000) {
            telemetryEpoch = dt.millisecondsSinceEpoch;
          }
        }
      }
      final explicitStatus = (latest['status'] ?? latest['wifiStatus'])?.toString().toLowerCase() ?? '';
      if (telemetryEpoch == 0 && explicitStatus != 'offline') {
        final timeCandidate = (latest['timestamp'] ?? latest['last_audio_recorded_time'] ?? latest['lastAudioRecordedTime'])?.toString();
        final dateCandidate = (latest['recorded_date'] ?? latest['recordedDate'])?.toString();
        telemetryEpoch = _parseTimeAndDateToEpoch(timeCandidate, dateCandidate);
      }

      // If /audio_history already recorded a newer clip epoch than /telemetry (e.g. when /telemetry dropped after audio upload),
      // use the newer audio clip epoch so the node is not falsely marked offline.
      if (existingIdx != -1 && explicitStatus != 'offline') {
        final existingAudioEpoch = _hives[existingIdx].lastAudioCreatedAt ?? 0;
        final cachedPredEpoch = cachedPred?.epoch ?? 0;
        final newestKnownEpoch = max(existingAudioEpoch, cachedPredEpoch);
        if (telemetryEpoch > 1700000000000 && newestKnownEpoch > telemetryEpoch) {
          telemetryEpoch = newestKnownEpoch;
        }
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      String computedWifiStatus = 'Connected';
      String computedUpdated = 'Just now';
      bool isNodeActivelyTransmitting = false;

      if (telemetryEpoch > 1700000000000) {
        final ageMs = nowMs - telemetryEpoch;
        if (ageMs > 22 * 60 * 1000) {
          // If no telemetry or audio received for over 22 minutes (tolerating delayed 5-min cooldown cycles)
          computedWifiStatus = 'Offline';
          isNodeActivelyTransmitting = false;
          final ageMin = ageMs ~/ (60 * 1000);
          if (ageMin < 60) {
            computedUpdated = '$ageMin min ago';
          } else if (ageMin < 1440) {
            final ageHr = ageMin ~/ 60;
            computedUpdated = '$ageHr hr ago';
          } else {
            final ageDays = ageMin ~/ 1440;
            computedUpdated = '$ageDays days ago';
          }
        } else if (ageMs > 3 * 60 * 1000) {
          computedWifiStatus = 'Connected';
          computedUpdated = 'In Cooldown';
          isNodeActivelyTransmitting = true;
        } else {
          computedWifiStatus = 'Connected';
          computedUpdated = 'Just now';
          isNodeActivelyTransmitting = true;
        }
      } else {
        final bool hasExplicitTelemetryFields = latest.containsKey('last_audio_epoch') ||
            latest.containsKey('timestamp') ||
            latest.containsKey('last_audio_recorded_time') ||
            latest.containsKey('status');
        if (existingIdx == -1 || hasExplicitTelemetryFields) {
          final tsVal = latest['timestamp']?.toString() ?? '';
          if (tsVal == 'Just now' && rawEpoch > 0 && rawEpoch < 600000) {
            computedWifiStatus = 'Connected';
            computedUpdated = 'Just now';
            isNodeActivelyTransmitting = true;
          } else {
            computedWifiStatus = 'Offline';
            computedUpdated = (rawLastAudioRecTime != null && rawLastAudioRecTime.isNotEmpty && rawLastAudioRecTime != 'null')
                ? rawLastAudioRecTime
                : 'Offline';
            isNodeActivelyTransmitting = false;
          }
        } else {
          // Synthetic test record for an already-paired hive
          computedWifiStatus = 'Connected';
          computedUpdated = 'Just now';
          isNodeActivelyTransmitting = true;
          telemetryEpoch = nowMs;
        }
      }
      if (isNodeActivelyTransmitting && telemetryEpoch == 0) {
        telemetryEpoch = nowMs;
      }
      final computedBars = computedWifiStatus == 'Offline' ? 0 : signalBars;
      final effectiveBatteryStr = computedWifiStatus == 'Offline' ? 'Offline' : batteryStr;

      // Extract condition label & confidence if pushed by ESP32 / cloud, or from TFLite model inference
      final cachedAi = _latestModelPredictions[cleanDevId];
      final bool isFreshTelemetryOverStaleAi = cachedAi == null ||
          (telemetryEpoch > 1700000000000 && telemetryEpoch > cachedAi.epoch + 60000);
      String? condLabel = (latest['conditionLabel'] ?? latest['queen_status']) as String?;
      if ((!hasAcoustic || freqHz < 80) &&
          (condLabel == null || condLabel == 'Queen Present' || condLabel == 'Normal' || condLabel.isEmpty)) {
        condLabel = 'No Buzz Detected';
      } else if (hasAcoustic && freqHz >= 300 && freqHz < 500 && isFreshTelemetryOverStaleAi) {
        condLabel = 'Queen Absent';
      } else if (hasAcoustic && freqHz >= 80 && cachedAi != null && !cachedAi.conditionLabel.toLowerCase().contains('no buzz')) {
        condLabel = cachedAi.conditionLabel;
      } else if (hasAcoustic && freqHz >= 80 && freqHz <= 260) {
        // Hold Queen Absent until 3 consecutive calm (80-260 Hz) clips confirm recovery
        if (cachedClips.isNotEmpty &&
            AudioService.resolveHysteresisCondition(
                  cachedClips,
                  overrideLatestFreqHz: freqHz,
                  overrideLatestEpoch: telemetryEpoch,
                ) ==
                'Queen Absent') {
          condLabel = 'Queen Absent';
        } else {
          // A frequency between 90 to 260 Hz (Mel Bands 4-12) combined with standard hive harmonics indicates Queen Present
          condLabel = 'Queen Present';
        }
      } else if (hasAcoustic && freqHz >= 500 && cachedAi == null) {
        // Frequencies >= 500 Hz (500-1000+ Hz) are above the biological honeybee fundamental range (caused by crickets/rain).
        // Do not let an unverified >= 500 Hz zero-crossing spike trigger a false Queen Absent alert.
        if (existingIdx != -1 &&
            !_hives[existingIdx].conditionLabel.toLowerCase().contains('absent') &&
            !_hives[existingIdx].conditionLabel.toLowerCase().contains('no buzz')) {
          condLabel = _hives[existingIdx].conditionLabel;
        } else {
          condLabel = 'Queen Present';
        }
      }
      final conf = (!hasAcoustic || freqHz < 80)
          ? 50
          : (cachedAi != null
              ? cachedAi.confidence
              : parseNumToInt(latest['confidence'], freqHz >= 80 && freqHz <= 260 ? 95 : 90));
      final health = parseNumToInt(latest['healthScore'], 0);

      // Dynamically calculate health score from real-time sensor metrics
      final dynamicHealth = _calculateDynamicHealthScore(
        temp: temp,
        hum: hum,
        freqHz: freqHz,
        condition: condLabel ?? 'Queen Present',
      );

      final effectiveHealth = (!hasAcoustic || freqHz < 80)
          ? 30
          : (health > 0 ? health : dynamicHealth);

      // Reuse the existing hive index found during history merge above
      final index = existingIdx;

      if (index != -1) {
        final existing = _hives[index];
        final effectiveCond = condLabel ?? existing.conditionLabel;
        final isNoBuzz = !hasAcoustic || freqHz < 80 || effectiveCond.toLowerCase().contains('no buzz');
        final isAbs = !isNoBuzz && effectiveCond.toLowerCase().contains('absent');
        final isRej = !isNoBuzz && effectiveCond.toLowerCase().contains('rejected');
        final isAcc = !isNoBuzz && effectiveCond.toLowerCase().contains('accepted');
        final isPres = !isNoBuzz && !isAbs && !isRej && !isAcc && hasAcoustic;

        final String explanationText = (hasAcoustic && freqHz >= 80 && cachedAi != null)
            ? cachedAi.explanation
            : (isNoBuzz
                ? '⚠️ No Buzz Detected ($freqHz Hz is below the 80 Hz acoustic threshold).'
                : ((hasAcoustic && freqHz >= 80 && freqHz <= 260 && !isAbs && !isRej && !isAcc)
                    ? 'Stable worker humming ($freqHz Hz, 80-260 Hz) combined with standard hive harmonics confirms Queen Present.'
                    : (isAbs
                        ? 'Acoustic frequency ($freqHz Hz) indicates Queenless Roar. Urgent frame inspection needed.'
                        : existing.explanation)));

        if (acousticHist.isNotEmpty && freqHz > 0) {
          acousticHist[acousticHist.length - 1] = freqHz.toDouble();
        }

        _hives[index] = existing.copyWith(
          conditionLabel: effectiveCond,
          explanation: explanationText,
          confidence: conf,
          healthScore: effectiveHealth,
          temperature: temp.toStringAsFixed(1),
          humidity: hum.toStringAsFixed(0),
          acoustic: acousticStr,
          acousticStatus: acousticStatusStr,
          isAlert: !hasAcoustic || isAbs || isRej,
          alertSeverity: !hasAcoustic ? 'Critical' : (isAbs ? 'Critical' : (isRej ? 'Warning' : 'Info')),
          alertLabel: !hasAcoustic ? '⚠️ Acoustic Signal Not Detected (0 Hz)' : (isAbs ? 'Queen Absent' : (isRej ? 'Queen Rejected' : 'Queen Present')),
          alertMessage: !hasAcoustic
              ? 'Acoustic microphone on ${existing.name} is detecting 0 Hz (silent or disconnected).'
              : (isAbs ? 'Colony is Queenless.' : (isRej ? 'Colony rejecting queen.' : 'Colony is queenright and stable.')),
          queenPresentDetected: hasAcoustic && isPres,
          queenAbsentDetected: hasAcoustic && isAbs,
          queenAcceptedDetected: hasAcoustic && isAcc,
          queenRejectedDetected: hasAcoustic && isRej,
          recommendation: isAbs
              ? 'Inspect frames for emergency queen cells or introduce a new mated queen promptly.'
              : (isRej
                  ? 'Check release cage immediately and examine worker agitation.'
                  : (isAcc
                      ? 'Queen accepted. Avoid disturbing brood box for 5 days while egg laying stabilizes.'
                      : (existing.recommendation.toLowerCase().contains('routine') && (isAbs || isRej)
                          ? 'Inspect hive immediately.'
                          : existing.recommendation))),
          batteryLevel: effectiveBatteryStr,
          wifiStatus: computedWifiStatus,
          signalBars: computedBars,
          updated: computedUpdated,
          audioFilePath: audioPath ?? existing.audioFilePath,
          qrCodeUrl: qrUrl ?? existing.qrCodeUrl,
          historyDates: datesHist.isNotEmpty ? datesHist : existing.historyDates,
          temperatureHistory: tempHist.isNotEmpty ? tempHist : existing.temperatureHistory,
          humidityHistory: humHist.isNotEmpty ? humHist : existing.humidityHistory,
          acousticHistory: acousticHist.isNotEmpty ? acousticHist : existing.acousticHistory,
          conditionTimeline: const [],
          lastAudioRecordedTime: lastAudioRecTime ?? existing.lastAudioRecordedTime,
          lastAudioTrigger: lastAudioTrig ?? existing.lastAudioTrigger,
          lastAudioCreatedAt: telemetryEpoch > 0 ? telemetryEpoch : (lastAudioEpoch > 0 ? lastAudioEpoch : existing.lastAudioCreatedAt),
        );
        hasChanged = true;

        final bool shouldSyncAudio = isNodeActivelyTransmitting || _initialAudioSyncDone.add(cleanDevId);
        if (shouldSyncAudio &&
            rawLastAudioRecTime != null &&
            rawLastAudioRecTime.isNotEmpty &&
            rawLastAudioRecTime != 'null') {
          AudioService().syncFromTelemetry(
            deviceId: deviceId,
            recordedTime: rawLastAudioRecTime,
            trigger: lastAudioTrig ?? 'Device Restart',
            epoch: telemetryEpoch > 0 ? telemetryEpoch : lastAudioEpoch,
            temperature: temp,
            humidity: hum,
            frequency: freqHz,
            condition: effectiveCond,
          );
        }
      } else {
        // Only auto-discover and add to _unpairedNodes if the ESP32 node is actively powered on & transmitting!
        final cleanKey = deviceId.trim().toUpperCase();
        if (isNodeActivelyTransmitting) {
          final String newId = 'hive_${deviceId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_').toLowerCase()}';
          final String friendlyName = 'Hive ${deviceId.toUpperCase()}';
          final effectiveCond = condLabel ?? 'Queen Present';
          final isAbs = effectiveCond.toLowerCase().contains('absent');
          final isRej = effectiveCond.toLowerCase().contains('rejected');
          final isAcc = effectiveCond.toLowerCase().contains('accepted');
          final isPres = !isAbs && !isRej && !isAcc && hasAcoustic;

          final newHive = HiveData(
            id: newId,
            name: friendlyName,
            deviceId: cleanKey,
            notes: 'Auto-discovered from live IoT telemetry.',
            conditionLabel: effectiveCond,
            confidence: conf,
            healthScore: effectiveHealth,
            temperature: temp.toStringAsFixed(1),
            humidity: hum.toStringAsFixed(0),
            acoustic: acousticStr,
            acousticStatus: acousticStatusStr,
            isAlert: !hasAcoustic || isAbs || isRej,
            alertSeverity: !hasAcoustic ? 'Critical' : (isAbs ? 'Critical' : (isRej ? 'Warning' : 'Info')),
            alertLabel: !hasAcoustic
                ? '⚠️ Acoustic Signal Not Detected (0 Hz)'
                : (isAbs ? 'Queen Absent' : (isRej ? 'Queen Rejected' : 'Queen Present')),
            alertMessage: !hasAcoustic
                ? 'Acoustic microphone on $friendlyName is detecting 0 Hz.'
                : (isAbs
                    ? 'Colony is Queenless.'
                    : (isRej ? 'Colony rejecting queen.' : 'Colony is queenright and stable.')),
            queenPresentDetected: hasAcoustic && isPres,
            queenAbsentDetected: hasAcoustic && isAbs,
            queenAcceptedDetected: hasAcoustic && isAcc,
            queenRejectedDetected: hasAcoustic && isRej,
            recommendation: isAbs
                ? 'Inspect frames for emergency queen cells or introduce a new mated queen promptly.'
                : (isRej
                    ? 'Check release cage immediately and examine worker agitation.'
                    : (isAcc
                        ? 'Queen accepted. Avoid disturbing brood box for 5 days while egg laying stabilizes.'
                        : 'Colony is queenright and stable. Continue regular monitoring.')),
            batteryLevel: effectiveBatteryStr,
            wifiStatus: computedWifiStatus,
            signalBars: computedBars,
            updated: computedUpdated,
            audioFilePath: audioPath,
            qrCodeUrl: qrUrl,
            historyDates: datesHist,
            temperatureHistory: tempHist,
            humidityHistory: humHist,
            acousticHistory: acousticHist,
            lastAudioRecordedTime: lastAudioRecTime,
            lastAudioTrigger: lastAudioTrig,
            lastAudioCreatedAt: telemetryEpoch > 0 ? telemetryEpoch : (lastAudioEpoch > 0 ? lastAudioEpoch : null),
          );

          // Store in _unpairedNodes so it pops up in the "Node Detection Phase"
          _unpairedNodes[cleanKey] = newHive;
          hasChanged = true;
        } else {
          // Device is unplugged or telemetry is stale/offline (> 10 min old) — ensure it's removed from Discovered Nodes
          if (_unpairedNodes.containsKey(cleanKey)) {
            _unpairedNodes.remove(cleanKey);
            hasChanged = true;
          }
        }
      }
    });

    if (hasChanged) {
      _saveToCache();
      ConnectivityService().recordSyncEvent();
      _debouncedNotify();

      // Mirror active telemetry to Cloud Firestore when node is online so cloud collection stays in sync
      try {
        for (final h in _hives) {
          if (isDeviceActivelyOnline(h.deviceId)) {
            FirebaseFirestore.instance.collection('hives').doc(h.id).set({
              ...h.toMap(),
              'updatedAt': FieldValue.serverTimestamp(),
            }, SetOptions(merge: true)).catchError((e) {
              debugPrint('Firestore telemetry sync error: $e');
            });
          }
        }
      } catch (_) {}
    }
  }

  /// Synchronizes a hive's temperature, humidity, acoustic frequency, and timestamp history
  /// with its verified Recent Hive Buzz Recordings while preserving full-day telemetry history.
  void syncHistoryFromRecordings(String deviceId, List<AudioRecordingModel> recordings) {
    final cleanDevId = deviceId.trim().toUpperCase();
    if (cleanDevId.isEmpty || recordings.isEmpty) return;

    final index = _hives.indexWhere((h) =>
        h.deviceId.trim().toUpperCase() == cleanDevId ||
        h.id.trim().toUpperCase() == cleanDevId ||
        h.name.trim().toUpperCase() == cleanDevId);
    if (index == -1) return;

    final existing = _hives[index];
    final Map<String, ({int sortEpoch, double t, double h, double a})> combinedPoints = {};

    final minLen = [
      existing.historyDates.length,
      existing.temperatureHistory.length,
      existing.humidityHistory.length,
      existing.acousticHistory.length,
    ].reduce(min);

    for (int i = 0; i < minLen; i++) {
      final d = existing.historyDates[i];
      if (d.contains(',') && (d.contains('AM') || d.contains('PM'))) {
        final parsedDt = parseHistoryLabelToDateTime(d);
        final ep = parsedDt != null ? hiveDateTimeToEpoch(parsedDt) : 0;
        if (ep >= kIotStartCutoffMs) {
          combinedPoints[d] = (
            sortEpoch: ep,
            t: existing.temperatureHistory[i],
            h: existing.humidityHistory[i],
            a: existing.acousticHistory[i],
          );
        }
      }
    }

    for (final clip in recordings.reversed) {
      final label = formatEpochToHistoryLabel(
        clip.createdAt,
        fallbackTs: clip.formattedRecordedTime,
        fallbackDate: clip.formattedRecordedDate,
      );
      int ep = clip.createdAt;
      if (ep > 0 && ep < 1700000000000 && ep >= 1700000000) ep *= 1000;
      final parsedDt = ep <= 1700000000000 ? parseHistoryLabelToDateTime(label) : null;
      final resolvedEp = ep > 1700000000000
          ? ep
          : (parsedDt != null ? hiveDateTimeToEpoch(parsedDt) : 0);
      if (resolvedEp > 1700000000000 && resolvedEp < kIotStartCutoffMs) continue;
      combinedPoints[label] = (
        sortEpoch: resolvedEp,
        t: clip.temperature,
        h: clip.humidity,
        a: clip.frequency.toDouble(),
      );
    }

    final sortedEntries = combinedPoints.entries.toList()
      ..sort((a, b) => a.value.sortEpoch.compareTo(b.value.sortEpoch));

    final dates = <String>[];
    final temps = <double>[];
    final hums = <double>[];
    final acoustics = <double>[];

    for (final entry in sortedEntries) {
      dates.add(entry.key);
      temps.add(entry.value.t);
      hums.add(entry.value.h);
      acoustics.add(entry.value.a);
    }

    _hives[index] = existing.copyWith(
      historyDates: dates,
      temperatureHistory: temps,
      humidityHistory: hums,
      acousticHistory: acoustics,
      conditionTimeline: const [],
    );
    _saveToCache();
    _debouncedNotify();
  }

  /// Clears any cached on-device AI model prediction for [deviceId] (e.g. when /audio_history is cleared).
  void clearAiModelPrediction(String deviceId) {
    final cleanDevId = deviceId.trim().toUpperCase();
    _latestModelPredictions.remove(cleanDevId);
  }

  /// Applies the classification result from the on-device TFLite model (assets/beeware_model.tflite)
  /// trained on the 1,275-sample bee acoustic dataset to the target hive.
  void applyAiModelPrediction({
    required String deviceId,
    required int recordingEpoch,
    required String prediction,
    required int confidence,
    required int frequencyHz,
    String? recordedTime,
    double? temperature,
    double? humidity,
    String? trigger,
    bool isHysteresisHeld = false,
  }) {
    if (frequencyHz <= 0) return;
    final cleanDevId = deviceId.trim().toUpperCase();
    if (cleanDevId.isEmpty) return;

    final index = _hives.indexWhere((h) =>
        h.deviceId.trim().toUpperCase() == cleanDevId ||
        h.id.trim().toUpperCase() == cleanDevId ||
        h.name.trim().toUpperCase() == cleanDevId);

    final existing = index != -1 ? _hives[index] : null;

    int effectiveHz = frequencyHz;
    if (effectiveHz > 0 && effectiveHz <= 8 && existing != null) {
      final existingHz = int.tryParse(existing.acoustic.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      if (existingHz > 8) {
        effectiveHz = existingHz;
      }
    }

    final bool isSub90NoBuzz = effectiveHz < 80 || prediction.toLowerCase().contains('no buzz');
    final String sanitizedPred = (!isHysteresisHeld && effectiveHz >= 500 && prediction.toLowerCase().contains('absent'))
        ? 'Queen Present'
        : prediction;
    final String effectivePred = isSub90NoBuzz ? 'No Buzz Detected' : sanitizedPred;
    final String explanationText = isSub90NoBuzz
        ? '⚠️ No Buzz Detected ($effectiveHz Hz is below the 80 Hz acoustic threshold).'
        : (isHysteresisHeld && effectivePred == 'Queen Absent'
            ? 'Queen Absent held by 3-clip stability guard (awaiting 3 consecutive calm clips; latest clip $effectiveHz Hz).'
            : 'BeeWare CNN TFLite Model (1,275-sample dataset) + INMP441 ($effectiveHz Hz) classified colony state as $effectivePred ($confidence% confidence).');

    _latestModelPredictions[cleanDevId] = (
      epoch: recordingEpoch,
      conditionLabel: effectivePred,
      confidence: confidence,
      frequencyHz: effectiveHz,
      recordedTime: recordedTime,
      explanation: explanationText,
    );

    if (index == -1 || existing == null) return;

    // Do not let an older audio clip overwrite a newer live telemetry reading's state
    final int existingEpoch = existing.lastAudioCreatedAt ?? 0;
    if (existingEpoch > 1700000000000 &&
        recordingEpoch > 1700000000000 &&
        recordingEpoch + 60000 < existingEpoch) {
      return;
    }

    final isAbs = !isSub90NoBuzz && effectivePred.toLowerCase().contains('absent');
    final isRej = !isSub90NoBuzz && effectivePred.toLowerCase().contains('rejected');
    final isAcc = !isSub90NoBuzz && effectivePred.toLowerCase().contains('accepted');
    final isPres = !isSub90NoBuzz && !isAbs && !isRej && !isAcc;

    final bool isNewerAudioClip = recordingEpoch > 1700000000000 && recordingEpoch > existingEpoch;
    final int ageMs = DateTime.now().millisecondsSinceEpoch - recordingEpoch;
    final bool isAudioClipFreshOnline =
        recordingEpoch > 1700000000000 && ageMs >= -60000 && ageMs <= 22 * 60 * 1000;

    final double tempVal = (isNewerAudioClip && temperature != null && temperature > 0.0)
        ? temperature
        : (double.tryParse(existing.temperature.replaceAll('°C', '').trim()) ?? 34.0);
    final double humVal = (isNewerAudioClip && humidity != null && humidity > 0.0)
        ? humidity
        : (double.tryParse(existing.humidity.replaceAll('%', '').trim()) ?? 60.0);
    final dynamicHealth = _calculateDynamicHealthScore(
      temp: tempVal,
      hum: humVal,
      freqHz: effectiveHz,
      condition: effectivePred,
    );

    final updatedAcoustics = List<double>.from(existing.acousticHistory);
    if (updatedAcoustics.isNotEmpty && effectiveHz > 0) {
      updatedAcoustics[updatedAcoustics.length - 1] = effectiveHz.toDouble();
    }

    _hives[index] = existing.copyWith(
      conditionLabel: effectivePred,
      confidence: isSub90NoBuzz ? 60 : confidence,
      healthScore: dynamicHealth,
      temperature: (isNewerAudioClip && temperature != null && temperature > 0.0)
          ? temperature.toStringAsFixed(1)
          : existing.temperature,
      humidity: (isNewerAudioClip && humidity != null && humidity > 0.0)
          ? humidity.toStringAsFixed(0)
          : existing.humidity,
      acoustic: '$effectiveHz Hz',
      acousticStatus: isSub90NoBuzz ? 'No Buzz ($effectiveHz Hz)' : 'Normal',
      acousticHistory: updatedAcoustics,
      conditionTimeline: const [],
      explanation: explanationText,
      queenPresentDetected: isPres,
      queenAbsentDetected: isAbs,
      queenAcceptedDetected: isAcc,
      queenRejectedDetected: isRej,
      isAlert: isAbs || isRej,
      alertSeverity: isAbs ? 'Critical' : (isRej ? 'Warning' : 'Info'),
      alertLabel: isAbs ? 'Queen Absent' : (isRej ? 'Queen Rejected' : effectivePred),
      alertMessage: isAbs
          ? 'Colony is Queenless (TFLite AI Model & $effectiveHz Hz).'
          : (isRej
              ? 'Colony rejecting queen (TFLite AI Model & $effectiveHz Hz).'
              : 'Colony is queenright and stable.'),
      recommendation: isAbs
          ? 'Inspect frames for emergency queen cells or introduce a new mated queen promptly.'
          : (isRej
              ? 'Check release cage immediately and examine worker agitation.'
              : (isAcc
                  ? 'Queen accepted. Avoid disturbing brood box for 5 days while egg laying stabilizes.'
                  : 'Colony is queenright and stable. Continue regular monitoring.')),
      detectedBy: 'BeeWare CNN TFLite Model & INMP441',
      lastAudioRecordedTime: (recordedTime != null && recordedTime.isNotEmpty)
          ? recordedTime
          : existing.lastAudioRecordedTime,
      lastAudioTrigger: (isNewerAudioClip && trigger != null && trigger.isNotEmpty)
          ? trigger
          : existing.lastAudioTrigger,
      lastAudioCreatedAt: isNewerAudioClip ? recordingEpoch : existing.lastAudioCreatedAt,
      wifiStatus: (isNewerAudioClip && isAudioClipFreshOnline) ? 'Connected' : existing.wifiStatus,
      updated: (isNewerAudioClip && isAudioClipFreshOnline)
          ? (ageMs > 3 * 60 * 1000 ? 'In Cooldown' : 'Just now')
          : existing.updated,
      batteryLevel: (isNewerAudioClip && isAudioClipFreshOnline && existing.batteryLevel == 'Offline')
          ? 'Plugged In'
          : existing.batteryLevel,
      signalBars: (isNewerAudioClip && isAudioClipFreshOnline && existing.signalBars == 0)
          ? 4
          : existing.signalBars,
    );

    _saveToCache();
    _debouncedNotify();
  }

  /// Dynamically computes a health score (0 - 100) directly from real-time
  /// temperature (DHT22), humidity (DHT22), acoustic frequency (INMP441),
  /// and colony queen status.
  static int _calculateDynamicHealthScore({
    required double temp,
    required double hum,
    required int freqHz,
    required String condition,
  }) {
    if (temp <= 0.0 && hum <= 0.0 && freqHz == 0) return 0;
    if (freqHz < 80) return 30; // Acoustic missing / < 80 Hz background floor (No Buzz Detected)

    double score = 100.0;

    // 1. Brood nest temperature (Optimal: 32.0°C - 36.0°C, Low Temp Alert: <= 25.0°C, High Temp Alert: >= 85.0°C)
    if (temp >= 32.0 && temp <= 36.0) {
      // Optimal range
    } else if ((temp >= 30.0 && temp < 32.0) || (temp > 36.0 && temp <= 38.0)) {
      score -= 4.0; // Mild deviation
    } else if (temp > 25.0 && temp < 85.0) {
      score -= 8.0; // Normal field fluctuation within non-alert bounds (25.1°C - 84.9°C)
    } else {
      score -= 35.0; // Critical thermal alert (<= 25.0°C or >= 85.0°C)
    }

    // 2. Relative humidity (Optimal: 50% - 75%, High Humidity Alert: >= 85%)
    if (hum >= 50.0 && hum <= 75.0) {
      // Optimal range
    } else if ((hum >= 40.0 && hum < 50.0) || (hum > 75.0 && hum < 85.0)) {
      score -= 4.0; // Mild deviation below 85% alert threshold
    } else {
      score -= 10.0; // High humidity alert (>= 85%) or extreme dryness (< 40%)
    }

    // 3. Acoustic frequency & Queen condition
    final cond = condition.toLowerCase();
    if (cond.contains('absent')) {
      score -= 40.0;
    } else if (cond.contains('rejected')) {
      score -= 35.0;
    } else if (cond.contains('accepted') || cond.contains('present')) {
      if (freqHz >= 300) score -= 15.0; // Worker agitation
    }

    return score.round().clamp(10, 100);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _hivesSubscription?.cancel();
    _authSubscription?.cancel();
    super.dispose();
  }
}
