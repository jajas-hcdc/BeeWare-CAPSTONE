import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/hive_data.dart';
import '../services/hive_service.dart';
import '../services/user_profile_service.dart';
import '../theme/app_theme.dart';
import '../widgets/beehive_icon.dart';
import 'hive_detail_screen.dart';
import 'hive_management_screen.dart';
import 'node_detection_screen.dart';
import 'qr_hive_scanner_screen.dart';

class HivesScreen extends StatefulWidget {
  const HivesScreen({super.key});

  @override
  State<HivesScreen> createState() => _HivesScreenState();
}

class _HivesScreenState extends State<HivesScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  void _showAddHiveOptions() {
    if (!UserProfileService().isAdminOrOwner) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hive registration is restricted to Apiary Admins and Owners.'),
          backgroundColor: Colors.black87,
        ),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final detectedCount = HiveService().unpairedNodes.length;

        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),

              const Text(
                'Add New Hive',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w900,
                  color: Colors.black,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Choose how you would like to connect your BeeWare node.',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 18),

              // Option 1: Live Node Detection Phase
              InkWell(
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const NodeDetectionScreen()),
                  );
                },
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFDE7),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: const Color(0xFFFFD54F), width: 1.5),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFCC00),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.sensors_rounded, color: Colors.black, size: 26),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Text(
                                  'Auto-Detect Online Node',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.black,
                                  ),
                                ),
                                if (detectedCount > 0) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF2E7D32),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '$detectedCount New',
                                      style: const TextStyle(
                                        fontSize: 9,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 3),
                            const Text(
                              'Detection phase for active ESP32 nodes transmitting over Wi-Fi.',
                              style: TextStyle(fontSize: 11, color: Colors.black87),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: Colors.black45),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Option 2: Scan QR Code Sticker
              InkWell(
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const QrHiveScannerScreen()),
                  );
                },
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.black12, width: 1.5),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF5F5F5),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.qr_code_scanner_rounded, color: Colors.black, size: 26),
                      ),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Scan Hive QR Sticker',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w900,
                                color: Colors.black,
                              ),
                            ),
                            SizedBox(height: 3),
                            Text(
                              'Point phone camera at the physical QR sticker on the hive box.',
                              style: TextStyle(fontSize: 11, color: Colors.black54),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: Colors.black45),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: HiveService(),
      builder: (context, child) {
        final allHives = HiveService().hives;
        final filteredHives = allHives.where((h) {
          final clean = h.acoustic.trim().toLowerCase();
          final isNoBuzz = clean == '0' ||
              clean == '0 hz' ||
              clean.startsWith('0 ') ||
              h.acousticStatus.toLowerCase().contains('not detected');
          final displayCondition = isNoBuzz ? 'No Buzz Detected' : h.conditionLabel;
          return h.name.toLowerCase().contains(_searchQuery.toLowerCase()) ||
              h.location.toLowerCase().contains(_searchQuery.toLowerCase()) ||
              h.notes.toLowerCase().contains(_searchQuery.toLowerCase()) ||
              h.conditionLabel.toLowerCase().contains(_searchQuery.toLowerCase()) ||
              displayCondition.toLowerCase().contains(_searchQuery.toLowerCase());
        }).toList();

        return Scaffold(
          backgroundColor: AppColors.screenYellow,
          appBar: PreferredSize(
            preferredSize: const Size.fromHeight(60),
            child: Container(
              color: Colors.white,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'My Hives',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                          color: Colors.black,
                        ),
                      ),
                      AnimatedBuilder(
                        animation: UserProfileService(),
                        builder: (context, _) {
                          final canAddHive = UserProfileService().isAdminOrOwner;
                          return Row(
                            children: [
                              if (canAddHive)
                                IconButton(
                                  icon: HiveService().unpairedNodes.isNotEmpty
                                      ? Badge(
                                          label: Text(
                                            '${HiveService().unpairedNodes.length}',
                                            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                                          ),
                                          backgroundColor: const Color(0xFF2E7D32),
                                          child: const Icon(Icons.add, color: Colors.black, size: 28),
                                        )
                                      : const Icon(Icons.add, color: Colors.black, size: 28),
                                  onPressed: _showAddHiveOptions,
                                ),
                              IconButton(
                                icon: const Icon(Icons.menu, color: Colors.black, size: 26),
                                onPressed: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (context) => const HiveManagementScreen(),
                                    ),
                                  );
                                },
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          body: Column(
            children: [
              // Search Bar
              Padding(
                padding: const EdgeInsets.fromLTRB(16.0, 14.0, 16.0, 8.0),
                child: Container(
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.black, width: 1.2),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.search, color: Colors.black87, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          onChanged: (val) => setState(() => _searchQuery = val),
                          style: const TextStyle(fontSize: 13, color: Colors.black),
                          decoration: const InputDecoration(
                            hintText: 'Search hive..',
                            hintStyle: TextStyle(color: Color(0xFF9E9E9E), fontSize: 13),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                      ),
                      if (_searchQuery.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            _searchController.clear();
                            setState(() => _searchQuery = '');
                          },
                          child: const Icon(Icons.clear, color: Colors.black54, size: 18),
                        ),
                    ],
                  ),
                ),
              ),

              // Content: Empty State vs List
              Expanded(
                child: filteredHives.isEmpty
                    ? _buildEmptyState(context)
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                        itemCount: filteredHives.length,
                        itemBuilder: (context, index) {
                          final hive = filteredHives[index];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 12.0),
                            child: _buildHiveCard(context, hive),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Big yellow beehive outline illustration
            Container(
              width: 140,
              height: 140,
              decoration: BoxDecoration(
                color: const Color(0x80FFF0B3),
                shape: BoxShape.circle,
              ),
              child: const Center(
                child: BeehiveIcon(
                  size: 72,
                  roofColor: Color(0xFFFFE082),
                  bodyColor: Color(0xFFFFF9C4),
                  outlineColor: Color(0xFFE6A800),
                ),
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              'No Hive Yet',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: Colors.black,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Add your first hive to start\nmonitoring your colonies.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: Colors.black87,
                height: 1.3,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHiveCard(BuildContext context, HiveData hive) {
    final isNoBuzz = hive.isNoBuzzDetected;
    final conditionText = hive.isLowFreqNoBuzz
        ? 'No Buzz Detected (${hive.acoustic})'
        : (isNoBuzz ? 'No Buzz Detected' : hive.conditionLabel);
    final conditionBgColor = isNoBuzz ? const Color(0xFFFFEBEE) : hive.labelBgColor;
    final conditionTextColor = isNoBuzz
        ? const Color(0xFFC62828)
        : (hive.labelColor == Colors.grey ? Colors.black87 : hive.labelColor);
    final confidenceText = hive.isAcousticNotDetected ? '0%' : '${hive.confidence}%';
    final confidenceColor = isNoBuzz ? const Color(0xFFD32F2F) : Colors.black;

    return GestureDetector(
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (context) => HiveDetailScreen(hive: hive),
          ),
        );
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        _showHiveLocationAndNoteDialog(context, hive);
      },
      child: Container(
        padding: const EdgeInsets.all(12.0),
        decoration: AppStyles.cardDecoration(borderRadius: BorderRadius.circular(16)),
        child: Row(
          children: [
            // Hive graphic
            const BeehiveIcon(size: 42),
            const SizedBox(width: 12),

            // Hive info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hive.name,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      color: Colors.black,
                    ),
                  ),
                  const SizedBox(height: 4),
                  // Condition status badge
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: conditionBgColor,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      conditionText,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: conditionTextColor,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.calendar_today_outlined, size: 12, color: Colors.black54),
                      const SizedBox(width: 4),
                      Text(
                        'Updated: ${hive.updated}',
                        style: const TextStyle(fontSize: 10, color: Colors.black54),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // AI Confidence & Signal
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const Text(
                  'AI Confidence',
                  style: TextStyle(fontSize: 10, color: Colors.black54),
                ),
                const SizedBox(height: 2),
                Text(
                  confidenceText,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: confidenceColor,
                  ),
                ),
                const SizedBox(height: 6),
                _buildSignalBars(hive.signalBars),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showHiveLocationAndNoteDialog(BuildContext context, HiveData hive) {
    final locationController = TextEditingController(text: hive.location);
    final noteController = TextEditingController(text: hive.notes);
    bool isEditing = false;

    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final latestHive = HiveService().getHiveById(hive.id) ?? hive;
            final displayLocation = latestHive.location.trim();
            final displayNote = latestHive.notes.trim();

            return Dialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: const BorderSide(color: Colors.black, width: 1.6),
              ),
              insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Header: Beehive Icon + Name + Device ID + Close
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF9C4),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.black, width: 1.1),
                          ),
                          child: const BeehiveIcon(size: 30),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                latestHive.name,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.black,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Node ID: ${latestHive.deviceId}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.black54,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.black54, size: 22),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: () => Navigator.pop(dialogCtx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    if (!isEditing) ...[
                      // Hive Location Box
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFDE7),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFFFD54F), width: 1.4),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(7),
                              decoration: BoxDecoration(
                                color: AppColors.primaryYellow,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.black, width: 1),
                              ),
                              child: const Icon(
                                Icons.location_on_rounded,
                                color: Colors.black,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'HIVE LOCATION',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.8,
                                      color: Colors.black54,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    displayLocation.isNotEmpty
                                        ? displayLocation
                                        : 'No location set yet',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: displayLocation.isNotEmpty
                                          ? FontWeight.w800
                                          : FontWeight.w500,
                                      fontStyle: displayLocation.isNotEmpty
                                          ? FontStyle.normal
                                          : FontStyle.italic,
                                      color: displayLocation.isNotEmpty
                                          ? Colors.black
                                          : Colors.black45,
                                      height: 1.3,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Note Box (beneath Location)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFAFAFA),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.black12, width: 1.2),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(7),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.black26, width: 1),
                              ),
                              child: const Icon(
                                Icons.sticky_note_2_outlined,
                                color: Colors.black87,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'NOTE',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.8,
                                      color: Colors.black54,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    displayNote.isNotEmpty ? displayNote : 'No note added yet',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: displayNote.isNotEmpty
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      fontStyle: displayNote.isNotEmpty
                                          ? FontStyle.normal
                                          : FontStyle.italic,
                                      color: displayNote.isNotEmpty
                                          ? Colors.black87
                                          : Colors.black45,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),

                      // Action Buttons
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.black,
                                side: const BorderSide(color: Colors.black, width: 1.2),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              icon: const Icon(Icons.edit_location_alt_outlined, size: 18),
                              label: const Text(
                                'Edit',
                                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                              ),
                              onPressed: () {
                                locationController.text = latestHive.location;
                                noteController.text = latestHive.notes;
                                setDialogState(() => isEditing = true);
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.primaryYellow,
                                foregroundColor: Colors.black,
                                elevation: 0,
                                side: const BorderSide(color: Colors.black, width: 1.2),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              onPressed: () => Navigator.pop(dialogCtx),
                              child: const Text(
                                'Close',
                                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      // Inline Quick-Edit Form for Location & Note
                      const Text(
                        'Hive Location',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.black),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: locationController,
                        style: const TextStyle(fontSize: 13.5, color: Colors.black, fontWeight: FontWeight.w600),
                        decoration: AppStyles.inputDecoration(
                          hintText: 'e.g. Row 2, North Orchard - Honea Bee Farm',
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Note',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.black),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: noteController,
                        maxLines: 3,
                        style: const TextStyle(fontSize: 13.5, color: Colors.black),
                        decoration: AppStyles.inputDecoration(
                          hintText: 'Add a note about this hive...',
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.black87,
                                side: const BorderSide(color: Colors.black45, width: 1.2),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              onPressed: () => setDialogState(() => isEditing = false),
                              child: const Text(
                                'Cancel',
                                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.primaryYellow,
                                foregroundColor: Colors.black,
                                elevation: 0,
                                side: const BorderSide(color: Colors.black, width: 1.2),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              onPressed: () {
                                final updated = latestHive.copyWith(
                                  location: locationController.text.trim(),
                                  notes: noteController.text.trim(),
                                );
                                HiveService().updateHive(updated);
                                setDialogState(() => isEditing = false);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Hive location and note updated!'),
                                    backgroundColor: Colors.black87,
                                    duration: Duration(seconds: 2),
                                  ),
                                );
                              },
                              child: const Text(
                                'Save',
                                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      locationController.dispose();
      noteController.dispose();
    });
  }

  Widget _buildSignalBars(int bars) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(4, (index) {
        final isActive = index < bars;
        final barHeight = 4.0 + (index * 3.0);
        return Container(
          width: 3,
          height: barHeight,
          margin: const EdgeInsets.only(left: 2),
          decoration: BoxDecoration(
            color: isActive ? AppColors.healthyGreen : const Color(0xFFE0E0E0),
            borderRadius: BorderRadius.circular(1),
          ),
        );
      }),
    );
  }
}
