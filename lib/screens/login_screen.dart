import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:easy_localization/easy_localization.dart';
import '../state/app_state.dart';
import '../constants/colors.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../widgets/clickwrap_dialog.dart';
import '../services/device_info_service.dart';
import '../services/notification_navigation_service.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _mobileController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final FocusNode _passwordFocusNode = FocusNode();

  bool _isLoading = false;
  bool _isPostAuthTransitioning = false;
  bool _obscurePassword = true;

  void _handleLogin() async {
    final String mobile = _mobileController.text.replaceAll(RegExp(r'\D'), '');
    final String password = _passwordController.text;

    if (mobile.length != 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('pleaseEnterValidMobile'.tr()),
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    if (password.length < 4) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('pleaseEnterPassword'.tr()),
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() {
      _isLoading = true;
    });

    final appState = Provider.of<AppState>(context, listen: false);
    try {
      final success = await appState.login(mobile, password);

      if (mounted) {
        if (success) {
          FocusManager.instance.primaryFocus?.unfocus();
          setState(() {
            _isPostAuthTransitioning = true;
          });

          // Check if legal assent is needed (first time on device or major version bump)
          final needsConsent = await appState.checkNeedsLegalAssent();
          if (needsConsent && mounted) {
            final telemetry = await DeviceInfoService.getDeviceTelemetry();
            if (!mounted) return;
            final agreed = await ClickwrapDialog.show(
              context,
              activeDocs: appState.activeLegalDocs,
              deviceUuid: telemetry.deviceUuid,
            );
            if (!agreed) {
              if (mounted) {
                setState(() {
                  _isLoading = false;
                  _isPostAuthTransitioning = false;
                });
              }
              return;
            }
            final termsDoc = appState.activeLegalDocs?['terms'] as Map<String, dynamic>?;
            final privacyDoc = appState.activeLegalDocs?['privacy'] as Map<String, dynamic>?;
            await appState.onLegalConsentAccepted(
              termsVersion: termsDoc?['version']?.toString() ?? 'v1.0.0',
              privacyVersion: privacyDoc?['version']?.toString() ?? 'v1.0.0',
            );
          }

          if (mounted) {
            if (appState.mustChangePassword) {
              Navigator.pushNamedAndRemoveUntil(context, '/set-new-password', (route) => false);
            } else {
              Navigator.pushNamedAndRemoveUntil(context, '/home', (route) => false);
            }
            // Seamlessly register device push token in background without blocking or flipping screen
            NotificationNavigationService.requestPermissionAndRegister();
          }
        } else {
          setState(() {
            _isLoading = false;
            _isPostAuthTransitioning = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Invalid mobile number or password'),
              backgroundColor: AppColors.error,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isPostAuthTransitioning = false;
        });
        String errorMsg = e.toString().replaceAll('Exception: ', '').trim();
        if (errorMsg.toLowerCase().startsWith('network error:')) {
          errorMsg = errorMsg.substring('network error:'.length).trim();
        }
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(errorMsg),
            backgroundColor: AppColors.error,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 7),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _mobileController.dispose();
    _passwordController.dispose();
    _passwordFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context, listen: false);
    final String language = context.select<AppState, String>((s) => s.language);

    if (_isPostAuthTransitioning) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body: Center(
          child: CircularProgressIndicator(color: AppColors.primaryTeal),
        ),
      );
    }

    // Company Name Dynamic mapping
    String companyName = appState.veyhoBranding['companyName']!;
    if (language == 'mr') {
      companyName = appState.veyhoBranding['companyNameMarathi']!;
    } else if (language == 'hi') {
      companyName = 'वेहो टेक्नोलॉजीज';
    }

    return Scaffold(
      backgroundColor: AppColors.primaryTeal,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // Top Illustration space
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                alignment: Alignment.center,
                child: CustomPaint(
                  size: const Size(320, 200),
                  painter: IllustrationPainter(),
                ),
              ),
            ),

            // Login Input Card
            Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(32),
                  topRight: Radius.circular(32),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 16,
                    offset: Offset(0, -4),
                  ),
                ],
              ),
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: SvgPicture.asset(
                      'assets/images/veyho_campus.svg',
                      width: 150,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'parentPortal'.tr(),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textMain,
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Phone Input
                  Text(
                    'mobileNumber'.tr(),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textMain,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _mobileController,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    maxLength: 10,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onSubmitted: (_) {
                      FocusScope.of(context).requestFocus(_passwordFocusNode);
                    },
                    style: const TextStyle(color: AppColors.textMain),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(LucideIcons.smartphone, color: AppColors.textMuted),
                      hintText: 'enterMobileNumber'.tr(),
                      hintStyle: const TextStyle(color: Colors.grey),
                      filled: true,
                      fillColor: AppColors.background,
                      counterText: '',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Password Input
                  Text(
                    'password'.tr(),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textMain,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _passwordController,
                    focusNode: _passwordFocusNode,
                    obscureText: _obscurePassword,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _handleLogin(),
                    style: const TextStyle(color: AppColors.textMain),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(LucideIcons.lock, color: AppColors.textMuted),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePassword ? LucideIcons.eyeOff : LucideIcons.eye,
                          color: AppColors.textMuted,
                          size: 20,
                        ),
                        onPressed: () {
                          setState(() {
                            _obscurePassword = !_obscurePassword;
                          });
                        },
                      ),
                      hintText: 'enterPassword'.tr(),
                      hintStyle: const TextStyle(color: Colors.grey),
                      filled: true,
                      fillColor: AppColors.background,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Login Button
                  ElevatedButton(
                    onPressed: _isLoading ? null : _handleLogin,
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      backgroundColor: AppColors.secondaryOrange,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                      elevation: 4,
                      shadowColor: AppColors.secondaryOrange.withValues(alpha: 0.4),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          )
                        : Text(
                            'login'.tr(),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                  ),
                  const SizedBox(height: 8),

                  // Forgot Password Link
                  TextButton(
                    onPressed: () {
                      showDialog(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                          title: const Row(
                            children: [
                              Icon(Icons.lock_reset, color: AppColors.primaryTeal),
                              SizedBox(width: 8),
                              Text(
                                'Forgot Password',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                          content: const Text(
                            'Please contact your school office to reset your parent password.\n\nOnce reset by the school administrator, your password will revert to the default fixed format:\n\n• First 4 letters of your child\'s name\n• Followed by Date of Birth in DDMMYYYY\n\nExample: mana15082017\n\nYou will then be prompted to set a new password upon logging in.',
                            style: TextStyle(fontSize: 13, height: 1.5, color: AppColors.textMain),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text(
                                'OK',
                                style: TextStyle(
                                  color: AppColors.primaryTeal,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                    child: Text(
                      'forgotPassword'.tr(),
                      style: const TextStyle(
                        color: AppColors.primaryTeal,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),

                  const Divider(color: AppColors.border, height: 1),
                  const SizedBox(height: 16),

                  // Language selector row
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _buildLangChip(context, appState, language, 'en', 'English'),
                      const SizedBox(width: 8),
                      _buildLangChip(context, appState, language, 'hi', 'हिंदी'),
                      const SizedBox(width: 8),
                      _buildLangChip(context, appState, language, 'mr', 'मराठी'),
                    ],
                  ),

                  const SizedBox(height: 16),
                  const Divider(color: AppColors.border, height: 1),
                  const SizedBox(height: 12),

                  // Company branding footer
                  Text(
                    companyName,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textMain,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLangChip(BuildContext context, AppState appState, String selectedLanguage, String code, String label) {
    final bool isSelected = selectedLanguage == code;
    return GestureDetector(
      onTap: () {
        appState.setLanguage(code);
        // also set locale for easy_localization
        EasyLocalization.of(context)?.setLocale(Locale(code));
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primaryTeal : AppColors.background,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? AppColors.primaryTeal : Colors.transparent,
            width: 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.white : AppColors.textMuted,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class IllustrationPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;

    // Background shapes
    final Paint ringPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.3)
      ..style = PaintingStyle.fill;

    canvas.drawCircle(Offset(w * 0.2, h * 0.3), 20, ringPaint);
    canvas.drawCircle(Offset(w * 0.8, h * 0.4), 15, ringPaint);

    final Paint orangePaint = Paint()
      ..color = AppColors.secondaryOrange
      ..style = PaintingStyle.fill;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.7, h * 0.25, 40, 30),
        const Radius.circular(4),
      ),
      orangePaint,
    );

    // School Building (Center Card representation)
    final Paint cardPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.38, h * 0.5, 100, 80),
        const Radius.circular(8),
      ),
      cardPaint,
    );

    final Paint windowPaint = Paint()
      ..color = AppColors.primaryTeal.withValues(alpha: 0.2)
      ..style = PaintingStyle.fill;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.41, h * 0.55, 25, 25), const Radius.circular(4)),
      windowPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.50, h * 0.55, 25, 25), const Radius.circular(4)),
      windowPaint,
    );

    final Paint doorPaint = Paint()
      ..color = AppColors.secondaryOrange
      ..style = PaintingStyle.fill;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.46, h * 0.725, 30, 35), const Radius.circular(4)),
      doorPaint,
    );

    // Draw little kids shapes (circles and rounded rects)
    final Paint skinPaint = Paint()
      ..color = const Color(0xFFFFD4A3)
      ..style = PaintingStyle.fill;
    final Paint clothesPaint = Paint()
      ..color = AppColors.secondaryOrange
      ..style = PaintingStyle.fill;

    // Kid 1
    canvas.drawCircle(Offset(w * 0.25, h * 0.7), 15, skinPaint);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.22, h * 0.78, 24, 30), const Radius.circular(6)),
      clothesPaint,
    );

    // Kid 2
    canvas.drawCircle(Offset(w * 0.75, h * 0.7), 15, skinPaint);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.72, h * 0.78, 24, 30), const Radius.circular(6)),
      clothesPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
