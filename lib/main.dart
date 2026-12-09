import 'dart:async';
import 'dart:io' show Platform;
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/hive_data.dart';
import 'screens/home_screen.dart';
import 'screens/hives_screen.dart';
import 'screens/alerts_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/hive_detail_screen.dart';
import 'services/firebase_service.dart';
import 'services/hive_service.dart';
import 'services/alert_service.dart';
import 'services/notification_service.dart';
import 'services/user_profile_service.dart';
import 'services/auth_service.dart';
import 'services/connectivity_service.dart';
import 'services/backend_service.dart';
import 'services/model_service.dart';
import 'screens/login_screen.dart';
import 'screens/offline_screen.dart';
import 'theme/app_theme.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await FirebaseService.initialize();
  try {
    final prefs = await SharedPreferences.getInstance();
    final pushEnabled = prefs.getBool('beeware_push_notifications_enabled') ?? true;
    if (!pushEnabled) return;
  } catch (_) {}
  debugPrint('FCM background message received: ${message.messageId}');
  if (message.notification == null && message.data.isNotEmpty) {
    final title = (message.data['title'] ?? '🐝 BeeWare Alert').toString();
    final body = (message.data['message'] ?? 'Anomaly detected in hive telemetry.').toString();
    final category = (message.data['category'] ?? '').toString().toLowerCase();
    final queenStatus = (message.data['queenStatus'] ?? '').toString().toLowerCase();
    final combined = '$category $queenStatus $title $body'.toLowerCase();
    // On Android, native BeeWareMessagingService already displays the Queen Absent Alert
    // screen overlay + looping siren without opening the app.
    if (!kIsWeb &&
        Platform.isAndroid &&
        (category == 'queen_absent' ||
            combined.contains('absent') ||
            combined.contains('queenless'))) {
      return;
    }
    final dataTemp = double.tryParse((message.data['temperature'] ?? '').toString());
    final dataHum = double.tryParse((message.data['humidity'] ?? '').toString().replaceAll('%', '').trim());
    if (title.toLowerCase().contains('low temp') && dataTemp != null && dataTemp > 25.0) {
      return;
    }
    if (title.toLowerCase().contains('high temp') && dataTemp != null && dataTemp < 85.0) {
      return;
    }
    if (title.toLowerCase().contains('high hum') && dataHum != null && dataHum < 85.0) {
      return;
    }
    await NotificationService().initialize();
    await NotificationService().showNotification(
      title: title,
      body: body,
      payload: message.data['hiveId'] ?? message.data['deviceId'],
      severity: message.data['severity'],
      allowSystemPush: true,
      allowInAppBanner: false,
    );
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FirebaseService.initialize();
  FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
  await NotificationService().initialize();
  FirebaseService().initializeFCM();
  await UserProfileService().initialize();
  try {
    await ModelService().initialize();
  } catch (e) {
    debugPrint('ℹ️ TFLite model pre-load skipped: $e');
  }

  // Wake up Render backend if sleeping on free tier
  BackendService().wakeUpBackend();

  // Listen to foreground FCM messages dispatched by Render backend
  FirebaseMessaging.onMessage.listen((RemoteMessage message) {
    debugPrint('📱 [BeeWare] Foreground FCM message received from Render: ${message.messageId}');
    if (!AlertService().pushEnabled && !AlertService().alertsEnabled) return;
    final title = message.notification?.title ?? message.data['title'] ?? '🐝 BeeWare Alert';
    final body = message.notification?.body ?? message.data['message'] ?? 'Anomaly detected in hive telemetry.';
    final dataTemp = double.tryParse((message.data['temperature'] ?? '').toString());
    final dataHum = double.tryParse((message.data['humidity'] ?? '').toString().replaceAll('%', '').trim());
    if (title.toString().toLowerCase().contains('low temp') && dataTemp != null && dataTemp > 25.0) {
      debugPrint('🔕 [BeeWare] Ignored FCM low-temp alert above 25.0°C ($dataTemp°C)');
      return;
    }
    if (title.toString().toLowerCase().contains('high temp') && dataTemp != null && dataTemp < 85.0) {
      debugPrint('🔕 [BeeWare] Ignored FCM high-temp alert below 85.0°C ($dataTemp°C)');
      return;
    }
    if (title.toString().toLowerCase().contains('high hum') && dataHum != null && dataHum < 85.0) {
      debugPrint('🔕 [BeeWare] Ignored FCM high-humidity alert below 85% ($dataHum%)');
      return;
    }
    String? targetDevice = (message.data['deviceId'] ?? message.data['hiveId'])?.toString();
    if (targetDevice == null || targetDevice.isEmpty) {
      final match = RegExp(r'BW-[A-Za-z0-9-]+').firstMatch('$title $body');
      targetDevice = match?.group(0);
    }
    // Ignore FCM push notifications when the ESP32 device is unplugged or offline
    if (targetDevice == null || !HiveService().isDeviceActivelyOnline(targetDevice)) {
      debugPrint('🔕 [BeeWare] Ignored FCM notification for unplugged/offline device: $targetDevice');
      return;
    }
    // Discard delayed Queen Absent FCM pushes that arrive after live telemetry already recovered to Queen Present
    final isFcmQueenAbsent = (message.data['category']?.toString().toLowerCase() == 'queen_absent') ||
        (title.toString().toLowerCase().contains('absent') &&
            !title.toString().toLowerCase().contains('temp') &&
            !title.toString().toLowerCase().contains('hum') &&
            !title.toString().toLowerCase().contains('0 hz'));
    if (isFcmQueenAbsent) {
      final liveHive = HiveService().getHiveByDeviceId(targetDevice);
      final int sentMs = message.sentTime?.millisecondsSinceEpoch ?? 0;
      if (liveHive != null &&
          !liveHive.queenAbsentDetected &&
          liveHive.conditionLabel == 'Queen Present' &&
          sentMs > 0 &&
          (liveHive.lastAudioCreatedAt ?? 0) > sentMs) {
        debugPrint('🔕 [BeeWare] Ignored stale Queen Absent FCM echo superseded by newer Queen Present reading ($targetDevice)');
        return;
      }
    }
    NotificationService().showNotification(
      title: title,
      body: body,
      payload: targetDevice,
      severity: message.data['severity'],
      allowSystemPush: AlertService().pushEnabled,
      allowInAppBanner: AlertService().alertsEnabled,
    );
  });

  runApp(const BeeWareApp());
}

class BeeWareApp extends StatelessWidget {
  const BeeWareApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      title: 'BeeWare',
      theme: ThemeData(
        useMaterial3: false,
        primaryColor: AppColors.primaryYellow,
        scaffoldBackgroundColor: AppColors.screenYellow,
        colorScheme: ColorScheme.fromSwatch().copyWith(
          primary: AppColors.primaryYellow,
          secondary: Colors.black,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black,
          elevation: 0,
          titleTextStyle: TextStyle(
            color: Colors.black,
            fontSize: 20,
            fontWeight: FontWeight.w900,
          ),
          iconTheme: IconThemeData(color: Colors.black),
        ),
        fontFamily: 'Roboto',
      ),
      debugShowCheckedModeBanner: false,
      home: const AuthGate(),
      routes: {
        HiveDetailScreen.routeName: (context) => const HiveDetailScreen(),
      },
    );
  }
}

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: AuthService().authStateChanges(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: AppColors.screenYellow,
            body: Center(
              child: CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(Colors.black),
              ),
            ),
          );
        }

        final user = snapshot.data;
        if (user == null || user.isAnonymous) {
          return AnimatedBuilder(
            animation: ConnectivityService(),
            builder: (context, _) {
              if (!ConnectivityService().isOnline) {
                return const OfflineScreen();
              }
              return const LoginScreen();
            },
          );
        }

        // Logged in user: display MainNavigation with cached data and dynamic offline banners
        return const MainNavigation();
      },
    );
  }
}

class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key});

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation> {
  int _selectedIndex = 0;
  late final PageController _pageController;
  StreamSubscription? _msgOpenedSub;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _selectedIndex);

    // Start HTTP polling for live ESP32 SQLite telemetry (30s interval to conserve data & battery)
    BackendService().startTelemetryPolling(interval: const Duration(seconds: 30));

    // Clear any stale MaterialBanner & prompt alert permissions on fresh install/update
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.hideCurrentMaterialBanner();
        _checkAndPromptAlertPermissionsOnInstallOrUpdate();
      }
    });

    // 2. Tapped notification from background state
    _msgOpenedSub = FirebaseService().onMessageOpenedAppStream.listen((message) {
      if (mounted) {
        final hiveId = message.data['hiveId'] as String?;
        _navigateToHive(hiveId);
      }
    });

    // 3. Tapped notification from terminated state
    try {
      FirebaseMessaging.instance.getInitialMessage().then((message) {
        if (message != null && mounted) {
          final hiveId = message.data['hiveId'] as String?;
          _navigateToHive(hiveId);
        }
      });
    } catch (_) {}
  }

  @override
  void reassemble() {
    super.reassemble();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.hideCurrentMaterialBanner();
      }
    });
  }

  @override
  void dispose() {
    BackendService().stopTelemetryPolling();
    _pageController.dispose();
    _msgOpenedSub?.cancel();
    super.dispose();
  }

  Future<void> _checkAndPromptAlertPermissionsOnInstallOrUpdate() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      // Wait briefly so Android's system notification dialog finishes cleanly first
      await Future.delayed(const Duration(milliseconds: 900));
      if (!mounted) return;

      // Ensure Android 13+ notification permission is requested
      await NotificationService().requestNotificationPermission();

      // Check if "Display over other apps" is already granted
      final canDraw = await NotificationService().canDrawEmergencyOverlay();
      if (canDraw || !mounted) return;

      // Trigger once per fresh install or APK update (using Android PackageInfo.lastUpdateTime)
      final lastUpdateMs = await NotificationService().getAppLastUpdateTime();
      final prefs = await SharedPreferences.getInstance();
      final lastPromptedMs = prefs.getInt('beeware_overlay_prompt_last_update_ms') ?? -1;
      if (lastUpdateMs > 0 && lastPromptedMs == lastUpdateMs) return;

      await prefs.setInt('beeware_overlay_prompt_last_update_ms', lastUpdateMs);
      if (!mounted) return;

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Colors.black, width: 1.6),
          ),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFEBEE),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFD32F2F), width: 1.2),
                ),
                child: const Icon(
                  Icons.campaign_rounded,
                  color: Color(0xFFD32F2F),
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Enable Queen Absent Alert Pop-Up',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: Colors.black,
                  ),
                ),
              ),
            ],
          ),
          content: const Text(
            'Allow "Display over other apps" for BeeWare so critical Queen Absent Alerts automatically pop up on your screen with the alarm siren—even when the app is closed.',
            style: TextStyle(
              fontSize: 13.5,
              color: Colors.black87,
              height: 1.4,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text(
                'Later',
                style: TextStyle(color: Colors.black54, fontWeight: FontWeight.w700),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryYellow,
                foregroundColor: Colors.black,
                elevation: 0,
                side: const BorderSide(color: Colors.black, width: 1.2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () {
                Navigator.pop(dialogCtx);
                NotificationService().requestEmergencyOverlayPermission();
              },
              child: const Text(
                'Allow Now',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
      );
    } catch (e) {
      debugPrint('Permission prompt skipped: $e');
    }
  }

  void _navigateToHive(String? hiveId) {
    final hives = HiveService().hives;
    if (hives.isEmpty) {
      _onTap(1);
      return;
    }

    HiveData target = hives.first;
    if (hiveId != null && hiveId.isNotEmpty) {
      try {
        target = hives.firstWhere(
          (h) => h.id == hiveId || h.deviceId == hiveId || h.name.toLowerCase() == hiveId.toLowerCase(),
        );
      } catch (_) {
        target = hives.first;
      }
    }

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => HiveDetailScreen(hive: target, initialTab: 2),
      ),
    );
  }

  void _onTap(int index) {
    if (_selectedIndex != index) {
      setState(() {
        _selectedIndex = index;
      });
      _pageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeInOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final screens = <Widget>[
      HomeScreen(onOpenAlerts: () => _onTap(2)),
      const HivesScreen(),
      const AlertsScreen(),
      const SettingsScreen(),
    ];

    return Scaffold(
      body: PageView(
        controller: _pageController,
        onPageChanged: (index) {
          setState(() {
            _selectedIndex = index;
          });
        },
        children: screens,
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(
            top: BorderSide(color: Colors.black12, width: 1.0),
          ),
        ),
        child: SafeArea(
          child: SizedBox(
            height: 58,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _buildNavItem(
                  index: 0,
                  label: 'Home',
                  icon: Icons.emoji_nature,
                  selectedIcon: Icons.emoji_nature,
                ),
                _buildNavItem(
                  index: 1,
                  label: 'Hives',
                  icon: Icons.inventory_2_outlined,
                  selectedIcon: Icons.inventory_2,
                ),
                _buildNavItem(
                  index: 2,
                  label: 'Alerts',
                  icon: Icons.notifications_none,
                  selectedIcon: Icons.notifications,
                  hasAlertBadge: true,
                ),
                _buildNavItem(
                  index: 3,
                  label: 'Settings',
                  icon: Icons.settings_outlined,
                  selectedIcon: Icons.settings,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNavItem({
    required int index,
    required String label,
    required IconData icon,
    required IconData selectedIcon,
    bool hasAlertBadge = false,
  }) {
    final isSelected = _selectedIndex == index;
    final color = isSelected ? const Color(0xFFF5A623) : Colors.black87;

    return Expanded(
      child: InkWell(
        onTap: () => _onTap(index),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  isSelected ? selectedIcon : icon,
                  color: color,
                  size: 24,
                ),
                if (hasAlertBadge)
                  AnimatedBuilder(
                    animation: AlertService(),
                    builder: (context, child) {
                      final count = AlertService().alerts.length;
                      if (count <= 0) return const SizedBox.shrink();
                      return Positioned(
                        right: -6,
                        top: -4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: Colors.red,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.white, width: 1.2),
                          ),
                          constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                          child: Text(
                            count > 99 ? '99+' : '$count',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
