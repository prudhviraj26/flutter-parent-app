import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_parent_app/models/fee_schedule.dart';
import 'package:school_parent_app/services/receipt_storage_service.dart';

void main() {
  final year = {'id': 'y', 'startDate': '2026-04-01', 'endDate': '2027-03-31'};
  final FeeRow payment = {
    'receiptId': 'r',
    'status': 'recorded',
    'paymentMode': 'dd',
    'chequeStatus': 'cleared',
    'receiptStatus': 'active',
    'pdfReady': true,
    'paymentDate': '2026-05-03',
    'academicYearId': 'old',
  };
  late ReceiptStore store;
  late DateTime now;
  late int downloads;
  setUp(() {
    now = DateTime.utc(2027, 3, 31, 18, 29);
    downloads = 0;
    store = ReceiptStore(
      Directory.systemTemp.createTempSync('receipt_test'),
      clock: () => now,
    );
  });
  tearDown(() => store.root.deleteSync(recursive: true));
  Future<String> get({
    String child = 'a',
    bool offline = false,
    FeeRow? period,
    FeeRow? transaction,
  }) => store.obtain(
    parent: 'p',
    student: child,
    school: 's',
    year: period ?? year,
    payment: transaction ?? payment,
    active: () => true,
    fetch: offline
        ? null
        : () async {
            downloads++;
            return ascii.encode('%PDF-1.4\n%%EOF');
          },
  );
  test('reissued cleared receipt requires a new download', () async {
    final old = await get();
    final replacement = {...payment, 'receiptId': 'reissued'};
    store.sync('p', {
      'studentId': 'a',
      'schoolId': 's',
      'currentAcademicYear': year,
      'recentTransactions': [
        {...payment, 'status': 'cancelled'},
        replacement,
      ],
    });
    expect(File(old).existsSync(), isFalse);
    expect(await get(transaction: replacement), isNot(old));
    expect(downloads, 2);
  });
  test('pending, bounced and cancelled never allow downloads', () {
    for (final mode in ['cheque', 'dd']) {
      expect(
        canDownload({
          ...payment,
          'paymentMode': mode,
          'chequeStatus': 'pending',
        }),
        isFalse,
      );
      expect(
        PaymentState.of({
          ...payment,
          'paymentMode': mode,
          'chequeStatus': 'bounced',
          'status': 'cancelled',
        }),
        PaymentState.bounced,
      );
    }
    expect(canDownload({...payment, 'status': 'cancelled'}), isFalse);
  });
  test(
    'repeat and offline access use one transfer, corrupt copy is replaced',
    () async {
      final path = await get();
      expect(await get(), path);
      expect(await get(offline: true), path);
      expect(downloads, 1);
      File(path).writeAsStringSync('bad');
      await get();
      expect(downloads, 2);
    },
  );
  test(
    'cancellation evicts only matching child, logout removes remainder',
    () async {
      final a = await get();
      final b = await get(child: 'b');
      store.sync('p', {
        'studentId': 'a',
        'schoolId': 's',
        'currentAcademicYear': year,
        'recentTransactions': [
          {...payment, 'status': 'cancelled'},
        ],
      });
      expect(File(a).existsSync(), isFalse);
      expect(File(b).existsSync(), isTrue);
      expect(store.offline('p', 'b'), hasLength(1));
      expect(store.offline('other', 'b'), isEmpty);
      store.logout('p');
      expect(File(b).existsSync(), isFalse);
    },
  );
  test(
    'payment year remains valid through end date in IST, independent of fee year',
    () async {
      final a = await get();
      final b = await get(
        child: 'b',
        period: {...year, 'endDate': '2027-05-31'},
      );
      store.cleanup();
      expect(File(a).existsSync(), isTrue);
      now = now.add(const Duration(minutes: 1));
      store.cleanup();
      expect(File(a).existsSync(), isFalse);
      expect(File(b).existsSync(), isTrue);
    },
  );
}
