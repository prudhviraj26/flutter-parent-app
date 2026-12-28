import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';
import '../constants/colors.dart';
import 'media_cache.dart';

class AttachmentLocalStore {
  static final _opening = <String>{};
  static Future<void> openAttachment({
    required BuildContext context,
    required MediaAccess? access,
    String? originalFileName,
  }) async {
    if (access == null || !_opening.add(access.key)) return;
    try {
      var file = await access.existing();
      if (!context.mounted || access.resolve() == null) return;
      if (file == null) {
        BuildContext? dialog;
        // Not cached yet: show download progress modal
        final progressNotifier = ValueNotifier<double>(0.0);
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) {
            dialog = ctx;
            return PopScope(
              canPop: false,
              child: Dialog(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
                backgroundColor: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 22,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: AppColors.primaryTeal.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.cloud_download_outlined,
                          color: AppColors.primaryTeal,
                          size: 26,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        originalFileName != null && originalFileName.isNotEmpty
                            ? 'Opening ${originalFileName.length > 24 ? "${originalFileName.substring(0, 21)}..." : originalFileName}'
                            : 'Opening Attachment',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: AppColors.textMain,
                        ),
                      ),
                      const SizedBox(height: 14),
                      ValueListenableBuilder<double>(
                        valueListenable: progressNotifier,
                        builder: (context, value, _) {
                          final percent = (value * 100).round();
                          return Column(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: LinearProgressIndicator(
                                  value: value > 0 ? value : null,
                                  minHeight: 8,
                                  backgroundColor: const Color(0xFFE2E8F0),
                                  valueColor:
                                      const AlwaysStoppedAnimation<Color>(
                                        AppColors.primaryTeal,
                                      ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                value > 0 ? '$percent%' : 'Downloading...',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textMuted,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );

        try {
          file = await access.open(progress: (v) => progressNotifier.value = v);
        } finally {
          if (dialog == null) await WidgetsBinding.instance.endOfFrame;
          final ctx = dialog;
          if (ctx != null && ctx.mounted) {
            final route = ModalRoute.of(ctx);
            if (route != null && route.isActive) {
              Navigator.of(ctx).removeRoute(route);
            }
          }
        }
      }
      if (!context.mounted || access.resolve() == null) return;
      if (file != null &&
          (await OpenFilex.open(file.path)).type == ResultType.done) {
        return;
      }
      final url = access.resolve()?.url;
      if (context.mounted && url != null && file != null) {
        await _launchFallbackUrl(context, url);
      } else if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open attachment')),
        );
      }
    } finally {
      _opening.remove(access.key);
    }
  }

  static Future<void> _launchFallbackUrl(
    BuildContext context,
    String url,
  ) async {
    if (url.isEmpty) return;
    try {
      final uri = Uri.parse(url);
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open attachment link')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error opening link')));
      }
    }
  }
}
