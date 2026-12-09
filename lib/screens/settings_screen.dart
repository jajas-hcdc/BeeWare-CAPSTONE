import 'dart:io';
import 'package:flutter/material.dart';
import '../services/app_update_service.dart';
import '../services/auth_service.dart';
import '../services/user_profile_service.dart';
import '../theme/app_theme.dart';
import 'change_password_screen.dart';
import 'notification_settings_screen.dart';
import 'about_screen.dart';
import 'logout_screen.dart';
import 'user_profile_screen.dart';
import 'user_guide_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _selectedLanguage = 'English';

  @override
  Widget build(BuildContext context) {
    final user = AuthService().currentUser;
    final email = user?.email ?? 'Thebeekeeper@example.com';

    return Scaffold(
      backgroundColor: AppColors.screenYellow,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(60),
        child: Container(
          color: Colors.white,
          child: const SafeArea(
            bottom: false,
            child: Center(
              child: Text(
                'Settings',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: Colors.black,
                ),
              ),
            ),
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Profile header card with live avatar & nickname sync
            AnimatedBuilder(
              animation: UserProfileService(),
              builder: (context, child) {
                final nick = UserProfileService().nickname.trim();
                final displayName = nick.isNotEmpty ? nick : (user?.displayName ?? 'The Beekeeper');
                final avatar = UserProfileService().selectedAvatar;
                final customPath = UserProfileService().customImagePath;

                return GestureDetector(
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (context) => const UserProfileScreen()),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.all(16.0),
                    decoration: AppStyles.cardDecoration(borderRadius: BorderRadius.circular(16)),
                    child: Row(
                      children: [
                        Container(
                          width: 58,
                          height: 58,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white,
                            border: Border.all(color: Colors.black, width: 1.8),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withAlpha(20),
                                offset: const Offset(0, 2),
                                blurRadius: 4,
                              ),
                            ],
                          ),
                          child: Center(
                            child: _buildProfileAvatar(avatar, customPath),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                displayName,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.black,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                email,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.black54,
                                  fontWeight: FontWeight.w500,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right, color: Colors.black45, size: 22),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 14),

            // Settings Options List
            // 1. Change password (moved from Management to top of Notification Settings)
            _settingsTile(
              context: context,
              icon: Icons.lock_outline,
              title: 'Change password',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (context) => const ChangePasswordScreen()),
                );
              },
            ),
            const SizedBox(height: 10),

            // 2. Notification Settings
            _settingsTile(
              context: context,
              icon: Icons.notifications_none,
              title: 'Notification Settings',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (context) => const NotificationSettingsScreen()),
                );
              },
            ),
            const SizedBox(height: 10),

            // 3. App User Guide & Tutorials
            _settingsTile(
              context: context,
              icon: Icons.menu_book_outlined,
              title: 'App User Guide & Tutorials',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (context) => const UserGuideScreen()),
                );
              },
            ),
            const SizedBox(height: 10),

            // 4. Language
            _settingsTile(
              context: context,
              icon: Icons.language,
              title: 'Language',
              trailingText: _selectedLanguage,
              onTap: () => _showLanguageBottomSheet(context),
            ),
            const SizedBox(height: 10),

            // 5. Check for Updates (below Language)
            _settingsTile(
              context: context,
              icon: Icons.system_update_outlined,
              title: 'Check for Updates',
              trailingText: 'v${AppUpdateService.currentVersion}',
              onTap: () => _showCheckForUpdatesDialog(context),
            ),
            const SizedBox(height: 10),

            // 6. About BeeWare
            _settingsTile(
              context: context,
              icon: Icons.info_outline,
              title: 'About BeeWare',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (context) => const AboutBeeWareScreen()),
                );
              },
            ),
            const SizedBox(height: 20),

            // Log out button
            GestureDetector(
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (context) => const LogoutScreen()),
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 8.0),
                child: Row(
                  children: const [
                    Icon(Icons.logout, color: Colors.red, size: 22),
                    SizedBox(width: 8),
                    Text(
                      'Log out',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.red,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileAvatar(String key, String? customPath) {
    if (key == 'custom' && customPath != null && File(customPath).existsSync()) {
      return ClipOval(
        child: Image.file(
          File(customPath),
          width: 54,
          height: 54,
          fit: BoxFit.cover,
        ),
      );
    }
    switch (key) {
      case 'mascot':
        return ClipOval(
          child: Image.asset(
            'assets/images/bee_mascot_large.png',
            width: 44,
            height: 44,
            fit: BoxFit.contain,
          ),
        );
      case 'bee':
        return ClipOval(
          child: Image.asset(
            'assets/images/bee_icon.png',
            width: 40,
            height: 40,
            fit: BoxFit.contain,
          ),
        );
      case 'farmer':
        return const Icon(Icons.agriculture_rounded, size: 34, color: Colors.black);
      case 'male':
        return const Icon(Icons.face_rounded, size: 36, color: Colors.black);
      case 'female':
        return const Icon(Icons.face_3_rounded, size: 36, color: Colors.black);
      default:
        return const Icon(Icons.person_outline, size: 34, color: Colors.black);
    }
  }

  void _showLanguageBottomSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final languages = ['English'];
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20.0, horizontal: 20.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Select Language',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: Colors.black,
                  ),
                ),
                const SizedBox(height: 14),
                ...languages.map((lang) {
                  final isSelected = lang == _selectedLanguage;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      lang,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500,
                        color: Colors.black,
                      ),
                    ),
                    trailing: isSelected
                        ? const Icon(Icons.check_circle, color: Colors.black)
                        : const Icon(Icons.circle_outlined, color: Colors.black26),
                    onTap: () {
                      setState(() {
                        _selectedLanguage = lang;
                      });
                      Navigator.of(ctx).pop();
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showCheckForUpdatesDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return _CheckForUpdatesDialogContent(
              onClose: () => Navigator.of(dialogCtx).pop(),
            );
          },
        );
      },
    );
  }

  Widget _settingsTile({
    required BuildContext context,
    required IconData icon,
    required String title,
    String? trailingText,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 14.0),
        decoration: AppStyles.cardDecoration(borderRadius: BorderRadius.circular(16)),
        child: Row(
          children: [
            Icon(icon, color: Colors.black, size: 22),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Colors.black,
                ),
              ),
            ),
            if (trailingText != null) ...[
              Text(
                trailingText,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.black54,
                ),
              ),
              const SizedBox(width: 6),
            ],
            const Icon(Icons.chevron_right, color: Colors.black, size: 22),
          ],
        ),
      ),
    );
  }
}

class _CheckForUpdatesDialogContent extends StatefulWidget {
  final VoidCallback onClose;

  const _CheckForUpdatesDialogContent({required this.onClose});

  @override
  State<_CheckForUpdatesDialogContent> createState() =>
      _CheckForUpdatesDialogContentState();
}

class _CheckForUpdatesDialogContentState
    extends State<_CheckForUpdatesDialogContent> {
  bool _isChecking = true;
  bool _isDownloading = false;
  bool _downloadCancelled = false;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  String? _downloadedApkPath;
  String? _downloadError;
  String? _installStatusMessage;
  AppUpdateCheckResult? _result;

  @override
  void initState() {
    super.initState();
    _runCheck();
  }

  Future<void> _runCheck() async {
    setState(() {
      _isChecking = true;
      _isDownloading = false;
      _downloadError = null;
      _installStatusMessage = null;
      _result = null;
    });
    final res = await AppUpdateService.checkForUpdates();
    if (mounted) {
      setState(() {
        _isChecking = false;
        _result = res;
      });
    }
  }

  Future<void> _startInAppDownload(String downloadUrl) async {
    setState(() {
      _isDownloading = true;
      _downloadCancelled = false;
      _receivedBytes = 0;
      _totalBytes = 0;
      _downloadError = null;
      _installStatusMessage = null;
    });

    try {
      final filePath = await AppUpdateService.downloadApkInApp(
        downloadUrl,
        isCancelled: () => _downloadCancelled,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = received;
            _totalBytes = total;
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        _downloadedApkPath = filePath;
      });
      await _triggerApkInstall(filePath);
    } on AppUpdateDownloadCancelled {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _downloadError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _downloadError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _triggerApkInstall(String filePath) async {
    try {
      final status = await AppUpdateService.installApk(filePath);
      if (!mounted) return;
      if (status == 'PERMISSION_REQUIRED') {
        setState(() {
          _installStatusMessage =
              'Enable "Allow from this source" for BeeWare in Android Settings, then tap Install Now below.';
        });
      } else {
        setState(() {
          _installStatusMessage =
              'Update ready! Tap Update on the Android installer prompt.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloadError = 'Unable to open installer: $e';
        });
      }
    }
  }

  String _formatMb(int bytes) {
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final res = _result;
    final double? progress = (_isDownloading && _totalBytes > 0)
        ? (_receivedBytes / _totalBytes).clamp(0.0, 1.0)
        : null;
    final String pctText = progress != null ? '${(progress * 100).round()}%' : '';

    return Dialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Colors.black, width: 1.6),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: (_isChecking || _isDownloading)
                        ? const Color(0xFFFFF9C4)
                        : ((res?.isError == true || _downloadError != null)
                            ? const Color(0xFFFFEBEE)
                            : (res?.hasUpdate == true
                                ? const Color(0xFFFFF3E0)
                                : const Color(0xFFE8F5E9))),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.black, width: 1.1),
                  ),
                  child: Icon(
                    _isDownloading
                        ? Icons.downloading_rounded
                        : (_isChecking
                            ? Icons.sync_rounded
                            : ((res?.isError == true || _downloadError != null)
                                ? Icons.error_outline_rounded
                                : (res?.hasUpdate == true
                                    ? Icons.system_update_rounded
                                    : Icons.check_circle_outline_rounded))),
                    color: _isDownloading || _isChecking
                        ? Colors.black
                        : ((res?.isError == true || _downloadError != null)
                            ? const Color(0xFFD32F2F)
                            : (res?.hasUpdate == true
                                ? const Color(0xFFE65100)
                                : const Color(0xFF2E7D32))),
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isDownloading
                            ? 'Downloading Update...'
                            : (_downloadedApkPath != null
                                ? 'Update Downloaded'
                                : (_isChecking
                                    ? 'Checking for Updates'
                                    : (res?.isError == true
                                        ? 'Update Check Failed'
                                        : (res?.hasUpdate == true
                                            ? 'Update Available!'
                                            : "You're Up to Date")))),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          color: Colors.black,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Installed version: v${AppUpdateService.currentVersion}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.black54,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            if (_isChecking) ...[
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Column(
                  children: [
                    CircularProgressIndicator(
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.black),
                      strokeWidth: 2.6,
                    ),
                    SizedBox(height: 12),
                    Text(
                      'Checking BeeWare release server...',
                      style: TextStyle(fontSize: 12.5, color: Colors.black54),
                    ),
                  ],
                ),
              ),
            ] else if (_isDownloading) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFDE7),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFFD54F), width: 1.2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Downloading v${res?.latestVersion ?? ''}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: Colors.black,
                          ),
                        ),
                        if (pctText.isNotEmpty)
                          Text(
                            pctText,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w900,
                              color: Colors.black,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 8,
                        backgroundColor: Colors.black12,
                        valueColor: const AlwaysStoppedAnimation<Color>(Colors.black),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _totalBytes > 0
                          ? '${_formatMb(_receivedBytes)} / ${_formatMb(_totalBytes)}'
                          : '${_formatMb(_receivedBytes)} downloaded...',
                      style: const TextStyle(fontSize: 11.5, color: Colors.black54),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.black,
                  side: const BorderSide(color: Colors.black, width: 1.2),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () {
                  _downloadCancelled = true;
                },
                child: const Text('Cancel Download', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ] else if (_downloadedApkPath != null && _downloadError == null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F8E9),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFA5D6A7), width: 1.1),
                ),
                child: Text(
                  _installStatusMessage ??
                      'BeeWare v${res?.latestVersion ?? ''} downloaded inside the app and ready to install.',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1B5E20),
                    height: 1.35,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.black,
                        side: const BorderSide(color: Colors.black, width: 1.2),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: widget.onClose,
                      child: const Text('Close', style: TextStyle(fontWeight: FontWeight.w800)),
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
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: () => _triggerApkInstall(_downloadedApkPath!),
                      child: const Text('Install Now', style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                  ),
                ],
              ),
            ] else if (res != null && res.isError) ...[
              Text(
                res.errorMessage ?? 'Unable to reach update server.',
                style: const TextStyle(fontSize: 13, color: Colors.black87, height: 1.4),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.black,
                        side: const BorderSide(color: Colors.black, width: 1.2),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: widget.onClose,
                      child: const Text('Close', style: TextStyle(fontWeight: FontWeight.w800)),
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
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: _runCheck,
                      child: const Text('Retry', style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                  ),
                ],
              ),
            ] else if (res != null && res.hasUpdate) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFDE7),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFFD54F), width: 1.2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'New version v${res.latestVersion} is ready to download.',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.black,
                      ),
                    ),
                    if (res.releaseNotes != null && res.releaseNotes!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        res.releaseNotes!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black87,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (_downloadError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _downloadError!,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFD32F2F),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.black,
                        side: const BorderSide(color: Colors.black, width: 1.2),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: widget.onClose,
                      child: const Text('Later', style: TextStyle(fontWeight: FontWeight.w800)),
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
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: res.downloadUrl == null
                          ? null
                          : () => _startInAppDownload(res.downloadUrl!),
                      child: Text(
                        _downloadError != null ? 'Retry Download' : 'Download & Install',
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ),
                ],
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F8E9),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFA5D6A7), width: 1.1),
                ),
                child: Text(
                  'BeeWare v${AppUpdateService.currentVersion} is the latest version available.',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1B5E20),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primaryYellow,
                  foregroundColor: Colors.black,
                  elevation: 0,
                  side: const BorderSide(color: Colors.black, width: 1.2),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: widget.onClose,
                child: const Text('OK', style: TextStyle(fontWeight: FontWeight.w900)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
