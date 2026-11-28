import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_service.dart';
import '../services/device_info_service.dart';
import '../services/image_compress_helper.dart';
import '../services/parent_api_service.dart';
import '../widgets/full_screen_photo_viewer.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:easy_localization/easy_localization.dart';
import '../models/models.dart';
import '../utils/date_formatter.dart';
import '../state/app_state.dart';
import '../constants/colors.dart';
import '../widgets/bottom_nav.dart';
import '../widgets/safe_back_scope.dart';
import '../widgets/veyho_logo.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _isUploading = false;

  Future<void> _handlePhotoUpload(AppState appState, Child currentChild) async {
    try {
      final file = await ImageCompressHelper.pickGalleryPhoto();
      if (file == null) return; // User cancelled

      if (mounted) {
        setState(() => _isUploading = true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('updatingPhoto'.tr().isNotEmpty && 'updatingPhoto'.tr() != 'updatingPhoto' ? 'updatingPhoto'.tr() : 'Updating profile photo...'),
            duration: const Duration(seconds: 2),
            backgroundColor: AppColors.primaryTeal,
          ),
        );
      }

      // 1. Client-side compression
      final compResult = await ImageCompressHelper.compressProfilePhoto(file);
      if (compResult == null) {
        throw Exception('Failed to compress image');
      }

      // 2. Instant local storage update (0 egress, 0 lag)
      await appState.updateChildAvatar(currentChild.id, compResult.base64String);

      // 3. Upload to cloud storage in background
      final uploadRes = await ParentApiService.uploadChildPhoto(currentChild.id, compResult.file);

      if (mounted) {
        setState(() => _isUploading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              uploadRes != null
                  ? ('photoUpdated'.tr().isNotEmpty && 'photoUpdated'.tr() != 'photoUpdated' ? 'photoUpdated'.tr() : 'Profile photo updated successfully')
                  : ('photoSavedLocally'.tr().isNotEmpty && 'photoSavedLocally'.tr() != 'photoSavedLocally' ? 'photoSavedLocally'.tr() : 'Profile photo saved to device'),
            ),
            backgroundColor: AppColors.primaryTeal,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isUploading = false);
        final isFormatErr = e.toString().contains('invalidImageFormat');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isFormatErr
                  ? ('invalidImageFormat'.tr().isNotEmpty && 'invalidImageFormat'.tr() != 'invalidImageFormat' ? 'invalidImageFormat'.tr() : 'Please select a valid image (JPG, PNG, WEBP)')
                  : ('photoUpdateFailed'.tr().isNotEmpty && 'photoUpdateFailed'.tr() != 'photoUpdateFailed' ? 'photoUpdateFailed'.tr() : 'Failed to update photo: $e'),
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  void _handleLogout(BuildContext context, AppState appState) {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: const BoxDecoration(
                  color: Color(0xFFF1F5F9),
                  shape: BoxShape.circle,
                ),
                child: const Icon(LucideIcons.logOut, color: Color(0xFF4B5563), size: 20),
              ),
              const SizedBox(width: 12),
              Text(
                'logout'.tr(),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                  color: AppColors.textMain,
                ),
              ),
            ],
          ),
          content: Text(
            'areYouSure'.tr(),
            style: const TextStyle(
              fontSize: 14,
              color: AppColors.textMuted,
            ),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          actions: [
            // Cancel button: Highlighted by default using primaryTeal
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryTeal,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                elevation: 0,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              ),
              onPressed: () => Navigator.pop(context),
              child: Text(
                'cancel'.tr(),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            // Confirm button: Standard dark text button matching screen typography
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              ),
              onPressed: () {
                Navigator.pop(context);
                appState.logout();
                Navigator.pushNamedAndRemoveUntil(context, '/login', (route) => false);
              },
              child: Text(
                'confirm'.tr(),
                style: const TextStyle(
                  color: AppColors.textMain,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final currentChild = appState.currentChild;
    final childAvatarBytes = appState.childAvatarBytesFor(currentChild.id);

    final menuItems = [
      {'icon': LucideIcons.user, 'title': 'studentProfile'.tr(), 'route': '/profile/child'},
      {'icon': LucideIcons.lock, 'title': 'changePassword'.tr(), 'route': '/profile/change-password'},
      {'icon': LucideIcons.globe, 'title': 'languageSettings'.tr(), 'route': '/profile/language'},
      {'icon': LucideIcons.messageSquare, 'title': 'feedback'.tr(), 'route': '/profile/feedback'},
      {'icon': LucideIcons.info, 'title': 'aboutUs'.tr(), 'route': '/profile/about'},
      {'icon': LucideIcons.circleHelp, 'title': 'help'.tr(), 'route': '/profile/help'},
      {'icon': LucideIcons.shieldAlert, 'title': 'privacySettings'.tr(), 'route': '/profile/privacy'},
    ];

    return SafeBackScope(
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          title: Text(
            'profile'.tr(),
            style: const TextStyle(color: AppColors.textMain, fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.white,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
            onPressed: () {
              if (Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              } else {
                Navigator.pushReplacementNamed(context, '/home');
              }
            },
          ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(color: AppColors.border, height: 1),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Column(
          children: [
            // Student Card Header
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 4,
                    offset: Offset(0, 2),
                  )
                ],
              ),
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  // Profile Photo Frame with Pinch-to-Zoom View & Pencil Edit Badge
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Avatar (Tappable -> Opens FullScreenPhotoViewer)
                      GestureDetector(
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => FullScreenPhotoViewer(
                                title: currentChild.name,
                                subtitle: '${currentChild.grade} • ${'rollNo'.tr()}: ${(currentChild.rollNumber != null && currentChild.rollNumber!.isNotEmpty) ? currentChild.rollNumber : (currentChild.enrollmentNo.isNotEmpty && currentChild.enrollmentNo != '—' ? currentChild.enrollmentNo : '—')}',
                                imageBytes: childAvatarBytes,
                                photoUrl: currentChild.photoUrl,
                                onChangePhoto: () => _handlePhotoUpload(appState, currentChild),
                              ),
                            ),
                          );
                        },
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.primaryTeal.withValues(alpha: 0.1),
                          ),
                          alignment: Alignment.center,
                          child: childAvatarBytes != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(32),
                                  child: Image.memory(
                                    childAvatarBytes,
                                    width: 58,
                                    height: 58,
                                    fit: BoxFit.cover,
                                    gaplessPlayback: true,
                                  ),
                                )
                              : (currentChild.photoUrl != null && currentChild.photoUrl!.isNotEmpty
                                  ? ClipRRect(
                                      borderRadius: BorderRadius.circular(32),
                                      child: Image.network(
                                        currentChild.photoUrl!,
                                        width: 58,
                                        height: 58,
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                        errorBuilder: (context, error, stackTrace) => Container(
                                          width: 56,
                                          height: 56,
                                          decoration: const BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: Colors.white,
                                          ),
                                          alignment: Alignment.center,
                                          child: Text(
                                            currentChild.name.isNotEmpty
                                                ? currentChild.name.substring(0, 1).toUpperCase()
                                                : 'S',
                                            style: const TextStyle(
                                              color: AppColors.primaryTeal,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 24,
                                            ),
                                          ),
                                        ),
                                      ),
                                    )
                                  : Container(
                                      width: 56,
                                      height: 56,
                                      decoration: const BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: Colors.white,
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        currentChild.name.isNotEmpty
                                            ? currentChild.name.substring(0, 1).toUpperCase()
                                            : 'S',
                                        style: const TextStyle(
                                          color: AppColors.primaryTeal,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 24,
                                        ),
                                      ),
                                    )),
                        ),
                      ),

                      // Floating Pencil Edit Badge (Tappable -> Opens Gallery directly)
                      Positioned(
                        bottom: -2,
                        right: -2,
                        child: GestureDetector(
                          onTap: _isUploading
                              ? null
                              : () => _handlePhotoUpload(appState, currentChild),
                          child: Container(
                            width: 26,
                            height: 26,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.primaryTeal,
                              border: Border.all(color: Colors.white, width: 2),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 4,
                                  offset: Offset(0, 1),
                                ),
                              ],
                            ),
                            alignment: Alignment.center,
                            child: _isUploading
                                ? const SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(
                                    LucideIcons.pencil,
                                    size: 13,
                                    color: Colors.white,
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          currentChild.name,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: AppColors.textMain,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          currentChild.grade,
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          '${'rollNo'.tr()}: ${(currentChild.rollNumber != null && currentChild.rollNumber!.isNotEmpty) ? currentChild.rollNumber : (currentChild.enrollmentNo.isNotEmpty && currentChild.enrollmentNo != '—' ? currentChild.enrollmentNo : '—')}',
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 3-dots popup menu
                  PopupMenuButton<String>(
                    icon: const Icon(
                      LucideIcons.ellipsisVertical,
                      color: AppColors.textMuted,
                      size: 20,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 4,
                    offset: const Offset(0, 36),
                    onSelected: (value) {
                      if (value == 'logout') {
                        _handleLogout(context, appState);
                      }
                    },
                    itemBuilder: (BuildContext context) => [
                      PopupMenuItem<String>(
                        value: 'logout',
                        child: Row(
                          children: [
                            const Icon(
                              LucideIcons.logOut,
                              color: Color(0xFF4B5563),
                              size: 18,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              'logout'.tr(),
                              style: const TextStyle(
                                color: AppColors.textMain,
                                fontWeight: FontWeight.w500,
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Profile menu items list
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 4,
                    offset: Offset(0, 2),
                  )
                ],
              ),
              padding: const EdgeInsets.all(12),
              child: Column(
                children: menuItems.map((item) {
                  return ListTile(
                    leading: Icon(item['icon'] as IconData, color: AppColors.primaryTeal),
                    title: Text(
                      item['title'] as String,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textMain,
                      ),
                    ),
                    trailing: const Icon(LucideIcons.chevronRight, color: AppColors.textMuted, size: 20),
                    onTap: () => Navigator.pushNamed(context, item['route'] as String),
                  );
                }).toList(),
              ),
            ),
          ],
        ),
      ),
        bottomNavigationBar: const BottomNav(active: 'profile'),
      ),
    );
  }
}

// Child Student Details Profile screen
class ChildProfileScreen extends StatelessWidget {
  const ChildProfileScreen({super.key});

  String _formatGender(String gender) {
    if (gender.isEmpty || gender == '—') return '—';
    final trimmed = gender.trim();
    if (trimmed.toLowerCase() == 'male') return 'Male';
    if (trimmed.toLowerCase() == 'female') return 'Female';
    if (trimmed.toLowerCase() == 'other') return 'Other';
    return trimmed[0].toUpperCase() + trimmed.substring(1).toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final child = appState.currentChild;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          'studentProfile'.tr(),
          style: const TextStyle(color: AppColors.textMain, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: const [
              BoxShadow(
                color: Colors.black12,
                blurRadius: 4,
                offset: Offset(0, 2),
              )
            ],
          ),
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildDetailItem('fullName'.tr().isNotEmpty && 'fullName'.tr() != 'fullName' ? 'fullName'.tr() : 'Full Name', child.name),
              const Divider(color: AppColors.border, height: 24),
              _buildDetailItem('class'.tr(), child.grade),
              const Divider(color: AppColors.border, height: 24),
              _buildDetailItem('enrollmentNo'.tr(), child.enrollmentNo),
              const Divider(color: AppColors.border, height: 24),
              _buildDetailItem(
                'dateOfBirth'.tr().isNotEmpty && 'dateOfBirth'.tr() != 'dateOfBirth' ? 'dateOfBirth'.tr() : 'Date of Birth',
                DateFormatter.formatDisplayDate(child.dob, fallback: '—'),
              ),
              const Divider(color: AppColors.border, height: 24),
              _buildDetailItem('gender'.tr(), _formatGender(child.gender)),
              const Divider(color: AppColors.border, height: 24),
              _buildDetailItem('apaarId'.tr(), child.apaarId),
              const Divider(color: AppColors.border, height: 24),
              _buildDetailItem('penNo'.tr(), child.penNo),
              const Divider(color: AppColors.border, height: 24),
              _buildDetailItem('rollNo'.tr(), (child.rollNumber != null && child.rollNumber!.trim().isNotEmpty) ? child.rollNumber!.trim() : '—'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailItem(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: AppColors.textMuted, fontSize: 12, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(color: AppColors.textMain, fontSize: 14, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }
}

// Change Password mock Screen
class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _oldPassController = TextEditingController();
  final _newPassController = TextEditingController();
  final _confirmPassController = TextEditingController();
  bool _isLoading = false;
  bool _obscureOld = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;

  @override
  void initState() {
    super.initState();
    _newPassController.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _oldPassController.dispose();
    _newPassController.dispose();
    _confirmPassController.dispose();
    super.dispose();
  }

  bool _isPasswordValid(String pwd) {
    if (pwd.length < 8) return false;
    if (!RegExp(r'[A-Z]').hasMatch(pwd)) return false;
    if (!RegExp(r'[a-z]').hasMatch(pwd)) return false;
    if (!RegExp(r'[0-9]').hasMatch(pwd)) return false;
    if (!RegExp(r'[^A-Za-z0-9\s]').hasMatch(pwd)) return false;
    return true;
  }

  Future<void> _savePassword() async {
    final current = _oldPassController.text.trim();
    final newPass = _newPassController.text.trim();
    final confirm = _confirmPassController.text.trim();

    if (current.isEmpty || newPass.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please fill all fields'), backgroundColor: AppColors.error),
      );
      return;
    }
    if (!_isPasswordValid(newPass)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Password must be at least 8 characters long and include an uppercase letter, lowercase letter, number, and special character.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }
    if (newPass != confirm) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('passwordsDoNotMatch'.tr()), backgroundColor: AppColors.error),
      );
      return;
    }

    setState(() {
      _isLoading = true;
    });

    final appState = Provider.of<AppState>(context, listen: false);
    final res = await appState.changePassword(currentPassword: current, newPassword: newPass);

    if (mounted) {
      setState(() {
        _isLoading = false;
      });
      if (res['success'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('passwordUpdatedSuccessfully'.tr()), backgroundColor: const Color(0xFF2E7D32)),
        );
        Navigator.pop(context);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res['error']?.toString() ?? 'Failed to update password'), backgroundColor: AppColors.error),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          'changePassword'.tr(),
          style: const TextStyle(color: AppColors.textMain, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: const [
              BoxShadow(
                color: Colors.black12,
                blurRadius: 4,
                offset: Offset(0, 2),
              )
            ],
          ),
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _oldPassController,
                obscureText: _obscureOld,
                style: const TextStyle(color: AppColors.textMain),
                decoration: InputDecoration(
                  labelText: 'currentPassword'.tr(),
                  filled: true,
                  fillColor: AppColors.background,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureOld ? LucideIcons.eyeOff : LucideIcons.eye,
                      color: AppColors.textMuted,
                      size: 20,
                    ),
                    onPressed: () => setState(() => _obscureOld = !_obscureOld),
                  ),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _newPassController,
                obscureText: _obscureNew,
                style: const TextStyle(color: AppColors.textMain),
                decoration: InputDecoration(
                  labelText: 'newPassword'.tr(),
                  filled: true,
                  fillColor: AppColors.background,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureNew ? LucideIcons.eyeOff : LucideIcons.eye,
                      color: AppColors.textMuted,
                      size: 20,
                    ),
                    onPressed: () => setState(() => _obscureNew = !_obscureNew),
                  ),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 6),
              Builder(
                builder: (context) {
                  final isValid = _isPasswordValid(_newPassController.text);
                  final color = isValid ? const Color(0xFF16A34A) : AppColors.textMuted;
                  return Row(
                    children: [
                      Icon(
                        isValid ? LucideIcons.circleCheck : LucideIcons.info,
                        size: 13,
                        color: color,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Min 8 chars with uppercase, lowercase, number & special char',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: color,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _confirmPassController,
                obscureText: _obscureConfirm,
                style: const TextStyle(color: AppColors.textMain),
                decoration: InputDecoration(
                  labelText: 'confirmNewPassword'.tr(),
                  filled: true,
                  fillColor: AppColors.background,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureConfirm ? LucideIcons.eyeOff : LucideIcons.eye,
                      color: AppColors.textMuted,
                      size: 20,
                    ),
                    onPressed: () => setState(() => _obscureConfirm = !_obscureConfirm),
                  ),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _isLoading ? null : _savePassword,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.secondaryOrange,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                child: _isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                      )
                    : Text('save'.tr(), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Language selector Screen
class LanguageScreen extends StatelessWidget {
  const LanguageScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);

    Widget buildLangOption(String code, String name) {
      final isSelected = appState.language == code;
      return ListTile(
        title: Text(
          name,
          style: TextStyle(
            color: AppColors.textMain,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
          ),
        ),
        trailing: isSelected ? const Icon(LucideIcons.check, color: AppColors.primaryTeal) : null,
        onTap: () {
          appState.setLanguage(code);
          EasyLocalization.of(context)?.setLocale(Locale(code));
        },
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          'languageSettings'.tr(),
          style: const TextStyle(color: AppColors.textMain, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: const [
              BoxShadow(
                color: Colors.black12,
                blurRadius: 4,
                offset: Offset(0, 2),
              )
            ],
          ),
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              buildLangOption('en', 'English'),
              const Divider(color: AppColors.border, height: 1),
              buildLangOption('hi', 'हिंदी'),
              const Divider(color: AppColors.border, height: 1),
              buildLangOption('mr', 'मराठी'),
            ],
          ),
        ),
      ),
    );
  }
}

// Feedback screen
class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  final _commentController = TextEditingController();
  String _selectedCategory = 'FEATURE_REQUEST';
  int _rating = 0; // 0 = unselected
  bool _isSubmitting = false;

  final List<Map<String, dynamic>> _categories = const [
    {'key': 'FEATURE_REQUEST', 'label': 'featureRequest', 'icon': Icons.lightbulb_outline},
    {'key': 'BUG_REPORT', 'label': 'bugReport', 'icon': Icons.bug_report_outlined},
    {'key': 'SUGGESTION', 'label': 'suggestion', 'icon': Icons.chat_bubble_outline},
    {'key': 'OTHER', 'label': 'other', 'icon': Icons.more_horiz},
  ];

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  String _ratingCaption(int r) {
    switch (r) {
      case 1:
        return 'ratingPoor'.tr();
      case 2:
        return 'ratingFair'.tr();
      case 3:
        return 'ratingGood'.tr();
      case 4:
        return 'ratingVeryGood'.tr();
      case 5:
        return 'ratingExcellent'.tr();
      default:
        return '';
    }
  }

  Future<void> _launchStoreReview() async {
    const androidPackage = 'com.schoolparent.school_parent_app';
    const appleAppId = '0000000000';

    final Uri storeUri;
    final Uri fallbackUri;

    if (Platform.isIOS) {
      storeUri = Uri.parse('itms-apps://itms-apps/app/id$appleAppId?action=write-review');
      fallbackUri = Uri.parse('https://apps.apple.com/app/id$appleAppId');
    } else {
      storeUri = Uri.parse('market://details?id=$androidPackage');
      fallbackUri = Uri.parse('https://play.google.com/store/apps/details?id=$androidPackage');
    }

    try {
      if (await canLaunchUrl(storeUri)) {
        await launchUrl(storeUri, mode: LaunchMode.externalApplication);
      } else if (await canLaunchUrl(fallbackUri)) {
        await launchUrl(fallbackUri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      debugPrint('Could not launch store URL: $e');
    }
  }

  Future<void> _submitFeedback() async {
    final text = _commentController.text.trim();

    if (text.length < 5) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('minFeedbackLength'.tr()),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      final appState = Provider.of<AppState>(context, listen: false);
      final telemetry = await DeviceInfoService.getDeviceTelemetry();
      final body = {
        'category': _selectedCategory,
        if (_rating > 0) 'rating': _rating,
        'message': text,
        'userName': appState.parentName,
        'appVersion': telemetry.appVersion,
        'platform': telemetry.platform,
        'deviceModel': telemetry.deviceModel,
        'osVersion': telemetry.osVersion,
      };

      await ApiService.post('/feedback', body);

      if (!mounted) return;
      setState(() => _isSubmitting = false);

      final isHappyUser = _rating >= 4 && _selectedCategory != 'BUG_REPORT';

      if (isHappyUser) {
        // Smart store redirection dialog
        final storePrompt = Platform.isIOS
            ? 'rateOnAppStore'.tr()
            : 'rateOnGooglePlay'.tr();

        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                const Icon(Icons.favorite, color: AppColors.secondaryOrange, size: 24),
                const SizedBox(width: 8),
                Text('lovingApp'.tr(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: AppColors.textMain)),
              ],
            ),
            content: Text(storePrompt, style: const TextStyle(fontSize: 14, color: AppColors.textMain)),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.pop(context);
                },
                child: Text('later'.tr(), style: const TextStyle(color: AppColors.textMuted)),
              ),
              ElevatedButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.pop(context);
                  _launchStoreReview();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.secondaryOrange,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: Text('rateApp'.tr(), style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );
      } else {
        // Standard confirmation dialog
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                const Icon(Icons.check_circle, color: AppColors.success, size: 24),
                const SizedBox(width: 8),
                Text('feedbackReceived'.tr(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: AppColors.textMain)),
              ],
            ),
            content: Text('feedbackThankYou'.tr(), style: const TextStyle(fontSize: 14, color: AppColors.textMain)),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.pop(context);
                },
                child: Text('ok'.tr(), style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.primaryTeal)),
              ),
            ],
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceAll('Exception: ', '')),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          'feedback'.tr(),
          style: const TextStyle(color: AppColors.textMain, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Compact 2-line advisory banner (~50dp)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.primaryTeal.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.primaryTeal.withValues(alpha: 0.2)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(LucideIcons.info, color: AppColors.primaryTeal, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'feedbackBannerTitle'.tr(),
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5, color: AppColors.primaryTeal),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'feedbackAdvisoryNote'.tr(),
                          style: const TextStyle(fontSize: 11.5, color: Color(0xFF4B5563), height: 1.25),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Main Form Card
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: const [BoxShadow(color: Color(0x05000000), blurRadius: 10, offset: Offset(0, 4))],
              ),
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Category Selector Chips
                  Text(
                    'selectCategory'.tr(),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.textMain),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _categories.map((cat) {
                      final isSelected = _selectedCategory == cat['key'];
                      return ChoiceChip(
                        avatar: Icon(
                          cat['icon'] as IconData,
                          size: 16,
                          color: isSelected ? Colors.white : AppColors.primaryTeal,
                        ),
                        label: Text(
                          (cat['label'] as String).tr(),
                          style: TextStyle(
                            color: isSelected ? Colors.white : AppColors.textMain,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                            fontSize: 12.5,
                          ),
                        ),
                        selected: isSelected,
                        selectedColor: AppColors.primaryTeal,
                        backgroundColor: const Color(0xFFF9FAFB),
                        side: BorderSide(
                          color: isSelected ? AppColors.primaryTeal : AppColors.border,
                        ),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        onSelected: (selected) {
                          if (selected) setState(() => _selectedCategory = cat['key'] as String);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 20),

                  // Rating Stars
                  Text(
                    'rateYourExperience'.tr(),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.textMain),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      ...List.generate(5, (index) {
                        return GestureDetector(
                          onTap: () => setState(() => _rating = index + 1),
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4.0),
                            child: Icon(
                              index < _rating ? Icons.star_rounded : Icons.star_outline_rounded,
                              color: Colors.amber,
                              size: 32,
                            ),
                          ),
                        );
                      }),
                      if (_rating > 0) ...[
                        const SizedBox(width: 8),
                        Text(
                          _ratingCaption(_rating),
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textMuted),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 20),

                  // Detailed Feedback Text Area
                  Text(
                    'feedbackDetails'.tr(),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.textMain),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _commentController,
                    maxLines: 5,
                    maxLength: 1000,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(color: AppColors.textMain),
                    decoration: InputDecoration(
                      hintText: 'typeFeedbackHere'.tr(),
                      hintStyle: const TextStyle(fontSize: 13, color: AppColors.textMuted),
                      fillColor: const Color(0xFFF9FAFB),
                      filled: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                      contentPadding: const EdgeInsets.all(14),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Submit Button
            ElevatedButton(
              onPressed: _isSubmitting ? null : _submitFeedback,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.secondaryOrange,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: _isSubmitting
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : Text('submitFeedback'.tr(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
          ],
        ),
      ),
    );
  }
}

// Informational details container for About Us, Help, and Privacy Settings
class MockDetailScreen extends StatelessWidget {
  final String title;
  final String bodyKey;

  const MockDetailScreen({super.key, required this.title, required this.bodyKey});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          title,
          style: const TextStyle(color: AppColors.textMain, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: const [
              BoxShadow(
                color: Colors.black12,
                blurRadius: 4,
                offset: Offset(0, 2),
              )
            ],
          ),
          padding: const EdgeInsets.all(24),
          child: Text(
            bodyKey.tr(),
            style: const TextStyle(
              color: AppColors.textMain,
              fontSize: 14,
              height: 1.6,
            ),
          ),
        ),
      ),
    );
  }
}

class AboutUsScreen extends StatelessWidget {
  const AboutUsScreen({super.key});

  Future<void> _launchExternalUrl(
    BuildContext context,
    String urlString, {
    required String copyFallbackText,
  }) async {
    try {
      final uri = Uri.parse(urlString);
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        await Clipboard.setData(ClipboardData(text: copyFallbackText));
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('aboutUs_copied'.tr(namedArgs: {'text': copyFallbackText})),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } catch (e) {
      await Clipboard.setData(ClipboardData(text: copyFallbackText));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('aboutUs_copied'.tr(namedArgs: {'text': copyFallbackText})),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _openLegalDocument(
    BuildContext context,
    String title,
    String assetPath,
    String docTypeKey,
  ) async {
    final appState = Provider.of<AppState>(context, listen: false);
    String content = '';

    final activeDocs = appState.activeLegalDocs;
    if (activeDocs != null && activeDocs[docTypeKey] != null) {
      final doc = activeDocs[docTypeKey] as Map<String, dynamic>;
      if (doc['contentMarkdown'] != null && doc['contentMarkdown'].toString().trim().isNotEmpty) {
        content = doc['contentMarkdown'].toString();
      }
    }

    if (content.isEmpty) {
      try {
        content = await rootBundle.loadString(assetPath);
      } catch (e) {
        content = 'Failed to load document.';
      }
    }

    if (!context.mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(ctx).size.height * 0.85,
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12, bottom: 8),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textMain,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(LucideIcons.x, size: 20, color: AppColors.textMain),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: AppColors.border),
            Expanded(
              child: Markdown(
                data: content,
                styleSheet: MarkdownStyleSheet(
                  h1: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.textMain),
                  h2: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppColors.textMain),
                  h3: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: AppColors.textMain),
                  p: const TextStyle(fontSize: 13, color: AppColors.textMain, height: 1.5),
                  listBullet: const TextStyle(fontSize: 13, color: AppColors.primaryTeal),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        toolbarHeight: 90,
        backgroundColor: AppColors.primaryTeal,
        elevation: 0,
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            Container(
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                shape: BoxShape.circle,
              ),
              child: IconButton(
                padding: EdgeInsets.zero,
                icon: const Icon(LucideIcons.arrowLeft, color: Colors.white),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            const SizedBox(width: 16),
            Text(
              'aboutUs'.tr(),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 20,
              ),
            ),
          ],
        ),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Identity & Version Card
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2)),
                ],
              ),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
              child: Column(
                children: [
                  const VeyhoLogo(fontSize: 38),
                  const SizedBox(height: 12),
                  Text(
                    'aboutUs_parent_title'.tr(),
                    style: const TextStyle(
                      color: AppColors.textMain,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.primaryTeal.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.primaryTeal.withValues(alpha: 0.2)),
                    ),
                    child: Text(
                      'aboutUs_version'.tr(),
                      style: const TextStyle(
                        color: AppColors.primaryTeal,
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // 2. Mission & Purpose Card
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2)),
                ],
              ),
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'aboutUs_heading'.tr(),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textMain,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'aboutUs_tagline'.tr(),
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'aboutUs_mission'.tr(),
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textMain,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.primaryTeal.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.primaryTeal.withValues(alpha: 0.12)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(LucideIcons.sparkles, size: 16, color: AppColors.primaryTeal),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'aboutUs_parent_role'.tr(),
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.primaryTeal,
                              fontWeight: FontWeight.w500,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // 3. Connect & Support Card
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2)),
                ],
              ),
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'aboutUs_connect'.tr(),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textMain,
                    ),
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () => _launchExternalUrl(
                      context,
                      'https://www.veyho.com',
                      copyFallbackText: 'https://www.veyho.com',
                    ),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.primaryTeal.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(LucideIcons.globe, color: AppColors.primaryTeal, size: 18),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'aboutUs_website'.tr(),
                                  style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                                ),
                                const Text(
                                  'www.veyho.com',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textMain,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(LucideIcons.externalLink, size: 16, color: AppColors.textMuted),
                        ],
                      ),
                    ),
                  ),
                  const Divider(color: AppColors.border, height: 1),
                  InkWell(
                    onTap: () => _launchExternalUrl(
                      context,
                      'mailto:support@veyho.com?subject=Veyho%20Parent%20App%20Inquiry',
                      copyFallbackText: 'support@veyho.com',
                    ),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.primaryTeal.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(LucideIcons.mail, color: AppColors.primaryTeal, size: 18),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'aboutUs_email'.tr(),
                                  style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                                ),
                                const Text(
                                  'support@veyho.com',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textMain,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(LucideIcons.externalLink, size: 16, color: AppColors.textMuted),
                        ],
                      ),
                    ),
                  ),
                  const Divider(color: AppColors.border, height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8.0),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.primaryTeal.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(LucideIcons.mapPin, color: AppColors.primaryTeal, size: 18),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'aboutUs_location'.tr(),
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMain,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // 4. Legal & Compliance Card
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2)),
                ],
              ),
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'aboutUs_legal'.tr(),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textMain,
                    ),
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () => _openLegalDocument(
                      context,
                      'aboutUs_terms'.tr(),
                      'assets/legal/terms_v1.md',
                      'terms',
                    ),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.primaryTeal.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(LucideIcons.scrollText, color: AppColors.primaryTeal, size: 18),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'aboutUs_terms'.tr(),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textMain,
                              ),
                            ),
                          ),
                          const Icon(LucideIcons.chevronRight, size: 18, color: AppColors.textMuted),
                        ],
                      ),
                    ),
                  ),
                  const Divider(color: AppColors.border, height: 1),
                  InkWell(
                    onTap: () => _openLegalDocument(
                      context,
                      'aboutUs_privacy'.tr(),
                      'assets/legal/privacy_v1.md',
                      'privacy',
                    ),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.primaryTeal.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(LucideIcons.shieldCheck, color: AppColors.primaryTeal, size: 18),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'aboutUs_privacy'.tr(),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textMain,
                              ),
                            ),
                          ),
                          const Icon(LucideIcons.chevronRight, size: 18, color: AppColors.textMuted),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // 5. Copyright
            Center(
              child: Text(
                'aboutUs_copyright'.tr(),
                style: const TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 11,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

