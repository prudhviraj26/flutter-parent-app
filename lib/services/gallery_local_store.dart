import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../state/app_state.dart';
import 'media_cache.dart';

class VeyhoCachedImage extends StatefulWidget {
  final String mediaId;
  final String url;
  final String? eventDate;
  final bool isThumbnail;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget? placeholder;
  final Widget? errorWidget;

  const VeyhoCachedImage({
    super.key,
    required this.mediaId,
    required this.url,
    this.eventDate,
    this.isThumbnail = true,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.placeholder,
    this.errorWidget,
  });

  @override
  State<VeyhoCachedImage> createState() => _VeyhoCachedImageState();
}

class _VeyhoCachedImageState extends State<VeyhoCachedImage> {
  Future<File?>? pending;
  Object? identity;
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final access = state.mediaAccess(
      MediaAsset.image(widget.mediaId, widget.url),
      gallery: true,
    );
    final next = (state.session, access?.key, widget.url);
    if (identity != next) {
      identity = next;
      pending = access?.open();
    }
    return FutureBuilder<File?>(
      key: ValueKey(next),
      future: pending,
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file != null && access?.resolve() != null) {
          return Image.file(
            file,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            errorBuilder: (context, error, stackTrace) {
              return widget.errorWidget ??
                  Container(
                    width: widget.width,
                    height: widget.height,
                    color: const Color(0xFFF1F5F9),
                    child: const Icon(
                      Icons.broken_image_rounded,
                      size: 28,
                      color: Color(0xFF94A3B8),
                    ),
                  );
            },
          );
        }

        if (snapshot.connectionState == ConnectionState.waiting) {
          return widget.placeholder ??
              Container(
                width: widget.width,
                height: widget.height,
                color: const Color(0xFFF1F5F9),
                alignment: Alignment.center,
                child: const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      Color(0xFF0D9488),
                    ),
                  ),
                ),
              );
        }

        return widget.errorWidget ??
            Container(
              width: widget.width,
              height: widget.height,
              color: const Color(0xFFF1F5F9),
              alignment: Alignment.center,
              child: const Icon(
                Icons.image_not_supported_rounded,
                size: 26,
                color: Color(0xFF94A3B8),
              ),
            );
      },
    );
  }
}
