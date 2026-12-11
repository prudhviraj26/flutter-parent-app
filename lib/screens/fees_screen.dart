import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../constants/colors.dart';
import '../services/api_service.dart';
import '../services/receipt_storage_service.dart';
import '../state/app_state.dart';
import '../widgets/safe_back_scope.dart';

class FeesScreen extends StatefulWidget {
  const FeesScreen({super.key});

  @override
  State<FeesScreen> createState() => _FeesScreenState();
}

class _FeesScreenState extends State<FeesScreen> {
  bool _isLoading = true;
  String? _error;
  int _selectedTab = 0; // 0 = Installments, 1 = Payment History
  String? _loadedStudentId;

  String? _academicYearId;
  String? _academicYearName;
  Map<String, dynamic> _summary = {};
  List<Map<String, dynamic>> _installments = [];
  List<Map<String, dynamic>> _payments = [];
  final Map<String, String> _cachedReceiptPaths = {};
  final Set<String> _downloadingReceiptIds = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadFees());
  }

  Future<void> _loadFees() async {
    final appState = Provider.of<AppState>(context, listen: false);
    final studentId = appState.currentChild.id;
    if (studentId.isEmpty) return;

    setState(() {
      _isLoading = true;
      _error = null;
      _loadedStudentId = studentId;
    });

    try {
      final res = await ApiService.get('/parent/children/$studentId/fees');
      final data = Map<String, dynamic>.from(res as Map);
      final yearId = (data['academicYearId'] ?? '').toString();

      if (yearId.isNotEmpty) {
        await ReceiptStorageService.cleanupPreviousAcademicYears(yearId);
      }

      final paymentsList = (data['recentTransactions'] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

      final cached = <String, String>{};
      if (yearId.isNotEmpty) {
        for (final p in paymentsList) {
          final receiptNo = (p['receiptNumber'] ?? '').toString();
          final receiptId = (p['receiptId'] ?? '').toString();
          if (receiptId.isNotEmpty && receiptNo.isNotEmpty) {
            final path = await ReceiptStorageService.getCachedReceiptPath(
              academicYearId: yearId,
              studentId: studentId,
              receiptNumber: receiptNo,
            );
            if (path != null) {
              cached[receiptId] = path;
            }
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _academicYearId = yearId.isNotEmpty ? yearId : null;
        _academicYearName = data['academicYearName']?.toString();
        _summary = Map<String, dynamic>.from(data['summary'] as Map? ?? {});
        _installments = (data['installments'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _payments = paymentsList;
        _cachedReceiptPaths
          ..clear()
          ..addAll(cached);
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  String _formatInr(dynamic paiseRaw) {
    final paise = (paiseRaw is num) ? paiseRaw.toDouble() : 0.0;
    final rupees = paise / 100.0;
    return NumberFormat.currency(
      locale: 'en_IN',
      symbol: '₹',
      decimalDigits: rupees % 1 == 0 ? 0 : 2,
    ).format(rupees);
  }

  String _formatDate(dynamic raw) {
    if (raw == null) return '—';
    final parsed = DateTime.tryParse(raw.toString());
    if (parsed == null) return '—';
    return DateFormat('dd MMM yyyy').format(parsed.toLocal());
  }

  Future<void> _handleReceiptTap(Map<String, dynamic> payment) async {
    final appState = Provider.of<AppState>(context, listen: false);
    final studentId = appState.currentChild.id;
    final receiptId = (payment['receiptId'] ?? '').toString();
    final receiptNo = (payment['receiptNumber'] ?? '').toString();
    final yearId = _academicYearId ?? 'current';

    if (receiptId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Receipt is not available for this payment.')),
      );
      return;
    }

    final existingPath = _cachedReceiptPaths[receiptId];
    if (existingPath != null) {
      await ReceiptStorageService.openReceipt(existingPath);
      return;
    }

    setState(() => _downloadingReceiptIds.add(receiptId));
    try {
      final res = await ApiService.get(
        '/parent/children/$studentId/fees/receipts/$receiptId/download',
      );
      if (res is Map && res['pdfReady'] == true && res['downloadUrl'] != null) {
        final savedPath = await ReceiptStorageService.downloadAndSaveReceipt(
          downloadUrl: res['downloadUrl'].toString(),
          academicYearId: yearId,
          studentId: studentId,
          receiptNumber: receiptNo.isNotEmpty ? receiptNo : receiptId,
        );
        if (!mounted) return;
        setState(() {
          _cachedReceiptPaths[receiptId] = savedPath;
          _downloadingReceiptIds.remove(receiptId);
        });
        await ReceiptStorageService.openReceipt(savedPath);
      } else {
        throw Exception(res?['message']?.toString() ?? 'Receipt PDF not ready yet.');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _downloadingReceiptIds.remove(receiptId));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final currentChild = appState.currentChild;
    if (_loadedStudentId != null && _loadedStudentId != currentChild.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadFees());
    }

    final totalAmount = (_summary['totalAmount'] as num?)?.toDouble() ?? 0;
    final totalPaid = (_summary['totalPaid'] as num?)?.toDouble() ?? 0;
    final totalBalance = (_summary['totalBalance'] as num?)?.toDouble() ?? 0;
    final progress = totalAmount > 0 ? (totalPaid / totalAmount).clamp(0.0, 1.0) : 0.0;

    return SafeBackScope(
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.secondaryOrange,
          foregroundColor: Colors.white,
          elevation: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'fees'.tr(),
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              Text(
                '${currentChild.grade} • ${currentChild.name}${_academicYearName != null ? ' ($_academicYearName)' : ''}',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.white.withValues(alpha: 0.9),
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: const Icon(LucideIcons.refreshCw, size: 20),
              onPressed: _loadFees,
            ),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator(color: AppColors.secondaryOrange))
            : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(LucideIcons.alertCircle, size: 40, color: Color(0xFFEF4444)),
                          const SizedBox(height: 12),
                          Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.textMuted)),
                          const SizedBox(height: 12),
                          ElevatedButton(
                            onPressed: _loadFees,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.secondaryOrange,
                              foregroundColor: Colors.white,
                            ),
                            child: Text('retry'.tr()),
                          ),
                        ],
                      ),
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: _loadFees,
                    color: AppColors.secondaryOrange,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                      children: [
                        // Summary Card
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x06000000),
                                blurRadius: 8,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: _buildSummaryMetric(
                                      'totalFee'.tr(),
                                      _formatInr(totalAmount),
                                      const Color(0xFF0F172A),
                                    ),
                                  ),
                                  Expanded(
                                    child: _buildSummaryMetric(
                                      'paid'.tr(),
                                      _formatInr(totalPaid),
                                      const Color(0xFF047857),
                                    ),
                                  ),
                                  Expanded(
                                    child: _buildSummaryMetric(
                                      'balanceDue'.tr(),
                                      _formatInr(totalBalance),
                                      totalBalance > 0
                                          ? const Color(0xFFD97706)
                                          : const Color(0xFF047857),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: LinearProgressIndicator(
                                  value: progress,
                                  minHeight: 7,
                                  backgroundColor: const Color(0xFFF1F5F9),
                                  valueColor: const AlwaysStoppedAnimation<Color>(
                                    AppColors.secondaryOrange,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        // Segmented Tabs: Installments | Payment History
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE2E8F0).withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: _buildTabPill(
                                  label: '${'installments'.tr()} (${_installments.length})',
                                  selected: _selectedTab == 0,
                                  onTap: () => setState(() => _selectedTab = 0),
                                ),
                              ),
                              Expanded(
                                child: _buildTabPill(
                                  label: '${'paymentHistory'.tr()} (${_payments.length})',
                                  selected: _selectedTab == 1,
                                  onTap: () => setState(() => _selectedTab = 1),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        if (_selectedTab == 0)
                          _installments.isEmpty
                              ? _buildEmptyState('noInstallments'.tr(), LucideIcons.receipt)
                              : Column(
                                  children: _installments.map(_buildInstallmentCard).toList(),
                                )
                        else
                          _payments.isEmpty
                              ? _buildEmptyState('noPayments'.tr(), LucideIcons.creditCard)
                              : Column(
                                  children: _payments.map(_buildPaymentCard).toList(),
                                ),
                      ],
                    ),
                  ),
      ),
    );
  }

  Widget _buildSummaryMetric(String label, String value, Color valueColor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: valueColor,
          ),
        ),
      ],
    );
  }

  Widget _buildTabPill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: selected ? AppColors.secondaryOrange : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.bold,
            color: selected ? Colors.white : const Color(0xFF475569),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(String message, IconData icon) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.secondaryOrange.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 32, color: AppColors.secondaryOrange),
          ),
          const SizedBox(height: 12),
          Text(
            message,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Color(0xFF475569),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInstallmentCard(Map<String, dynamic> inst) {
    final status = (inst['status'] ?? 'pending').toString().toLowerCase();
    final isPaid = status == 'paid';
    final isOverdue = status == 'overdue';

    final Color badgeBg = isPaid
        ? const Color(0xFFECFDF5)
        : isOverdue
            ? const Color(0xFFFEF2F2)
            : const Color(0xFFFFF7ED);
    final Color badgeText = isPaid
        ? const Color(0xFF047857)
        : isOverdue
            ? const Color(0xFFB91C1C)
            : const Color(0xFFC2410C);
    final String badgeLabel = isPaid
        ? 'Paid'
        : isOverdue
            ? 'Overdue'
            : status == 'partially_paid'
                ? 'Partial'
                : 'Pending';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isOverdue ? const Color(0xFFFECACA) : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  (inst['name'] ?? '').toString(),
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: badgeText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '${'dueOn'.tr()} ${_formatDate(inst['dueDate'])}',
            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          const Divider(height: 18, color: Color(0xFFF1F5F9)),
          _buildAmountRow('netPayable'.tr(), _formatInr(inst['netAmount']), const Color(0xFF0F172A)),
          const SizedBox(height: 4),
          _buildAmountRow('paid'.tr(), _formatInr(inst['paidAmount']), const Color(0xFF047857)),
          if (!isPaid) ...[
            const SizedBox(height: 4),
            _buildAmountRow(
              'remaining'.tr(),
              _formatInr(inst['outstandingAmount']),
              const Color(0xFFD97706),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAmountRow(String label, String amount, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B))),
        Text(
          amount,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color),
        ),
      ],
    );
  }

  String _formatPaymentMode(dynamic raw) {
    final str = (raw ?? '').toString().trim();
    if (str.isEmpty) return '—';
    return str
        .split(RegExp(r'[_\s]+'))
        .where((w) => w.isNotEmpty)
        .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
        .join(' ');
  }

  Widget _buildPaymentCard(Map<String, dynamic> payment) {
    final receiptId = (payment['receiptId'] ?? '').toString();
    final isCached = receiptId.isNotEmpty && _cachedReceiptPaths.containsKey(receiptId);
    final isDownloading = _downloadingReceiptIds.contains(receiptId);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _formatDate(payment['paymentDate']),
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${payment['receiptNumber'] ?? '—'} • ${_formatPaymentMode(payment['paymentMode'])}',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                _formatInr(payment['amountPaid']),
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 6),
              if (receiptId.isNotEmpty)
                InkWell(
                  onTap: isDownloading ? null : () => _handleReceiptTap(payment),
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppColors.secondaryOrange,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isDownloading)
                          const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        else
                          Icon(
                            isCached ? LucideIcons.fileCheck : LucideIcons.download,
                            size: 13,
                            color: Colors.white,
                          ),
                        const SizedBox(width: 5),
                        Text(
                          isCached ? 'openReceipt'.tr() : 'downloadReceipt'.tr(),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
