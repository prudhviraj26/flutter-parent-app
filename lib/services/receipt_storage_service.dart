import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

class ReceiptStorageService {
  static Future<Directory> _getReceiptsRoot() async {
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory('${docs.path}/receipts');
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  /// Removes any cached receipt folders from previous academic years.
  static Future<void> cleanupPreviousAcademicYears(String? currentAcademicYearId) async {
    if (currentAcademicYearId == null || currentAcademicYearId.isEmpty) return;
    try {
      final root = await _getReceiptsRoot();
      await for (final entity in root.list()) {
        if (entity is Directory) {
          final folderName = entity.path.split(Platform.pathSeparator).last;
          if (folderName != currentAcademicYearId) {
            await entity.delete(recursive: true);
            debugPrint('[ReceiptStorage] Cleaned up old academic year receipts: $folderName');
          }
        }
      }
    } catch (e) {
      debugPrint('[ReceiptStorage] Cleanup note: $e');
    }
  }

  static String _sanitizeFileName(String raw) {
    return raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
  }

  static Future<String> _buildFilePath({
    required String academicYearId,
    required String studentId,
    required String receiptNumber,
  }) async {
    final root = await _getReceiptsRoot();
    final yearDir = Directory('${root.path}/$academicYearId');
    if (!await yearDir.exists()) {
      await yearDir.create(recursive: true);
    }
    final safeReceipt = _sanitizeFileName(receiptNumber);
    return '${yearDir.path}/${studentId}_$safeReceipt.pdf';
  }

  static Future<String?> getCachedReceiptPath({
    required String academicYearId,
    required String studentId,
    required String receiptNumber,
  }) async {
    if (academicYearId.isEmpty || receiptNumber.isEmpty) return null;
    final path = await _buildFilePath(
      academicYearId: academicYearId,
      studentId: studentId,
      receiptNumber: receiptNumber,
    );
    final file = File(path);
    if (await file.exists() && await file.length() > 0) {
      return path;
    }
    return null;
  }

  static Future<String> downloadAndSaveReceipt({
    required String downloadUrl,
    required String academicYearId,
    required String studentId,
    required String receiptNumber,
  }) async {
    final response = await http.get(Uri.parse(downloadUrl));
    if (response.statusCode != 200) {
      throw Exception('Failed to download receipt PDF (${response.statusCode})');
    }
    final path = await _buildFilePath(
      academicYearId: academicYearId,
      studentId: studentId,
      receiptNumber: receiptNumber,
    );
    final file = File(path);
    await file.writeAsBytes(response.bodyBytes, flush: true);
    return path;
  }

  static Future<void> openReceipt(String filePath) async {
    await OpenFilex.open(filePath);
  }
}

