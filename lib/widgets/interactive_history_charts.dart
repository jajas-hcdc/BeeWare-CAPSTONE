import 'dart:async';
import 'dart:math';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import '../models/hive_data.dart';
import '../services/audio_service.dart';
import '../services/export_service.dart';
import '../services/hive_service.dart';
import '../theme/app_theme.dart';

class InteractiveHistoryView extends StatefulWidget {
  final HiveData hive;

  const InteractiveHistoryView({super.key, required this.hive});

  @override
  State<InteractiveHistoryView> createState() => _InteractiveHistoryViewState();
}

class _InteractiveHistoryViewState extends State<InteractiveHistoryView> {
  int _selectedTimeframe = 0; // 0: 24H, 1: 7D, 2: 30D
  final List<String> _timeframeLabels = ['24 Hours', '7 Days', '30 Days'];
  bool _showIncidentsOnly = false;
  Timer? _clockTimer;

  /// Returns the live version of the hive from HiveService, falling back to widget.hive
  HiveData get _liveHive {
    final live = HiveService().getHiveById(widget.hive.id);
    return live ?? widget.hive;
  }

  @override
  void initState() {
    super.initState();
    AudioService().fetchRecordingsForDevice(widget.hive.deviceId);
    // Listen to HiveService for real-time telemetry updates
    HiveService().addListener(_onHiveServiceUpdate);
    // Periodically tick with the clock so elapsed minutes & hours update live
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    HiveService().removeListener(_onHiveServiceUpdate);
    super.dispose();
  }

  String? _lastKnownAudioTime;

  void _onHiveServiceUpdate() {
    if (!mounted) return;
    final currentAudioTime = _liveHive.lastAudioRecordedTime;
    if (currentAudioTime != null && currentAudioTime != _lastKnownAudioTime) {
      _lastKnownAudioTime = currentAudioTime;
      AudioService().fetchRecordingsForDevice(_liveHive.deviceId);
    }
    setState(() {});
  }

  static const List<String> _shortMonths = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _formatDateTimeForTimeframe(DateTime dt, int timeframe) {
    final mon = _shortMonths[dt.month - 1];
    final day = dt.day.toString().padLeft(2, '0');
    if (timeframe == 0) {
      final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
      final hrStr = hour12.toString().padLeft(2, '0');
      final minStr = dt.minute.toString().padLeft(2, '0');
      final ampm = dt.hour >= 12 ? 'PM' : 'AM';
      // 24 Hours: emphasize 12-hour time with AM/PM on top, date below
      return '$hrStr:$minStr $ampm\n$mon $day';
    } else {
      // 7 Days & 30 Days: 1 bar per day labeled with the date
      return '$mon $day';
    }
  }

  String _formatFullReportDateTime(DateTime dt) {
    final mon = _shortMonths[dt.month - 1];
    final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final minStr = dt.minute.toString().padLeft(2, '0');
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '$mon ${dt.day}, ${dt.year} at $hour12:$minStr $ampm';
  }

  /// Synchronized historical dataset combining full-day telemetry history and
  /// Recent Hive Buzz Recordings in chronological order.
  ({
    List<double> temps,
    List<double> hums,
    List<double> acoustics,
    List<String> dates,
    List<String> reportDates,
  }) get _syncedHistoryData {
    final recordings = AudioService().getCachedRecordings(_liveHive.deviceId);
    final curTemp = double.tryParse(_liveHive.temperature.replaceAll('°C', '').trim());
    final curHum = double.tryParse(_liveHive.humidity.replaceAll('%', '').trim());
    final rawAc = double.tryParse(_liveHive.acoustic.replaceAll('Hz', '').trim());
    final curAc = (rawAc != null && rawAc > 0) ? rawAc : null;

    final hasTemps = _liveHive.temperatureHistory.isNotEmpty || curTemp != null || recordings.isNotEmpty;
    final hasHums = _liveHive.humidityHistory.isNotEmpty || curHum != null || recordings.isNotEmpty;
    final hasAcoustic = _liveHive.acousticHistory.isNotEmpty || curAc != null || recordings.isNotEmpty;

    if (!hasTemps && !hasHums && !hasAcoustic) {
      return (
        temps: <double>[],
        hums: <double>[],
        acoustics: <double>[],
        dates: <String>[],
        reportDates: <String>[],
      );
    }

    var rawTemps = List<double>.from(_liveHive.temperatureHistory);
    var rawHums = List<double>.from(_liveHive.humidityHistory);
    var rawAcoustics = List<double>.from(_liveHive.acousticHistory);
    var rawDates = List<String>.from(_liveHive.historyDates);

    final fallbackEpoch = _liveHive.lastAudioCreatedAt ?? DateTime.now().millisecondsSinceEpoch;
    final curDateLabel = HiveService.formatEpochToHistoryLabel(
      fallbackEpoch,
      fallbackTs: _liveHive.lastAudioRecordedTime,
    );

    if (recordings.isEmpty) {
      if (rawTemps.isEmpty && curTemp != null) rawTemps = [curTemp];
      if (rawHums.isEmpty && curHum != null) rawHums = [curHum];
      if (rawAcoustics.isEmpty && curAc != null) rawAcoustics = [curAc];
      if (rawDates.isEmpty) rawDates = [curDateLabel];
    }

    int maxLen = [rawTemps.length, rawHums.length, rawAcoustics.length, rawDates.length].reduce(max);

    if (maxLen > 0) {
      while (rawTemps.length < maxLen) {
        rawTemps.insert(0, rawTemps.isNotEmpty ? rawTemps.first : (curTemp ?? 34.0));
      }
      while (rawHums.length < maxLen) {
        rawHums.insert(0, rawHums.isNotEmpty ? rawHums.first : (curHum ?? 60.0));
      }
      while (rawAcoustics.length < maxLen) {
        rawAcoustics.insert(0, rawAcoustics.isNotEmpty ? rawAcoustics.first : (curAc ?? 110.0));
      }
      while (rawDates.length < maxLen) {
        rawDates.insert(0, curDateLabel);
      }
    }

    // Build chronological, deduplicated points with resolved GMT+8 DateTime
    final Map<String, ({DateTime dt, double t, double h, double a})> dedupedMap = {};
    final latestKnownDt = (_liveHive.lastAudioCreatedAt != null && _liveHive.lastAudioCreatedAt! > 1700000000000)
        ? HiveService.epochToHiveDateTime(_liveHive.lastAudioCreatedAt!)
        : HiveService.epochToHiveDateTime(DateTime.now().millisecondsSinceEpoch);

    for (int i = 0; i < maxLen; i++) {
      final rawLabel = rawDates[i].trim();
      if (maxLen > 1 && (rawLabel == 'Now' || rawLabel.startsWith('-') || rawLabel.isEmpty)) {
        continue;
      }
      DateTime? dt = HiveService.parseHistoryLabelToDateTime(rawLabel);
      dt ??= latestKnownDt.subtract(Duration(minutes: (maxLen - 1 - i) * 5));
      if (HiveService.isBeforeIotStartDate(dt)) {
        continue;
      }

      double aVal = rawAcoustics[i];
      if (aVal > 0 && aVal <= 55.0 && (curAc == null || curAc >= 75.0)) {
        aVal = aVal * 5.0;
      }

      final key = '${dt.year}-${dt.month}-${dt.day}-${dt.hour}-${dt.minute}';
      dedupedMap[key] = (
        dt: dt,
        t: rawTemps[i],
        h: rawHums[i],
        a: aVal,
      );
    }

    // Merge Recent Hive Buzz Recordings so every clip shown in the list is reflected in the charts
    if (recordings.isNotEmpty) {
      final chronologicalClips = recordings.reversed.toList();
      for (int i = 0; i < chronologicalClips.length; i++) {
        final clip = chronologicalClips[i];
        DateTime? dt;
        int epoch = clip.createdAt;
        if (epoch > 0 && epoch < 1700000000000 && epoch >= 1700000000) {
          epoch *= 1000;
        }
        if (epoch > 1700000000000) {
          dt = HiveService.epochToHiveDateTime(epoch);
        } else {
          final combined = clip.formattedRecordedDate.isNotEmpty
              ? '${clip.formattedRecordedDate}, ${clip.formattedRecordedTime}'
              : clip.formattedRecordedTime;
          dt = HiveService.parseHistoryLabelToDateTime(combined);
        }
        dt ??= HiveService.epochToHiveDateTime(DateTime.now().millisecondsSinceEpoch)
            .subtract(Duration(minutes: (chronologicalClips.length - 1 - i) * 5));
        if (HiveService.isBeforeIotStartDate(dt)) {
          continue;
        }

        final key = '${dt.year}-${dt.month}-${dt.day}-${dt.hour}-${dt.minute}';
        dedupedMap[key] = (
          dt: dt,
          t: clip.temperature,
          h: clip.humidity,
          a: clip.frequency.toDouble(),
        );
      }
    }

    var sortedPoints = dedupedMap.values.toList()
      ..sort((a, b) => a.dt.compareTo(b.dt));

    if (sortedPoints.isEmpty) {
      return (
        temps: <double>[],
        hums: <double>[],
        acoustics: <double>[],
        dates: <String>[],
        reportDates: <String>[],
      );
    }

    final refEnd = sortedPoints.last.dt;
    final Duration maxAge = _selectedTimeframe == 0
        ? const Duration(hours: 24)
        : (_selectedTimeframe == 1 ? const Duration(days: 7) : const Duration(days: 30));

    final filteredPoints = sortedPoints.where((p) => refEnd.difference(p.dt) <= maxAge).toList();
    if (filteredPoints.isNotEmpty) {
      sortedPoints = filteredPoints;
    }

    final finalTemps = <double>[];
    final finalHums = <double>[];
    final finalAcoustics = <double>[];
    final finalDates = <String>[];
    final finalReportDates = <String>[];

    if (_selectedTimeframe == 0) {
      // 24 Hours: individual readings across the day (AM to PM)
      if (sortedPoints.length > 35) {
        sortedPoints = sortedPoints.sublist(sortedPoints.length - 35);
      }
      for (final p in sortedPoints) {
        finalTemps.add(p.t);
        finalHums.add(p.h);
        finalAcoustics.add(p.a);
        finalDates.add(_formatDateTimeForTimeframe(p.dt, 0));
        finalReportDates.add(_formatFullReportDateTime(p.dt));
      }
    } else {
      // 7 Days & 30 Days: group by calendar day into 1 daily average bar per day
      final Map<String, List<({DateTime dt, double t, double h, double a})>> byDay = {};
      for (final p in sortedPoints) {
        final dayKey =
            '${p.dt.year}-${p.dt.month.toString().padLeft(2, '0')}-${p.dt.day.toString().padLeft(2, '0')}';
        byDay.putIfAbsent(dayKey, () => []).add(p);
      }

      var dayKeys = byDay.keys.toList()..sort();
      final int maxDays = _selectedTimeframe == 1 ? 7 : 30;
      if (dayKeys.length > maxDays) {
        dayKeys = dayKeys.sublist(dayKeys.length - maxDays);
      }

      for (final dayKey in dayKeys) {
        final dayPoints = byDay[dayKey]!;
        final validT = dayPoints.where((p) => p.t > 0.0).map((p) => p.t).toList();
        final validH = dayPoints.where((p) => p.h > 0.0).map((p) => p.h).toList();
        final validA = dayPoints.where((p) => p.a > 0.0).map((p) => p.a).toList();

        final avgT = validT.isNotEmpty
            ? double.parse((validT.reduce((a, b) => a + b) / validT.length).toStringAsFixed(1))
            : dayPoints.last.t;
        final avgH = validH.isNotEmpty
            ? double.parse((validH.reduce((a, b) => a + b) / validH.length).toStringAsFixed(1))
            : dayPoints.last.h;
        final avgA = validA.isNotEmpty
            ? (validA.reduce((a, b) => a + b) / validA.length).roundToDouble()
            : dayPoints.last.a;

        finalTemps.add(avgT);
        finalHums.add(avgH);
        finalAcoustics.add(avgA);
        finalDates.add(_formatDateTimeForTimeframe(dayPoints.last.dt, _selectedTimeframe));
        finalReportDates.add(_formatDateTimeForTimeframe(dayPoints.last.dt, _selectedTimeframe));
      }
    }

    return (
      temps: hasTemps ? finalTemps : <double>[],
      hums: hasHums ? finalHums : <double>[],
      acoustics: hasAcoustic ? finalAcoustics : <double>[],
      dates: finalDates,
      reportDates: finalReportDates,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Timeframe Selector (Swipeable) & Export Bar
        Row(
          children: [
            Expanded(
              child: GestureDetector(
                onHorizontalDragEnd: (details) {
                  final velocity = details.primaryVelocity ?? 0;
                  if (velocity < -150) {
                    // Swipe left -> advance timeframe
                    if (_selectedTimeframe < _timeframeLabels.length - 1) {
                      setState(() => _selectedTimeframe++);
                    }
                  } else if (velocity > 150) {
                    // Swipe right -> previous timeframe
                    if (_selectedTimeframe > 0) {
                      setState(() => _selectedTimeframe--);
                    }
                  }
                },
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.black12),
                  ),
                  child: Row(
                    children: List.generate(_timeframeLabels.length, (index) {
                      final isSelected = index == _selectedTimeframe;
                      return Expanded(
                        child: GestureDetector(
                          onTap: () => setState(() => _selectedTimeframe = index),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: isSelected ? const Color(0xFFFFCC00) : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              _timeframeLabels[index],
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: isSelected ? FontWeight.w900 : FontWeight.w600,
                                color: Colors.black,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<String>(
              icon: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.black12),
                ),
                child: const Icon(Icons.share_outlined, size: 20, color: Colors.black87),
              ),
              tooltip: 'Export Report',
              onSelected: (value) {
                if (value == 'csv') {
                  ExportService.exportCsvReport(context, _liveHive);
                } else if (value == 'audit') {
                  ExportService.exportAuditReport(context, _liveHive);
                }
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'csv',
                  child: Row(
                    children: [
                      Icon(Icons.table_chart_outlined, size: 18, color: Colors.black87),
                      SizedBox(width: 8),
                      Text('Export CSV Data', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'audit',
                  child: Row(
                    children: [
                      Icon(Icons.description_outlined, size: 18, color: Colors.black87),
                      SizedBox(width: 8),
                      Text('Export Health Audit (PDF/Txt)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),

        // 1. Temperature History Chart (Swipable)
        _buildTemperatureCard(),
        const SizedBox(height: 16),

        // 2. Humidity History Chart (Swipable)
        _buildHumidityCard(),
        const SizedBox(height: 16),

        // 3. Acoustic Frequency & Activity Chart (Swipable)
        _buildAcousticCard(),
        const SizedBox(height: 16),

        // 4. AI Colony Condition Timeline
        _buildTimelineCard(),
        const SizedBox(height: 16),

        // 5. Tabular Activity & Incident Report
        _buildTabularReportCard(),
        const SizedBox(height: 24),
      ],
    );
  }

  // ================= SCROLLABLE CHART CONTAINER =================
  Widget _buildScrollableChart({
    required Widget chart,
    required int dataLength,
    double height = 160,
  }) {
    final bool needsScroll = dataLength >= 2;

    if (!needsScroll) {
      // Single data point — just show it centered, no scroll
      return SizedBox(
        height: height,
        child: ClipRect(
          child: RepaintBoundary(child: chart),
        ),
      );
    }

    // Always make the chart wider than the viewport so it's swipable
    final screenWidth = MediaQuery.of(context).size.width;
    final availableWidth = screenWidth - 64; // minus card + screen padding
    final perBarWidth = max(76.0, availableWidth / dataLength);
    final chartWidth = max(dataLength * perBarWidth, availableWidth + 120);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        SizedBox(
          height: height,
          child: SingleChildScrollView(
            key: ValueKey('history_scroll_${_selectedTimeframe}_$dataLength'),
            scrollDirection: Axis.horizontal,
            reverse: true, // Start anchored at the newest (rightmost) readings
            physics: const BouncingScrollPhysics(),
            child: SizedBox(
              width: chartWidth,
              child: ClipRect(
                child: RepaintBoundary(child: chart),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        const Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Icon(Icons.swipe, size: 13, color: Colors.black38),
            SizedBox(width: 4),
            Text(
              'Showing latest readings • Swipe right for earlier history',
              style: TextStyle(fontSize: 9, color: Colors.black45, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ],
    );
  }

  // ================= TEMPERATURE CARD =================
  Widget _buildTemperatureCard() {
    final synced = _syncedHistoryData;
    final temps = synced.temps;
    final chartDates = synced.dates;

    if (temps.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20.0),
        decoration: AppStyles.cardDecoration(),
        child: Column(
          children: [
            const Row(
              children: [
                Icon(Icons.thermostat_outlined, size: 20, color: Color(0xFFE65100)),
                SizedBox(width: 6),
                Text(
                  'Temperature History (°C)',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Icon(Icons.sensors_outlined, size: 36, color: Colors.black26),
            const SizedBox(height: 8),
            Text(
              'Awaiting live temperature data from ${_liveHive.deviceId}...',
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
      );
    }

    final validTemps = temps.where((t) => t > 0.0).toList();
    final avgTemp = validTemps.isNotEmpty
        ? (validTemps.reduce((a, b) => a + b) / validTemps.length).toStringAsFixed(1)
        : (temps.isNotEmpty ? temps.last.toStringAsFixed(1) : '34.0');

    final maxVal = temps.isNotEmpty ? temps.reduce(max) : 36.0;
    final double maxY = max(45.0, ((maxVal / 5).ceil() * 5).toDouble());

    return Container(
      padding: const EdgeInsets.all(16.0),
      decoration: AppStyles.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.thermostat_outlined, size: 20, color: Color(0xFFE65100)),
                  SizedBox(width: 6),
                  Text(
                    'Temperature History (°C)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.healthyGreenBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Avg: $avgTemp°C',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.healthyGreen),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(color: Color(0xFF4CAF50), shape: BoxShape.circle),
              ),
              const SizedBox(width: 4),
              const Expanded(
                child: Text(
                  'Optimal Brood Nest Zone (32.0°C - 36.0°C • Alert ≤ 25.0°C / ≥ 85.0°C)',
                  style: TextStyle(fontSize: 10, color: Colors.black54, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          _buildScrollableChart(
            dataLength: temps.length,
            height: 162,
            chart: LineChart(
              LineChartData(
                minX: temps.length <= 1 ? -0.5 : -0.2,
                maxX: temps.length <= 1 ? 0.5 : (temps.length - 1).toDouble() + 0.2,
                minY: 0,
                maxY: maxY,
                clipData: const FlClipData.none(),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: 10,
                  getDrawingHorizontalLine: (value) =>
                      FlLine(color: Colors.black.withAlpha(20), strokeWidth: 1),
                ),
                rangeAnnotations: RangeAnnotations(
                  horizontalRangeAnnotations: [
                    HorizontalRangeAnnotation(
                      y1: 32.0,
                      y2: 36.0,
                      color: const Color(0xFF10B981).withAlpha(25),
                    ),
                  ],
                ),
                titlesData: FlTitlesData(
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      interval: 10,
                      reservedSize: 28,
                      getTitlesWidget: (val, meta) => Text(
                        '${val.toInt()}°',
                        style: const TextStyle(fontSize: 10, color: Colors.black54, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 32,
                      interval: 1,
                      getTitlesWidget: (val, meta) {
                        final idx = val.round();
                        if ((val - idx).abs() > 0.05) return const SizedBox.shrink();
                        if (idx < 0 || idx >= chartDates.length) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            chartDates[idx],
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 8.5,
                              color: Colors.black87,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
                  ),
                  topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                ),
                borderData: FlBorderData(show: false),
                lineTouchData: LineTouchData(
                  enabled: true,
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => const Color(0xFF1E293B),
                    fitInsideHorizontally: true,
                    fitInsideVertically: true,
                    getTooltipItems: (touchedSpots) {
                      return touchedSpots.map((spot) {
                        final idx = spot.x.round();
                        final dateStr = (idx >= 0 && idx < chartDates.length) ? chartDates[idx] : '';
                        return LineTooltipItem(
                          '${spot.y.toStringAsFixed(1)}°C\n$dateStr',
                          const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                        );
                      }).toList();
                    },
                  ),
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: List.generate(temps.length, (i) => FlSpot(i.toDouble(), temps[i])),
                    isCurved: temps.length > 1,
                    curveSmoothness: 0.25,
                    preventCurveOverShooting: true,
                    color: const Color(0xFFF59E0B),
                    barWidth: 2.4,
                    isStrokeCapRound: true,
                    dotData: FlDotData(
                      show: true,
                      getDotPainter: (spot, percent, barData, index) {
                        final t = spot.y;
                        final isAlert = (t > 0.0 && t <= 25.0) || t >= 85.0;
                        return FlDotCirclePainter(
                          radius: 3.5,
                          color: isAlert ? const Color(0xFFD32F2F) : const Color(0xFFF59E0B),
                          strokeWidth: 1.5,
                          strokeColor: Colors.white,
                        );
                      },
                    ),
                    belowBarData: BarAreaData(
                      show: true,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          const Color(0xFFF59E0B).withAlpha(45),
                          const Color(0xFFF59E0B).withAlpha(5),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ================= HUMIDITY CARD =================
  Widget _buildHumidityCard() {
    final synced = _syncedHistoryData;
    final hums = synced.hums;
    final chartDates = synced.dates;

    if (hums.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20.0),
        decoration: AppStyles.cardDecoration(),
        child: Column(
          children: [
            const Row(
              children: [
                Icon(Icons.water_drop_outlined, size: 20, color: Color(0xFF0288D1)),
                SizedBox(width: 6),
                Text(
                  'Relative Humidity (%)',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Icon(Icons.water_outlined, size: 36, color: Colors.black26),
            const SizedBox(height: 8),
            Text(
              'Awaiting live humidity data from ${_liveHive.deviceId}...',
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
      );
    }

    final validHums = hums.where((h) => h > 0.0).toList();
    final avgHum = validHums.isNotEmpty
        ? (validHums.reduce((a, b) => a + b) / validHums.length).toStringAsFixed(0)
        : (hums.isNotEmpty ? hums.last.toStringAsFixed(0) : '60');

    const double maxY = 100.0;

    return Container(
      padding: const EdgeInsets.all(16.0),
      decoration: AppStyles.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.water_drop_outlined, size: 20, color: Color(0xFF0288D1)),
                  SizedBox(width: 6),
                  Text(
                    'Relative Humidity (%)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFE1F5FE),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Avg: $avgHum%',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFF0288D1)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(color: Color(0xFF0288D1), shape: BoxShape.circle),
              ),
              const SizedBox(width: 4),
              const Expanded(
                child: Text(
                  'Optimal Hive Humidity Zone (50% - 75% • Alert ≥ 85%)',
                  style: TextStyle(fontSize: 10, color: Colors.black54, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          _buildScrollableChart(
            dataLength: hums.length,
            height: 162,
            chart: LineChart(
              LineChartData(
                minX: hums.length <= 1 ? -0.5 : -0.2,
                maxX: hums.length <= 1 ? 0.5 : (hums.length - 1).toDouble() + 0.2,
                minY: 0,
                maxY: maxY,
                clipData: const FlClipData.none(),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: 25,
                  getDrawingHorizontalLine: (value) =>
                      FlLine(color: Colors.black.withAlpha(20), strokeWidth: 1),
                ),
                rangeAnnotations: RangeAnnotations(
                  horizontalRangeAnnotations: [
                    HorizontalRangeAnnotation(
                      y1: 50.0,
                      y2: 75.0,
                      color: const Color(0xFF0284C7).withAlpha(25),
                    ),
                  ],
                ),
                titlesData: FlTitlesData(
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      interval: 25,
                      reservedSize: 32,
                      getTitlesWidget: (val, meta) => Text(
                        '${val.toInt()}%',
                        style: const TextStyle(fontSize: 10, color: Colors.black54, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 32,
                      interval: 1,
                      getTitlesWidget: (val, meta) {
                        final idx = val.round();
                        if ((val - idx).abs() > 0.05) return const SizedBox.shrink();
                        if (idx < 0 || idx >= chartDates.length) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            chartDates[idx],
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 8.5,
                              color: Colors.black87,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
                  ),
                  topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                ),
                borderData: FlBorderData(show: false),
                lineTouchData: LineTouchData(
                  enabled: true,
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => const Color(0xFF1E293B),
                    fitInsideHorizontally: true,
                    fitInsideVertically: true,
                    getTooltipItems: (touchedSpots) {
                      return touchedSpots.map((spot) {
                        final idx = spot.x.round();
                        final dateStr = (idx >= 0 && idx < chartDates.length) ? chartDates[idx] : '';
                        return LineTooltipItem(
                          '${spot.y.toStringAsFixed(0)}%\n$dateStr',
                          const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                        );
                      }).toList();
                    },
                  ),
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: List.generate(hums.length, (i) => FlSpot(i.toDouble(), hums[i])),
                    isCurved: hums.length > 1,
                    curveSmoothness: 0.25,
                    preventCurveOverShooting: true,
                    color: const Color(0xFF0284C7),
                    barWidth: 2.4,
                    isStrokeCapRound: true,
                    dotData: FlDotData(
                      show: true,
                      getDotPainter: (spot, percent, barData, index) {
                        final h = spot.y;
                        final isAlert = h >= 85.0;
                        return FlDotCirclePainter(
                          radius: 3.5,
                          color: isAlert ? const Color(0xFFD32F2F) : const Color(0xFF0284C7),
                          strokeWidth: 1.5,
                          strokeColor: Colors.white,
                        );
                      },
                    ),
                    belowBarData: BarAreaData(
                      show: true,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          const Color(0xFF0284C7).withAlpha(45),
                          const Color(0xFF0284C7).withAlpha(5),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ================= ACOUSTIC CARD =================
  Widget _buildAcousticCard() {
    final synced = _syncedHistoryData;
    final acoustics = synced.acoustics;
    final chartDates = synced.dates;

    if (acoustics.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20.0),
        decoration: AppStyles.cardDecoration(),
        child: Column(
          children: [
            const Row(
              children: [
                Icon(Icons.graphic_eq, size: 20, color: AppColors.healthyGreen),
                SizedBox(width: 6),
                Text(
                  'Acoustic Frequency History (Hz)',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Icon(Icons.mic_none_outlined, size: 36, color: Colors.black26),
            const SizedBox(height: 8),
            Text(
              'Awaiting audio stream packets from ${_liveHive.deviceId}...',
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
      );
    }

    final validAcoustics = acoustics.where((a) => a > 0.0).toList();
    final avgHz = validAcoustics.isNotEmpty
        ? (validAcoustics.reduce((a, b) => a + b) / validAcoustics.length).toStringAsFixed(0)
        : (acoustics.isNotEmpty ? acoustics.last.toStringAsFixed(0) : '0');

    final maxVal = acoustics.isNotEmpty ? acoustics.reduce(max) : 260.0;
    final double maxY = max(300.0, ((maxVal / 50).ceil() * 50).toDouble() + 50.0);
    final double yInterval = maxY > 400 ? 100 : 50;

    return Container(
      padding: const EdgeInsets.all(16.0),
      decoration: AppStyles.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.graphic_eq, size: 20, color: AppColors.healthyGreen),
                  SizedBox(width: 6),
                  Text(
                    'Acoustic Frequency History (Hz)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.healthyGreenBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Avg: $avgHz Hz',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.healthyGreen),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(color: AppColors.healthyGreen, shape: BoxShape.circle),
              ),
              const SizedBox(width: 4),
              const Expanded(
                child: Text(
                  'Normal Queenright Hum Zone (80 - 260 Hz • < 80 Hz No Buzz)',
                  style: TextStyle(fontSize: 10, color: Colors.black54, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          _buildScrollableChart(
            dataLength: acoustics.length,
            height: 162,
            chart: LineChart(
              LineChartData(
                minX: acoustics.length <= 1 ? -0.5 : -0.2,
                maxX: acoustics.length <= 1 ? 0.5 : (acoustics.length - 1).toDouble() + 0.2,
                minY: 0,
                maxY: maxY,
                clipData: const FlClipData.none(),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: yInterval,
                  getDrawingHorizontalLine: (value) =>
                      FlLine(color: Colors.black.withAlpha(20), strokeWidth: 1),
                ),
                rangeAnnotations: RangeAnnotations(
                  horizontalRangeAnnotations: [
                    HorizontalRangeAnnotation(
                      y1: 80.0,
                      y2: 260.0,
                      color: const Color(0xFF10B981).withAlpha(25),
                    ),
                  ],
                ),
                extraLinesData: ExtraLinesData(
                  horizontalLines: [
                    HorizontalLine(
                      y: 80.0,
                      color: const Color(0xFFEF4444).withAlpha(150),
                      strokeWidth: 1,
                      dashArray: [3, 3],
                    ),
                  ],
                ),
                titlesData: FlTitlesData(
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      interval: yInterval,
                      reservedSize: 34,
                      getTitlesWidget: (val, meta) => Text(
                        '${val.toInt()}',
                        style: const TextStyle(fontSize: 10, color: Colors.black54, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 32,
                      interval: 1,
                      getTitlesWidget: (val, meta) {
                        final idx = val.round();
                        if ((val - idx).abs() > 0.05) return const SizedBox.shrink();
                        if (idx < 0 || idx >= chartDates.length) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            chartDates[idx],
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 8.5,
                              color: Colors.black87,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
                  ),
                  topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                ),
                borderData: FlBorderData(show: false),
                lineTouchData: LineTouchData(
                  enabled: true,
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => const Color(0xFF1E293B),
                    fitInsideHorizontally: true,
                    fitInsideVertically: true,
                    getTooltipItems: (touchedSpots) {
                      return touchedSpots.map((spot) {
                        final idx = spot.x.round();
                        final dateStr = (idx >= 0 && idx < chartDates.length) ? chartDates[idx] : '';
                        return LineTooltipItem(
                          '${spot.y.toStringAsFixed(0)} Hz\n$dateStr',
                          const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                        );
                      }).toList();
                    },
                  ),
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: List.generate(acoustics.length, (i) => FlSpot(i.toDouble(), acoustics[i])),
                    isCurved: acoustics.length > 1,
                    curveSmoothness: 0.25,
                    preventCurveOverShooting: true,
                    color: const Color(0xFF8B5CF6),
                    barWidth: 2.4,
                    isStrokeCapRound: true,
                    dotData: FlDotData(
                      show: true,
                      getDotPainter: (spot, percent, barData, index) {
                        final hz = spot.y;
                        final isHigh = hz >= 300.0;
                        final isNoBuzz = hz > 0.0 && hz < 80.0;
                        return FlDotCirclePainter(
                          radius: 3.5,
                          color: (isHigh || isNoBuzz) ? const Color(0xFFD32F2F) : const Color(0xFF8B5CF6),
                          strokeWidth: 1.5,
                          strokeColor: Colors.white,
                        );
                      },
                    ),
                    belowBarData: BarAreaData(
                      show: true,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          const Color(0xFF8B5CF6).withAlpha(50),
                          const Color(0xFF8B5CF6).withAlpha(5),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ================= TIMELINE CARD =================
  Widget _buildTimelineCard() {
    final timeline = _liveHive.conditionTimeline.isNotEmpty
        ? _liveHive.conditionTimeline
        : [
            {
              'date': _liveHive.updated,
              'status': _liveHive.conditionLabel,
            }
          ];

    return Container(
      padding: const EdgeInsets.all(16.0),
      decoration: AppStyles.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'AI Queen Condition Timeline',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: timeline.map((item) {
              final status = item['status'] ?? _liveHive.conditionLabel;
              final date = item['date'] ?? _liveHive.updated;
              Color pillBg;
              Color pillText;

              final st = status.toLowerCase();
              if (st.contains('present')) {
                pillBg = AppColors.queenPresentGreenBg;
                pillText = AppColors.queenPresentGreen;
              } else if (st.contains('absent')) {
                pillBg = AppColors.queenAbsentRedBg;
                pillText = AppColors.queenAbsentRed;
              } else if (st.contains('accepted')) {
                pillBg = AppColors.queenAcceptedBlueBg;
                pillText = AppColors.queenAcceptedBlue;
              } else if (st.contains('rejected')) {
                pillBg = AppColors.queenRejectedOrangeBg;
                pillText = AppColors.queenRejectedOrange;
              } else {
                pillBg = const Color(0xFFF0F0F0);
                pillText = Colors.black87;
              }

              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.black12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(date, style: const TextStyle(fontSize: 11, color: Colors.black54, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: pillBg,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        status,
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: pillText),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  // ================= TABULAR ACTIVITY & INCIDENT REPORT CARD =================
  Widget _buildTabularReportCard() {
    final synced = _syncedHistoryData;
    final len = [
      synced.reportDates.length,
      synced.temps.length,
      synced.hums.length,
      synced.acoustics.length,
    ].reduce(min);

    final allRows = <({
      String when,
      double temp,
      double hum,
      int freq,
      String status,
      bool isIncident,
      String summary,
    })>[];

    for (int i = len - 1; i >= 0; i--) {
      final freq = synced.acoustics[i].round();
      final temp = synced.temps[i];
      final hum = synced.hums[i];
      final when = synced.reportDates[i];
      final ev = ExportService.buildEventSummary(
        deviceId: _liveHive.deviceId,
        dateLabel: when,
        temp: temp,
        hum: hum,
        freqHz: freq,
      );
      allRows.add((
        when: when,
        temp: temp,
        hum: hum,
        freq: freq,
        status: ev.status,
        isIncident: ev.isIncident,
        summary: ev.summary,
      ));
    }

    final displayRows = _showIncidentsOnly
        ? allRows.where((r) => r.isIncident).toList()
        : allRows;

    return Container(
      padding: const EdgeInsets.all(16.0),
      decoration: AppStyles.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Tabular Activity & Incident Report',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.black),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Swipe table horizontally to inspect full summaries',
                      style: TextStyle(fontSize: 11, color: Colors.black54),
                    ),
                  ],
                ),
              ),
              ToggleButtons(
                isSelected: [!_showIncidentsOnly, _showIncidentsOnly],
                onPressed: (idx) => setState(() => _showIncidentsOnly = idx == 1),
                borderRadius: BorderRadius.circular(8),
                constraints: const BoxConstraints(minHeight: 28, minWidth: 52),
                selectedColor: Colors.white,
                fillColor: _showIncidentsOnly ? AppColors.queenAbsentRed : Colors.black87,
                color: Colors.black87,
                textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                children: const [
                  Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('All')),
                  Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('Alerts')),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (displayRows.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'No matching telemetry events recorded yet.',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowHeight: 36,
                dataRowMinHeight: 40,
                dataRowMaxHeight: 62,
                columnSpacing: 16,
                headingRowColor: WidgetStateProperty.all(const Color(0xFFF6F6F6)),
                columns: const [
                  DataColumn(label: Text('Date & Time', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800))),
                  DataColumn(label: Text('Temp', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800))),
                  DataColumn(label: Text('RH', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800))),
                  DataColumn(label: Text('Pitch', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800))),
                  DataColumn(label: Text('Status', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800))),
                  DataColumn(label: Text('Event Summary', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800))),
                ],
                rows: displayRows.take(25).map((row) {
                  final stLower = row.status.toLowerCase();
                  final Color pillBg;
                  final Color pillText;
                  if (stLower.contains('absent') || stLower.contains('no buzz')) {
                    pillBg = AppColors.queenAbsentRedBg;
                    pillText = AppColors.queenAbsentRed;
                  } else if (stLower.contains('rejected')) {
                    pillBg = AppColors.queenRejectedOrangeBg;
                    pillText = AppColors.queenRejectedOrange;
                  } else if (stLower.contains('accepted')) {
                    pillBg = AppColors.queenAcceptedBlueBg;
                    pillText = AppColors.queenAcceptedBlue;
                  } else {
                    pillBg = AppColors.queenPresentGreenBg;
                    pillText = AppColors.queenPresentGreen;
                  }
                  return DataRow(cells: [
                    DataCell(Text(row.when, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
                    DataCell(Text('${row.temp.toStringAsFixed(1)}°C', style: const TextStyle(fontSize: 11))),
                    DataCell(Text('${row.hum.toStringAsFixed(1)}%', style: const TextStyle(fontSize: 11))),
                    DataCell(Text('${row.freq} Hz', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF6A1B9A)))),
                    DataCell(
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(color: pillBg, borderRadius: BorderRadius.circular(6)),
                        child: Text(row.status, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: pillText)),
                      ),
                    ),
                    DataCell(
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: Text(
                          row.summary,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: Colors.black87),
                        ),
                      ),
                    ),
                  ]);
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }
}
