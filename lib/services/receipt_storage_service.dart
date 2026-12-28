import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'api_service.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import '../models/fee_schedule.dart';

enum PaymentState {
  confirmed('payConfirmed'),
  pending('payPending'),
  bounced('payBounced'),
  cancelled('payCancelled');

  const PaymentState(this.label);
  final String label;

  static PaymentState of(FeeRow p) {
    if (p['chequeStatus'] == 'bounced') return bounced;
    if (p['status'] != 'recorded' || p['receiptStatus'] == 'cancelled') {
      return cancelled;
    }
    if (p['chequeStatus'] == 'pending' ||
        (['cheque', 'dd'].contains(p['paymentMode']) &&
            p['chequeStatus'] != 'cleared')) {
      return pending;
    }
    return confirmed;
  }
}

bool canDownload(FeeRow p) =>
    PaymentState.of(p) == PaymentState.confirmed &&
    p['receiptStatus'] == 'active' &&
    p['receiptId'] != null &&
    p['pdfReady'] == true;

class ReceiptStore {
  final Directory root;
  final DateTime Function() clock;
  ReceiptStore(this.root, {this.clock = DateTime.now});

  static Future<ReceiptStore> init() async {
    final docs = await getApplicationDocumentsDirectory();
    // The old cache used receipt numbers and cannot prove clearance or ownership.
    final legacy = Directory('${docs.path}/receipts');
    if (await legacy.exists()) await legacy.delete(recursive: true);
    return ReceiptStore(Directory('${docs.path}/confirmed_receipts'));
  }

  static String _id(String id) {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) {
      throw const FormatException();
    }
    return id;
  }

  String get today => clock()
      .toUtc()
      .add(const Duration(minutes: 330))
      .toIso8601String()
      .substring(0, 10);
  Directory _child(String parent, String student) =>
      Directory('${root.path}/${_id(parent)}/${_id(student)}');
  void logout(String parent) {
    final dir = Directory('${root.path}/${_id(parent)}');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }

  Iterable<File> _files(Directory dir) => dir.existsSync()
      ? dir.listSync(recursive: true, followLinks: false).whereType<File>()
      : const <File>[];
  File _pdf(File info) =>
      File(info.path.replaceFirst(RegExp(r'\.json$'), '.pdf'));
  void _remove(File info) {
    if (info.existsSync()) info.deleteSync();
    final pdf = _pdf(info);
    if (pdf.existsSync()) pdf.deleteSync();
  }

  bool validYear(FeeRow year) =>
      today.compareTo(year['startDate']) >= 0 &&
      today.compareTo(year['endDate']) <= 0;

  FeeRow? _read(File info) {
    try {
      final data = jsonDecode(info.readAsStringSync()) as FeeRow;
      if (validYear(data['year']) &&
          canDownload(data) &&
          _pdf(info).existsSync()) {
        return data;
      }
    } catch (_) {
      /* Invalid metadata is never sufficient to open a receipt. */
    }
    _remove(info);
    return null;
  }

  void cleanup() {
    for (final f in _files(root)) {
      if (f.path.endsWith('.json')) {
        _read(f);
      } else if (f.existsSync() &&
          (f.path.endsWith('.tmp') ||
              (f.path.endsWith('.pdf') &&
                  !File(
                    f.path.replaceFirst(RegExp(r'\.pdf$'), '.json'),
                  ).existsSync()))) {
        f.deleteSync();
      }
    }
  }

  void _write(File info, FeeRow metadata) {
    final temp = File('${info.path}.tmp');
    temp.writeAsStringSync(jsonEncode(metadata), flush: true);
    temp.renameSync(info.path);
  }

  void sync(String parent, FeeRow response) {
    final year = response['currentAcademicYear'];
    final child = _child(parent, response['studentId']);
    final eligible = {
      for (final p in (response['recentTransactions'] as List).cast<FeeRow>())
        if (canDownload(p)) p['receiptId']: p,
    };
    for (final info in _files(child).where((f) => f.path.endsWith('.json'))) {
      final data = _read(info);
      if (data == null) continue;
      final p = eligible[data['receiptId']];
      if (year == null ||
          !validYear(year) ||
          p == null ||
          data['schoolId'] != response['schoolId'] ||
          data['year']['id'] != year['id']) {
        _remove(info);
      } else {
        _write(info, {
          ...data,
          'year': year,
          'verifiedAt': clock().toUtc().toIso8601String(),
        });
      }
    }
  }

  List<FeeRow> offline(String parent, String student) {
    final rows = _files(_child(parent, student))
        .where((f) => f.path.endsWith('.json'))
        .map(_read)
        .whereType<FeeRow>()
        .toList();
    rows.sort(
      (a, b) => (b['paymentDate'] as String).compareTo(a['paymentDate']),
    );
    return rows;
  }

  Future<String> obtain({
    required String parent,
    required String student,
    required String school,
    required FeeRow year,
    required FeeRow payment,
    required bool Function() active,
    required Future<List<int>> Function()? fetch,
  }) async {
    if (!active() || !validYear(year) || !canDownload(payment)) {
      throw StateError('Unavailable');
    }
    final dir = Directory(
      '${_child(parent, student).path}/${_id(school)}/${_id(year['id'])}',
    );
    final info = File('${dir.path}/${_id(payment['receiptId'])}.json');
    final pdf = _pdf(info);
    if (info.existsSync()) {
      final data = _read(info);
      if (data != null) {
        final bytes = await pdf.readAsBytes();
        if (!active() || !info.existsSync()) throw StateError('Unavailable');
        if (sha256.convert(bytes).toString() == data['digest']) return pdf.path;
        _remove(info);
      }
    }
    if (fetch == null) throw StateError('Offline');
    final bytes = await fetch();
    if (!active() || !validYear(year)) throw StateError('Unavailable');
    if (bytes.length < 10 ||
        ascii.decode(bytes.take(5).toList(), allowInvalid: true) != '%PDF-' ||
        !latin1
            .decode(
              bytes
                  .skip(bytes.length > 1024 ? bytes.length - 1024 : 0)
                  .toList(),
            )
            .contains('%%EOF')) {
      throw const FormatException();
    }
    dir.createSync(recursive: true);
    final temp = File('${pdf.path}.tmp');
    temp.writeAsBytesSync(bytes, flush: true);
    temp.renameSync(pdf.path);
    _write(info, {
      ...payment,
      'schoolId': school,
      'year': year,
      'verifiedAt': clock().toUtc().toIso8601String(),
      'digest': sha256.convert(bytes).toString(),
    });
    return pdf.path;
  }

  static Future<List<int>> fetchPdf(String url) async {
    final response = await ApiService.transfer(
      const Duration(seconds: 30),
      (client) => client.get(Uri.parse(url)),
    );
    if (response.statusCode != 200) {
      throw const HttpException('Download failed');
    }
    return response.bodyBytes;
  }

  static Future<void> open(String path) async {
    final result = await OpenFilex.open(path);
    if (result.type != ResultType.done) throw StateError('Open failed');
  }
}
