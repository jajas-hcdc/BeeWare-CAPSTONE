import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/audio_recording_model.dart';
import 'audio_processor.dart';
import 'hive_service.dart';
import 'model_service.dart';

class AudioService extends ChangeNotifier {
  static final AudioService _instance = AudioService._internal();

  factory AudioService() {
    return _instance;
  }

  AudioService._internal() {
    _initPlayer();
    _loadFromCache();
  }

  static const String _firebaseRtdbUrl =
      'https://beeware-beaef-default-rtdb.asia-southeast1.firebasedatabase.app';

  final FlutterSoundRecorder _recorder = FlutterSoundRecorder();
  final FlutterSoundPlayer _player = FlutterSoundPlayer();

  bool _isRecording = false;
  bool _isPlaying = false;
  String? _activePlayingId;
  final Map<String, List<AudioRecordingModel>> _recordingsCache = {};
  final Map<String, ({int createdAt, int frequencyHz, String condition, int confidence})> _inferredClipsByDevice = {};

  bool get isRecording => _isRecording;
  bool get isPlaying => _isPlaying;
  String? get activePlayingId => _activePlayingId;

  Future<void> _initPlayer() async {
    try {
      await _player.openPlayer();
      await _player.setSubscriptionDuration(const Duration(milliseconds: 100));
    } catch (e) {
      debugPrint('Audio player init error: $e');
    }
  }

  Future<void> initialize() async {
    final status = await Permission.microphone.request();
    if (!status.isGranted) {
      throw Exception('Microphone permission denied');
    }
  }

  /// Start recording audio from phone microphone (for in-app inspection)
  Future<void> startRecording() async {
    try {
      final status = await Permission.microphone.status;
      if (!status.isGranted) {
        final req = await Permission.microphone.request();
        if (!req.isGranted) {
          throw Exception('Microphone permission denied');
        }
      }

      final dir = await getApplicationDocumentsDirectory();
      final path = '${dir.path}/bee_sound_${DateTime.now().millisecondsSinceEpoch}.wav';

      await _recorder.openRecorder();
      await _recorder.startRecorder(
        toFile: path,
        codec: Codec.pcm16WAV,
        bitRate: 128000,
        sampleRate: 22050,
      );

      _isRecording = true;
      notifyListeners();
    } catch (e) {
      debugPrint('Error starting recording: $e');
      _isRecording = false;
      notifyListeners();
    }
  }

  /// Stop recording and return file path
  Future<String?> stopRecording() async {
    try {
      final path = await _recorder.stopRecorder();
      _isRecording = false;
      notifyListeners();
      return path;
    } catch (e) {
      debugPrint('Error stopping recording: $e');
      _isRecording = false;
      notifyListeners();
      return null;
    }
  }

  Future<void> _loadFromCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys().where((k) => k.startsWith('beeware_cached_audio_'));
      final devicesToRefresh = <String>[];
      for (final key in keys) {
        final deviceId = key.replaceFirst('beeware_cached_audio_', '');
        final jsonStr = prefs.getString(key);
        if (jsonStr != null && jsonStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(jsonStr);
          final list = decoded
              .map((item) => AudioRecordingModel.fromMap(
                    (item as Map)['id']?.toString() ?? 'slot_0',
                    Map<String, dynamic>.from(item),
                  ))
              .toList();
          _recordingsCache[deviceId] = list;
          if (list.any((c) => c.frequency < 90)) {
            devicesToRefresh.add(deviceId);
          }
        }
      }
      notifyListeners();
      for (final devId in devicesToRefresh) {
        fetchRecordingsForDevice(devId);
      }
    } catch (e) {
      debugPrint('Error loading cached audio recordings: $e');
    }
  }

  /// Parses a formatted time ("01:43:04 AM") and date ("Oct 03, 2026") into epoch ms
  int _parseRecordedTimeAndDate(String? recTime, String? recDate) {
    if (recTime == null || recTime.isEmpty || recTime == 'Just now' || recTime == 'null') {
      return 0;
    }
    try {
      final nowPht = HiveService.epochToHiveDateTime(DateTime.now().millisecondsSinceEpoch);
      int year = nowPht.year;
      int month = nowPht.month;
      int day = nowPht.day;

      if (recDate != null && recDate.isNotEmpty && recDate != 'null') {
        const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
        final cleanDate = recDate.replaceAll(',', '').trim();
        final dateParts = cleanDate.split(RegExp(r'\s+'));
        if (dateParts.length >= 3 && dateParts[0].length >= 3) {
          final mIdx = months.indexOf(dateParts[0].toLowerCase().substring(0, 3));
          if (mIdx != -1) month = mIdx + 1;
          day = int.tryParse(dateParts[1]) ?? day;
          year = int.tryParse(dateParts[2]) ?? year;
        }
      }

      final cleanTime = recTime.trim();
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
        return DateTime.utc(year, month, day, hour, minute, second)
            .subtract(const Duration(hours: 8))
            .millisecondsSinceEpoch;
      }
    } catch (_) {}
    return 0;
  }

  /// Required number of consecutive calm (80-260 Hz or >= 500 Hz) clips before
  /// clearing a Queen Absent state back to Queen Present.
  static const int kCalmRecoveryClipsRequired = 3;

  /// Evaluates the newest-first audio clip ring buffer and holds 'Queen Absent'
  /// until [calmRequired] consecutive calm clips are observed, preventing a single
  /// quiet snapshot between queenless roar bursts from resetting status.
  static String resolveHysteresisCondition(
    List<AudioRecordingModel> clips, {
    int? overrideLatestFreqHz,
    int? overrideLatestEpoch,
    int calmRequired = kCalmRecoveryClipsRequired,
  }) {
    final ordered = List<AudioRecordingModel>.from(clips)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    if (ordered.isEmpty) {
      if (overrideLatestFreqHz != null) {
        if (overrideLatestFreqHz < 80) return 'No Buzz Detected';
        if (overrideLatestFreqHz >= 300 && overrideLatestFreqHz < 500) return 'Queen Absent';
      }
      return 'Queen Present';
    }

    int calmStreak = 0;

    // Include an incoming live telemetry reading if it is newer than the newest cached clip
    if (overrideLatestFreqHz != null &&
        overrideLatestEpoch != null &&
        overrideLatestEpoch > 1700000000000 &&
        overrideLatestEpoch > ordered.first.createdAt + 60000) {
      if (overrideLatestFreqHz < 80) return 'No Buzz Detected';
      if (overrideLatestFreqHz >= 300 && overrideLatestFreqHz < 500) return 'Queen Absent';
      calmStreak++;
    } else {
      final newest = ordered.first;
      final newestLower = newest.condition.toLowerCase();
      if (newest.frequency < 80 || newestLower.contains('no buzz')) {
        return 'No Buzz Detected';
      }
      if (newestLower.contains('rejected')) {
        return 'Queen Rejected';
      }
    }

    for (final c in ordered) {
      final lower = c.condition.toLowerCase();
      final bool isSilent = c.frequency < 80 || lower.contains('no buzz');
      if (isSilent) continue;

      final bool isCalmBand = (c.frequency >= 80 && c.frequency <= 260) || c.frequency >= 500;
      final bool isAbsentBand = c.frequency >= 300 && c.frequency < 500 && !lower.contains('rejected');
      final bool isClipAbsent = isAbsentBand || (lower.contains('absent') && !isCalmBand);

      if (isClipAbsent) {
        return 'Queen Absent';
      }

      calmStreak++;
      if (calmStreak >= calmRequired) {
        break;
      }
    }

    final newestCond = ordered.first.condition.trim();
    if (newestCond.isEmpty || newestCond.toLowerCase().contains('absent')) {
      return 'Queen Present';
    }
    return newestCond;
  }

  /// Real-time sync when a new telemetry packet reports an audio recording event
  void syncFromTelemetry({
    required String deviceId,
    required String recordedTime,
    required String trigger,
    required int epoch,
    required double temperature,
    required double humidity,
    required int frequency,
    required String condition,
  }) {
    final cleanId = deviceId.trim();
    if (cleanId.isEmpty) return;

    // Fetch authoritative audio recordings uploaded by the ESP32 from Firebase RTDB.
    // Do not synthesize a clip using the phone's current clock time.
    fetchRecordingsForDevice(cleanId);
  }

  /// Fetches up to 5 stored recordings for a given deviceId from Firebase Cloud RTDB
  Future<List<AudioRecordingModel>> fetchRecordingsForDevice(String deviceId) async {
    final cleanId = deviceId.trim();
    if (cleanId.isEmpty) return [];

    final List<AudioRecordingModel> list = [];
    bool rtdbReached = false;

    try {
      final uri = Uri.parse('$_firebaseRtdbUrl/audio_history/$cleanId.json');
      final resp = await http.get(uri).timeout(const Duration(seconds: 8));

      if (resp.statusCode == 200) {
        rtdbReached = true;
        if (resp.body.isNotEmpty && resp.body != 'null') {
          final data = jsonDecode(resp.body);

          if (data is Map<String, dynamic>) {
            final entries = <Map<String, dynamic>>[];

            data.forEach((slotKey, slotData) {
              if (slotData is Map) {
                final map = Map<String, dynamic>.from(slotData);
                map['_slotKey'] = slotKey.toString();

                int rawCreated = 0;
                final rawVal = map['created_at'] ?? map['createdAt'];
                if (rawVal is num) {
                  rawCreated = rawVal.toInt();
                } else if (rawVal is String) {
                  rawCreated = int.tryParse(rawVal) ?? 0;
                }
                map['_rawCreatedAt'] = rawCreated;
                entries.add(map);
              }
            });

            bool hasValidClockEntries = false;
            for (final entry in entries) {
              final rawCreated = entry['_rawCreatedAt'] as int;
              final recTime = (entry['recorded_time'] ?? entry['recordedTime'] ?? entry['timestamp'])?.toString();
              final recDate = (entry['recorded_date'] ?? entry['recordedDate'])?.toString();
              int realEpoch = 0;
              if (rawCreated > 1700000000000) {
                realEpoch = rawCreated;
              } else if (rawCreated > 1700000000) {
                realEpoch = rawCreated * 1000;
              } else {
                realEpoch = _parseRecordedTimeAndDate(recTime, recDate);
              }
              entry['_resolvedEpoch'] = realEpoch;
              if (realEpoch > 1700000000000) {
                hasValidClockEntries = true;
              }
            }

            for (final entry in entries) {
              final slotKey = entry['_slotKey'] as String;
              final rawCreated = entry['_rawCreatedAt'] as int;
              final resolvedEpoch = entry['_resolvedEpoch'] as int;

              // Skip legacy pre-NTP slots that lack a real timestamp when valid NTP slots exist
              if (hasValidClockEntries && resolvedEpoch == 0) {
                continue;
              }

              final effectiveEpoch = resolvedEpoch > 0 ? resolvedEpoch : rawCreated;
              if (effectiveEpoch > 1700000000000 && effectiveEpoch < HiveService.kIotStartCutoffMs) {
                continue;
              }
              entry['createdAt'] = effectiveEpoch;
              entry['created_at'] = effectiveEpoch;

              var model = AudioRecordingModel.fromMap(slotKey, entry);
              if (model.frequency >= 500 && model.condition.toLowerCase().contains('absent')) {
                model = model.copyWith(condition: 'Queen Present');
              }
              list.add(model);
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Fetch audio recordings from Firebase RTDB error: $e');
    }

    // Only fall back to cached recordings when offline (!rtdbReached).
    // If Firebase RTDB returned 200 OK with empty/null (user deleted /audio_history), clear local cache cleanly.
    if (list.isEmpty) {
      if (!rtdbReached) {
        final existingCached = _recordingsCache[cleanId] ?? [];
        for (final cached in existingCached) {
          if (!cached.id.startsWith('telemetry_') &&
              (cached.createdAt <= 1700000000000 || cached.createdAt >= HiveService.kIotStartCutoffMs)) {
            list.add(cached);
          }
        }
      } else {
        _recordingsCache[cleanId] = [];
        _inferredClipsByDevice.removeWhere((k, _) => k == cleanId || k.startsWith('$cleanId:'));
        HiveService().clearAiModelPrediction(cleanId);
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove('beeware_cached_audio_$cleanId');
        } catch (_) {}
        notifyListeners();
        return [];
      }
    }

    // Deduplicate by createdAt, preferring preserved event_* (300+ Hz) clips over ring-buffer slots
    final Map<String, AudioRecordingModel> dedupMap = {};
    for (final item in list) {
      final key = item.createdAt > 0 ? item.createdAt.toString() : item.id;
      final existing = dedupMap[key];
      final itemPinned = item.id.startsWith('event_');
      final existingPinned = existing != null && existing.id.startsWith('event_');
      if (existing == null || (itemPinned && !existingPinned)) {
        dedupMap[key] = item;
      }
    }

    // Keep the 5 newest live ring-buffer slots PLUS all preserved 300+ Hz event_* clips
    final deduped = dedupMap.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final liveSlots = deduped.where((c) => !c.id.startsWith('event_')).take(5).toList();
    final pinnedEvents = deduped.where((c) => c.id.startsWith('event_')).toList();
    final trimmed = <AudioRecordingModel>[...liveSlots, ...pinnedEvents]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    int? newestConfidence;

    // Run on-device TFLite model (assets/beeware_model.tflite) & FFT frequency extraction across ESP32 audio clips
    for (int i = 0; i < trimmed.length; i++) {
      final clip = trimmed[i];
      if (clip.id.startsWith('event_')) {
        // Keep preserved 300+ Hz queenless event recordings untouched
        if (i == 0) newestConfidence = 90;
        continue;
      }
      final cacheKey = '$cleanId:${clip.id}:${clip.createdAt}';
      final prevInferred = _inferredClipsByDevice[cacheKey];

      if (prevInferred != null &&
          prevInferred.createdAt == clip.createdAt &&
          prevInferred.frequencyHz != 8 &&
          (prevInferred.frequencyHz >= 80 || clip.audioBase64 == null || clip.audioBase64!.trim().isEmpty)) {
        trimmed[i] = clip.copyWith(
          frequency: prevInferred.frequencyHz,
          condition: prevInferred.condition,
        );
        if (i == 0) {
          newestConfidence = prevInferred.confidence;
        }
        continue;
      }

      int effectiveHz = clip.frequency;
      Uint8List? wavBytes;

      if (clip.audioBase64 != null && clip.audioBase64!.trim().isNotEmpty) {
        try {
          final cleanBase64 = clip.audioBase64!.trim().replaceAll('\n', '').replaceAll('\r', '');
          var bytes = base64Decode(cleanBase64);
          if (bytes.length >= 4 &&
              !(bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46)) {
            bytes = _addWavHeader(bytes, 16000, 1, 16);
          }
          wavBytes = bytes;
          // Extract the true FFT honeybee fundamental (90-490 Hz) from the WAV clip.
          // For active buzzing (>= 90 Hz), the FFT accurately pinpoints the fundamental.
          // For quiet / sub-90 Hz audio, FFT bin 1 (8 Hz) is a 1/f noise floor artifact;
          // preserve the actual frequency transmitted by the ESP32 hardware device.
          final measuredHz = await AudioProcessor.computeDominantFrequencyHz(bytes);
          if (measuredHz >= 80) {
            effectiveHz = measuredHz;
          } else if (clip.frequency > 0 && clip.frequency != 8) {
            // Preserve the hardware-transmitted frequency (e.g. 58 Hz, 77 Hz) for sub-80 Hz
            effectiveHz = clip.frequency;
          } else if (measuredHz > 0 && measuredHz != 8) {
            effectiveHz = measuredHz;
          }
        } catch (e) {
          debugPrint('ℹ️ ESP32 audio WAV decode skipped: $e');
        }
      }

      if (effectiveHz < 80) {
        // If effectiveHz ended up at <= 8 (e.g. from FFT bin 1 artifact), check what Hz is actually being transmitted
        if (effectiveHz <= 8) {
          if (clip.frequency > 0 && clip.frequency != 8) {
            effectiveHz = clip.frequency;
          } else {
            final hive = HiveService().getHiveByDeviceId(cleanId);
            final hiveHz = hive != null
                ? (int.tryParse(hive.acoustic.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
                : 0;
            if (hiveHz > 0 && hiveHz != 8) {
              effectiveHz = hiveHz;
            }
          }
        }

        trimmed[i] = clip.copyWith(
          frequency: effectiveHz,
          condition: 'No Buzz Detected',
        );
        _inferredClipsByDevice[cacheKey] = (
          createdAt: clip.createdAt,
          frequencyHz: effectiveHz,
          condition: 'No Buzz Detected',
          confidence: 60,
        );
        if (i == 0) {
          newestConfidence = 60;
        }
      } else {
        final bool isCalmWorkerHz = (effectiveHz >= 80 && effectiveHz <= 260) || effectiveHz >= 500;
        final bool isQueenAbsentHz = effectiveHz >= 300 && effectiveHz < 500;
        final String fallbackCondition = clip.condition.toLowerCase().contains('no buzz') ||
                clip.condition.trim().isEmpty ||
                (isCalmWorkerHz && clip.condition.toLowerCase().contains('absent')) ||
                (isQueenAbsentHz && clip.condition.toLowerCase().contains('present'))
            ? (isQueenAbsentHz ? 'Queen Absent' : 'Queen Present')
            : clip.condition;
        String resolvedCondition = fallbackCondition;
        int resolvedConfidence = isQueenAbsentHz ? 88 : 92;

        if (wavBytes != null) {
          try {
            final result = await ModelService().predictFromWavBytes(
              wavBytes,
              frequencyHz: effectiveHz,
            );
            if (result != null) {
              resolvedCondition = (result['prediction'] ?? fallbackCondition).toString();
              final confDouble = (result['confidence'] as num?)?.toDouble() ?? 0.90;
              resolvedConfidence = (confDouble * 100).round().clamp(55, 99);
            }
          } catch (e) {
            debugPrint('ℹ️ ESP32 audio TFLite inference skipped: $e');
          }
        }
        if (isCalmWorkerHz && resolvedCondition.toLowerCase().contains('absent')) {
          resolvedCondition = 'Queen Present';
        } else if (isQueenAbsentHz &&
            (resolvedCondition.toLowerCase().contains('present') ||
                resolvedCondition.toLowerCase().contains('normal') ||
                resolvedCondition.trim().isEmpty)) {
          resolvedCondition = 'Queen Absent';
        }

        _inferredClipsByDevice[cacheKey] = (
          createdAt: clip.createdAt,
          frequencyHz: effectiveHz,
          condition: resolvedCondition,
          confidence: resolvedConfidence,
        );
        trimmed[i] = clip.copyWith(
          frequency: effectiveHz,
          condition: resolvedCondition,
        );

        if (rtdbReached && (clip.frequency != effectiveHz || clip.condition != resolvedCondition)) {
          http
              .patch(
                Uri.parse('$_firebaseRtdbUrl/audio_history/$cleanId/${clip.id}.json'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({
                  'frequency': effectiveHz,
                  'condition': resolvedCondition,
                }),
              )
              .timeout(const Duration(seconds: 4))
              .catchError((_) => http.Response('', 500));

          if (i == 0 && effectiveHz >= 90) {
            http
                .patch(
                  Uri.parse('$_firebaseRtdbUrl/telemetry/$cleanId.json'),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'frequency': effectiveHz,
                    'frequency_hz': effectiveHz,
                    'acoustic': '$effectiveHz Hz',
                    'conditionLabel': resolvedCondition,
                  }),
                )
                .timeout(const Duration(seconds: 4))
                .catchError((_) => http.Response('', 500));
          }
        }

        if (i == 0) {
          newestConfidence = resolvedConfidence;
        }
      }
    }

    if (trimmed.isNotEmpty && trimmed.first.frequency > 0) {
      final newestClip = trimmed.first;
      final colonyCondition = resolveHysteresisCondition(trimmed);
      final bool isHysteresisHeld = colonyCondition == 'Queen Absent' &&
          !newestClip.condition.toLowerCase().contains('absent');
      HiveService().applyAiModelPrediction(
        deviceId: cleanId,
        recordingEpoch: newestClip.createdAt,
        prediction: colonyCondition,
        confidence: isHysteresisHeld ? 90 : (newestConfidence ?? 90),
        frequencyHz: newestClip.frequency,
        recordedTime: newestClip.formattedRecordedTime,
        temperature: newestClip.temperature,
        humidity: newestClip.humidity,
        trigger: newestClip.triggerLabel,
        isHysteresisHeld: isHysteresisHeld,
      );
    }

    _recordingsCache[cleanId] = trimmed;
    HiveService().syncHistoryFromRecordings(cleanId, trimmed);

    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(trimmed.map((m) => m.toMap()).toList());
      await prefs.setString('beeware_cached_audio_$cleanId', encoded);
    } catch (_) {}

    notifyListeners();
    return trimmed;
  }

  /// Gets cached recordings for a hive device
  List<AudioRecordingModel> getCachedRecordings(String deviceId) {
    final trimmedId = deviceId.trim();
    return _recordingsCache[trimmedId] ??
        _recordingsCache[trimmedId.toUpperCase()] ??
        [];
  }

  /// Records or logs an event audio clip (e.g. Device Restart or Cooldown Cycle)
  Future<AudioRecordingModel> recordEventClip({
    required String deviceId,
    required String trigger, // 'Device Restart' or 'Cooldown Cycle'
    int frequency = 210,
    double temperature = 34.5,
    double humidity = 62.0,
    String condition = 'Queen Present',
  }) async {
    final cleanId = deviceId.trim();
    final now = DateTime.now();
    final epoch = now.millisecondsSinceEpoch;
    final hour = now.hour == 0 ? 12 : (now.hour > 12 ? now.hour - 12 : now.hour);
    final period = now.hour >= 12 ? 'PM' : 'AM';
    final min = now.minute.toString().padLeft(2, '0');
    final sec = now.second.toString().padLeft(2, '0');
    final timeStr = '$hour:$min:$sec $period';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final dateStr = '${months[now.month - 1]} ${now.day}, ${now.year}';

    final existing = _recordingsCache[cleanId] ?? [];
    final slot = existing.isEmpty ? 0 : (existing.first.slot + 1) % 5;

    final newClip = AudioRecordingModel(
      id: 'slot_$slot',
      deviceId: cleanId,
      slot: slot,
      frequency: frequency,
      condition: condition,
      temperature: temperature,
      humidity: humidity,
      timestamp: timeStr,
      createdAt: epoch,
      trigger: trigger,
      recordedTime: timeStr,
      recordedDate: dateStr,
    );

    final updated = [newClip, ...existing.where((c) => c.id != newClip.id)].take(5).toList();
    _recordingsCache[cleanId] = updated;

    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(updated.map((m) => m.toMap()).toList());
      await prefs.setString('beeware_cached_audio_$cleanId', encoded);
    } catch (_) {}

    notifyListeners();
    return newClip;
  }

  /// Plays a recorded clip from Base64 or local file
  Future<void> playRecording(AudioRecordingModel clip) async {
    // If this clip is currently playing, stop it (toggle behavior)
    if (_isPlaying && _activePlayingId == clip.id) {
      await stopPlayback();
      return;
    }

    try {
      await stopPlayback();

      String? filePath = clip.localFilePath;
      bool isTempFile = false;

      if (filePath == null || !File(filePath).existsSync()) {
        if (clip.audioBase64 != null && clip.audioBase64!.isNotEmpty) {
          final tempDir = await getTemporaryDirectory();
          final cleanBase64 = clip.audioBase64!.trim().replaceAll('\n', '').replaceAll('\r', '');
          var bytes = base64Decode(cleanBase64);

          // If bytes do not start with 'RIFF', prepend standard 44-byte WAV header
          if (bytes.length >= 4 &&
              !(bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46)) {
            // Apply peak normalization to ensure clear, audible playback on mobile phone speakers
            if (bytes.length >= 2) {
              int maxAmp = 0;
              final view = ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.length);
              final numSamples = bytes.length ~/ 2;
              for (int sIdx = 0; sIdx < numSamples; sIdx++) {
                final amp = view.getInt16(sIdx * 2, Endian.little).abs();
                if (amp > maxAmp) maxAmp = amp;
              }
              if (maxAmp > 0 && maxAmp < 20000) {
                final double gain = (24000.0 / maxAmp).clamp(1.0, 3.2);
                final boosted = Uint8List(bytes.length);
                final outView = ByteData.view(boosted.buffer);
                for (int sIdx = 0; sIdx < numSamples; sIdx++) {
                  final raw = view.getInt16(sIdx * 2, Endian.little);
                  outView.setInt16(sIdx * 2, (raw * gain).round().clamp(-32768, 32767), Endian.little);
                }
                bytes = boosted;
              }
            }
            bytes = _addWavHeader(bytes, 16000, 1, 16);
          }

          final file = File('${tempDir.path}/hive_clip_${clip.deviceId}_${clip.id}.wav');
          await file.writeAsBytes(bytes, flush: true);
          filePath = file.path;
          isTempFile = true;
        }
      }

      if (filePath == null || !File(filePath).existsSync()) {
        // If raw base64 is still in transit, synthesize realistic 3.0s hive buzz at measured frequency
        final tempDir = await getTemporaryDirectory();
        final synthFile = File('${tempDir.path}/hive_synth_${clip.deviceId}_${clip.id}.wav');
        final freq = clip.frequency > 30 ? clip.frequency : 180;
        final synthBytes = _generateBuzzWav(freq, 3.0);
        await synthFile.writeAsBytes(synthBytes, flush: true);
        filePath = synthFile.path;
        isTempFile = true;
      }

      if (!_player.isOpen()) {
        await _player.openPlayer();
      }

      _activePlayingId = clip.id;
      _isPlaying = true;
      notifyListeners();

      await _player.startPlayer(
        fromURI: filePath,
        codec: Codec.pcm16WAV,
        whenFinished: () {
          _isPlaying = false;
          _activePlayingId = null;
          notifyListeners();
          if (isTempFile && filePath != null) {
            try {
              final f = File(filePath);
              if (f.existsSync()) f.deleteSync();
            } catch (_) {}
          }
        },
      );
    } catch (e) {
      debugPrint('Audio playback error: $e');
      _isPlaying = false;
      _activePlayingId = null;
      notifyListeners();
    }
  }

  /// Stops current audio playback
  Future<void> stopPlayback() async {
    try {
      if (_player.isPlaying) {
        await _player.stopPlayer();
      }
    } catch (_) {}
    _isPlaying = false;
    _activePlayingId = null;
    notifyListeners();
  }

  /// Synthesizes a realistic 3.0s worker bee buzz audio at [frequency] Hz with organic colony acoustics
  Uint8List _generateBuzzWav(int frequency, double durationSec) {
    const sampleRate = 16000;
    final totalSamples = (sampleRate * durationSec).toInt();
    final pcmBytes = Uint8List(totalSamples * 2);
    final byteData = ByteData.view(pcmBytes.buffer);

    final f0 = frequency > 30 ? frequency.toDouble() : 180.0;
    double b0 = 0.0, b1 = 0.0;
    for (int i = 0; i < totalSamples; i++) {
      final t = i / sampleRate;
      // Colony choral effect: multiple bees have slightly detuned wingbeats
      final swarm1 = sin(2 * pi * f0 * t) * 0.45;
      final swarm2 = sin(2 * pi * (f0 + 1.4) * t + 0.3) * 0.22;
      final swarm3 = sin(2 * pi * (f0 - 1.1) * t + 0.7) * 0.18;
      // Harmonics (2nd, 3rd, 4th thoracic vibrations)
      final h2 = sin(2 * pi * (f0 * 2) * t) * 0.20;
      final h3 = sin(2 * pi * (f0 * 3) * t + 0.5) * 0.08;
      final h4 = sin(2 * pi * (f0 * 4) * t + 0.2) * 0.03;

      // Soft wing-flutter filtered noise floor
      final white = (((i * 1103515245 + 12345) & 0x7FFFFFFF) / 1073741824.0) - 1.0;
      b0 = 0.96 * b0 + white * 0.04;
      b1 = 0.92 * b1 + b0 * 0.08;

      // Gentle hive acoustic envelope modulation (~5-7 Hz collective fanning wave)
      final envelope = 1.0 + 0.06 * sin(2 * pi * 5.5 * t) + 0.04 * cos(2 * pi * 8.2 * t);
      final s = (swarm1 + swarm2 + swarm3 + h2 + h3 + h4 + b1 * 0.15) * envelope * 0.75;
      final sample = (s * 16000).toInt().clamp(-32768, 32767);
      byteData.setInt16(i * 2, sample, Endian.little);
    }

    return _addWavHeader(pcmBytes, sampleRate, 1, 16);
  }

  /// Generates a standard 44-byte RIFF/WAV header for raw 16-bit mono PCM bytes
  Uint8List _addWavHeader(Uint8List pcm, int sampleRate, int channels, int bitDepth) {
    final byteRate = sampleRate * channels * (bitDepth ~/ 8);
    final blockAlign = channels * (bitDepth ~/ 8);
    final dataSize = pcm.length;
    final chunkSize = 36 + dataSize;

    final header = Uint8List(44);
    final view = ByteData.view(header.buffer);

    // "RIFF"
    header[0] = 0x52; header[1] = 0x49; header[2] = 0x46; header[3] = 0x46;
    view.setUint32(4, chunkSize, Endian.little);
    // "WAVE"
    header[8] = 0x57; header[9] = 0x41; header[10] = 0x56; header[11] = 0x45;
    // "fmt "
    header[12] = 0x66; header[13] = 0x6D; header[14] = 0x74; header[15] = 0x20;
    view.setUint32(16, 16, Endian.little); // Subchunk1Size
    view.setUint16(20, 1, Endian.little); // AudioFormat (1 = PCM)
    view.setUint16(22, channels, Endian.little);
    view.setUint32(24, sampleRate, Endian.little);
    view.setUint32(28, byteRate, Endian.little);
    view.setUint16(32, blockAlign, Endian.little);
    view.setUint16(34, bitDepth, Endian.little);
    // "data"
    header[36] = 0x64; header[37] = 0x61; header[38] = 0x74; header[39] = 0x61;
    view.setUint32(40, dataSize, Endian.little);

    final wav = Uint8List(44 + pcm.length);
    wav.setRange(0, 44, header);
    wav.setRange(44, 44 + pcm.length, pcm);
    return wav;
  }

  @override
  void dispose() {
    try {
      _recorder.closeRecorder();
      _player.closePlayer();
    } catch (_) {}
    super.dispose();
  }
}
