import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

class CompressedImageResult {
  final File file;
  final String base64String;
  final int originalSizeBytes;
  final int compressedSizeBytes;

  CompressedImageResult({
    required this.file,
    required this.base64String,
    required this.originalSizeBytes,
    required this.compressedSizeBytes,
  });
}

class ImageCompressHelper {
  static final ImagePicker _picker = ImagePicker();

  static const List<String> _allowedExtensions = [
    'jpg',
    'jpeg',
    'png',
    'webp',
    'heic',
  ];

  /// Strictly picks an image from the device photo gallery
  static Future<File?> pickGalleryPhoto() async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2048,
        maxHeight: 2048,
        imageQuality: 90,
      );

      if (picked == null) return null;

      final ext = picked.path.split('.').last.toLowerCase();
      if (!_allowedExtensions.contains(ext)) {
        throw Exception('invalidImageFormat');
      }

      return File(picked.path);
    } catch (e) {
      debugPrint('[ImageCompressHelper] Error picking gallery photo: $e');
      rethrow;
    }
  }

  /// Compresses a photo client-side to max 1024x1024 with 80% JPEG quality
  static Future<CompressedImageResult?> compressProfilePhoto(File originalFile) async {
    try {
      final int originalSize = await originalFile.length();
      final tempDir = await getTemporaryDirectory();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final targetPath = '${tempDir.path}/profile_comp_$timestamp.jpg';

      final XFile? compressedXFile = await FlutterImageCompress.compressAndGetFile(
        originalFile.absolute.path,
        targetPath,
        quality: 80,
        minWidth: 1024,
        minHeight: 1024,
        format: CompressFormat.jpeg,
      );

      File finalFile;
      if (compressedXFile != null) {
        final compFile = File(compressedXFile.path);
        final compSize = await compFile.length();
        if (compSize > 0 && compSize <= originalSize) {
          finalFile = compFile;
        } else {
          finalFile = originalFile;
        }
      } else {
        finalFile = originalFile;
      }

      final bytes = await finalFile.readAsBytes();
      final base64String = base64Encode(bytes);
      final finalSize = await finalFile.length();

      return CompressedImageResult(
        file: finalFile,
        base64String: base64String,
        originalSizeBytes: originalSize,
        compressedSizeBytes: finalSize,
      );
    } catch (e) {
      debugPrint('[ImageCompressHelper] Compression error, using original fallback: $e');
      try {
        final bytes = await originalFile.readAsBytes();
        return CompressedImageResult(
          file: originalFile,
          base64String: base64Encode(bytes),
          originalSizeBytes: bytes.length,
          compressedSizeBytes: bytes.length,
        );
      } catch (err) {
        debugPrint('[ImageCompressHelper] Fallback failed: $err');
        return null;
      }
    }
  }
}

