import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../constants/colors.dart';
import '../models/fee_schedule.dart';
import '../services/api_service.dart';
import '../services/receipt_storage_service.dart';
import '../state/app_state.dart';
import '../widgets/safe_back_scope.dart';

class FeesScreen extends StatefulWidget {
  const FeesScreen({super.key, this.load});
  final Future<FeeRow> Function(String)? load;

  @override
  State<FeesScreen> createState() => _FeesScreenState();
}

class _FeesScreenState extends State<FeesScreen> {
  bool _isLoading = true;
  String? _error;
  int _selectedTab = 0; // 0 = Installments, 1 = Payment History
  String? _loadedStudentId;
  StreamSubscription<FeeRow>? _updates;

  @override
  void initState() {
    super.initState();
    if (widget.load == null) {
      final app = context.read<AppState>();
      _updates = app.feeUpdates.listen((data) {
        if (!mounted ||
            data['studentId'] != _loadedStudentId ||
            app.currentChild.id != _loadedStudentId ||
            !app.loggedIn) {
          return;
        }
        if (_isLoading ||
            _offline ||
            _error != null ||
            data['currentAcademicYearId'] != _yearId) {
          _request++;
        }
        setState(() => _applyFees(data));
      });
    }
  }

  @override
  void dispose() {
    _updates?.cancel();
    super.dispose();
  }

  void _applyFees(FeeRow data) {
    final reset =
        _isLoading || _offline || _yearId != data['currentAcademicYearId'];
    _offline = false;
    _error = null;
    _school = data['schoolId'] ?? '';
    _period = data['currentAcademicYear'] ?? {};
    _years = (data['academicYears'] as List).cast<FeeRow>();
    _allPayments = (data['recentTransactions'] as List).cast<FeeRow>();
    _allInstallments = (data['installments'] as List).cast<FeeRow>();
    if (reset) _resetSchedule(data['currentAcademicYearId']);
    _isLoading = false;
  }

  int _request = 0;
  List<FeeRow> _years = [];
  String? _yearId;
  String? _expanded;
  bool _showPaid = false;
  bool _showPrevious = false;
  List<FeeRow> _allPayments = [];
  List<FeeRow> _allInstallments = [];
  bool _offline = false;
  String _school = '';
  FeeRow _period = {};
  final Set<String> _downloadingReceiptIds = {};

  FeeRow get _year =>
      _years.firstWhere((y) => y['id'] == _yearId, orElse: () => {});
  FeeRow get _summary => _year['summary'] ?? {};
  List<FeeRow> get _payments => _allPayments;
  bool _matches(FeeRow row) => row['academicYearId'] == _yearId;

  void _resetSchedule(String? id) {
    _downloadingReceiptIds.clear();
    _yearId = id;
    _expanded = null;
    _showPrevious = false;
    _showPaid = !_allInstallments
        .where(_matches)
        .any(
          (r) => r['outstandingAmount'] > 0 || (r['pendingAmount'] ?? 0) > 0,
        );
  }

  int? _revision;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = Provider.of<AppState>(context);
    final id = state.currentChild.id;
    if (id != _loadedStudentId || _revision != state.yearRevision) {
      _revision = state.yearRevision;
      _loadedStudentId = id;
      _selectedTab = 0;
      _yearId = null;
      _years = [];
      _allInstallments = [];
      _allPayments = [];
      _offline = false;
      _loadFees();
    }
  }

  Future<void> _loadFees() async {
    final studentId = _loadedStudentId;
    if (studentId == null || studentId.isEmpty) return;
    final request = ++_request;
    bool active() =>
        mounted &&
        request == _request &&
        context.read<AppState>().currentChild.id == studentId;
    setState(() {
      _isLoading = true;
      _error = null;
      _downloadingReceiptIds.clear();
    });
    final app = context.read<AppState>();
    try {
      final data = await (widget.load ?? app.loadFees)(studentId);
      if (!active()) return;
      if (data['studentId'] != studentId) throw const FormatException();
      setState(() => _applyFees(data));
    } catch (e) {
      if (!active()) return;
      final owner = e is NetworkUnavailable ? app.receiptOwner : null;
      if (owner != null) {
        try {
          final store = await app.receiptStore;
          if (!active() || app.receiptOwner != owner) return;
          final rows = store.offline(owner, studentId);
          if (rows.isNotEmpty) {
            setState(() {
              _offline = true;
              _selectedTab = 1;
              _years = [];
              _allPayments = rows;
              _allInstallments = [];
              _isLoading = false;
            });
            return;
          }
        } catch (_) {
          /* Use normal retry screen when cache is unavailable. */
        }
      }
      if (!active()) return;
      setState(() {
        _error = (e is ApiFailure && e.denied ? 'loadDenied' : 'feeLoadError').tr();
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
    return DateFormat(
      'dd MMM yyyy',
      Localizations.localeOf(context).languageCode,
    ).format(parsed);
  }

  Future<void> _handleReceiptTap(FeeRow payment) async {
    final app = context.read<AppState>();
    final owner = app.receiptOwner;
    final student = app.currentChild.id;
    final id = payment['receiptId'] as String;
    final request = _request;
    final offline = _offline;
    bool active() =>
        mounted &&
        request == _request &&
        owner == app.receiptOwner &&
        _loadedStudentId == student &&
        app.currentChild.id == student &&
        (offline || app.receiptActive(student, id));
    if (owner == null || !active() || _downloadingReceiptIds.contains(id)) {
      return;
    }
    setState(() => _downloadingReceiptIds.add(id));
    try {
      if (offline) {
        final verified = DateTime.parse(payment['verifiedAt']).toLocal();
        final stamp = DateFormat(
          'dd MMM yyyy, HH:mm',
          context.locale.languageCode,
        ).format(verified);
        final accepted = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('payOffline'.tr()),
            content: Text('payWarning'.tr(args: [stamp])),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text('cancel'.tr()),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('payOpen'.tr()),
              ),
            ],
          ),
        );
        if (accepted != true || !active()) return;
      }
      final store = await app.receiptStore;
      final path = await store.obtain(
        parent: owner,
        student: student,
        school: offline ? payment['schoolId'] : _school,
        year: offline ? payment['year'] : _period,
        payment: payment,
        active: active,
        fetch: offline
            ? null
            : () async {
                final res = await ApiService.get(
                  '/parent/children/$student/fees/receipts/$id/download',
                );
                if (!active() || res['pdfReady'] != true) {
                  throw StateError('Unavailable');
                }
                return ReceiptStore.fetchPdf(res['downloadUrl']);
              },
      );
      if (active()) await ReceiptStore.open(path);
    } catch (_) {
      if (mounted && request == _request) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('payError'.tr())));
      }
    } finally {
      if (mounted && request == _request) {
        setState(() => _downloadingReceiptIds.remove(id));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final currentChild = appState.currentChild;
    final schedule = FeeSchedule(_allInstallments.where(_matches));
    final grade = (_year['grade'] ?? '') == ''
        ? currentChild.grade
        : "${_year['grade']} ${_year['section']}";
    final totalAmount = (_summary['totalAmount'] as num?)?.toDouble() ?? 0;
    final totalPaid = (_summary['totalPaid'] as num?)?.toDouble() ?? 0;
    final totalBalance = (_summary['totalBalance'] as num?)?.toDouble() ?? 0;
    final progress = totalAmount > 0
        ? (totalPaid / totalAmount).clamp(0.0, 1.0)
        : 0.0;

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
                '$grade • ${currentChild.name}${_year.isNotEmpty ? " (${_year['name']})" : ""}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
              onPressed: _isLoading ? null : _loadFees,
            ),
          ],
        ),
        body: _isLoading || _loadedStudentId != currentChild.id
            ? const Center(
                child: CircularProgressIndicator(
                  color: AppColors.secondaryOrange,
                ),
              )
            : _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        LucideIcons.alertCircle,
                        size: 40,
                        color: Color(0xFFEF4444),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.textMuted),
                      ),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: _loadFees,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.secondaryOrange,
                          foregroundColor: Colors.white,
                        ),
                        child: Text('feeRetry'.tr()),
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
                    if (_offline)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        child: Text('payOfflineNotice'.tr()),
                      )
                    else if (_year['assigned'] != true)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text('feeUnassigned'.tr()),
                      )
                    else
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
                                    'feePaidAmount'.tr(),
                                    _formatInr(totalPaid),
                                    const Color(0xFF047857),
                                  ),
                                ),
                                Expanded(
                                  child: _buildSummaryMetric(
                                    'feeBalance'.tr(),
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
                            const SizedBox(height: 10),
                            _notice(schedule),
                          ],
                        ),
                      ),
                    const SizedBox(height: 14),
                    if (!_offline) _previousYears(),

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
                              label: _offline
                                  ? 'installments'.tr()
                                  : "${'installments'.tr()} (${schedule.count})",
                              selected: _selectedTab == 0,
                              onTap: () {
                                if (_offline) {
                                  _loadFees();
                                } else {
                                  setState(() => _selectedTab = 0);
                                }
                              },
                            ),
                          ),
                          Expanded(
                            child: _buildTabPill(
                              label:
                                  '${'feeHistory'.tr()} (${_payments.length})',
                              selected: _selectedTab == 1,
                              onTap: () => setState(() => _selectedTab = 1),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    if (_selectedTab == 0) ...[
                      if (schedule.count == 0 && _year['assigned'] == true)
                        _buildEmptyState(
                          'noInstallments'.tr(),
                          LucideIcons.receipt,
                        ),
                      for (final item in schedule.open)
                        _buildInstallmentCard(item),
                      if (schedule.paid.isNotEmpty) ...[
                        _panel(
                          () => setState(() {
                            _showPaid = !_showPaid;
                            if (!_showPaid) _expanded = null;
                          }),
                          [
                            Row(
                              children: [
                                const Icon(
                                  Icons.check_circle_outline,
                                  color: AppColors.success,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'feePaidGroup'.tr(
                                      args: [schedule.paid.length.toString()],
                                    ),
                                  ),
                                ),
                                _arrow(_showPaid),
                              ],
                            ),
                          ],
                        ),
                        if (_showPaid)
                          for (final item in schedule.paid)
                            _buildInstallmentCard(item),
                      ],
                    ] else
                      _payments.isEmpty
                          ? _buildEmptyState(
                              'noPayments'.tr(),
                              LucideIcons.creditCard,
                            )
                          : Column(
                              children: _payments
                                  .map(_buildPaymentCard)
                                  .toList(),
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

  Widget _notice(FeeSchedule schedule) {
    final due = schedule.priority;
    final pending = _summary['pendingAmount'] ?? 0;
    final overdue = due.firstOrNull?.state == InstallmentState.overdue;
    final amount = due.fold<int>(0, (sum, i) => sum + i.balance);
    return Column(
      children: [
        if (due.isNotEmpty)
          Row(
            children: [
              if (overdue) ...[
                const Icon(
                  Icons.warning_amber_rounded,
                  size: 17,
                  color: AppColors.error,
                ),
                const SizedBox(width: 5),
              ],
              Expanded(
                child: _buildAmountRow(
                  overdue
                      ? 'feeLateCount'.tr(args: [due.length.toString()])
                      : due.first.state == InstallmentState.today
                      ? 'feeDueToday'.tr()
                      : 'feeNext'.tr(args: [_formatDate(due.first.date)]),
                  _formatInr(amount),
                  overdue ? const Color(0xFFB91C1C) : AppColors.primaryTeal,
                ),
              ),
            ],
          ),
        if (pending > 0)
          _buildAmountRow(
            'feeClearance'.tr(),
            _formatInr(pending),
            AppColors.primaryTeal,
          )
        else if (_summary['totalBalance'] == 0)
          Text(
            'feeYearPaid'.tr(),
            style: const TextStyle(
              color: AppColors.primaryTeal,
              fontWeight: FontWeight.w600,
            ),
          ),
      ],
    );
  }

  Widget _previousYears() {
    final older = _years
        .where(
          (y) =>
              y['id'] != _yearId &&
              (y['summary']['totalBalance'] > 0 ||
                  y['summary']['pendingAmount'] > 0),
        )
        .toList();
    if (older.isEmpty) {
      return const SizedBox.shrink();
    }
    final balance = older.fold<int>(
      0,
      (sum, y) => sum + (y['summary']['totalBalance'] as int),
    );
    final pending = older.fold<int>(
      0,
      (sum, y) => sum + (y['summary']['pendingAmount'] as int),
    );
    return _panel(() => setState(() => _showPrevious = !_showPrevious), [
      Row(
        children: [
          Expanded(
            child: Text(
              'feePrevious'.tr(),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (balance > 0)
            Text(
              _formatInr(balance),
              style: const TextStyle(
                color: AppColors.primaryTealDark,
                fontWeight: FontWeight.bold,
              ),
            ),
          _arrow(_showPrevious),
        ],
      ),
      if (pending > 0)
        _buildAmountRow(
          'feeClearance'.tr(),
          _formatInr(pending),
          AppColors.primaryTeal,
        ),
      if (_showPrevious)
        for (final year in older) ...[
          const Divider(color: AppColors.border),
          _buildAmountRow(
            year['name'],
            _formatInr(year['summary']['totalBalance']),
            AppColors.textMain,
          ),
          for (final row in _allInstallments.where(
            (r) =>
                r['academicYearId'] == year['id'] &&
                (r['outstandingAmount'] > 0 || (r['pendingAmount'] ?? 0) > 0),
          ))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                children: [
                  _buildAmountRow(
                    row['name'],
                    _formatInr(row['outstandingAmount']),
                    AppColors.primaryTealDark,
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      "${'dueOn'.tr()} ${_formatDate(row['dueDate'])}",
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                  if ((row['lateFeeAmount'] ?? 0) > 0)
                    _buildAmountRow(
                      'feeLateIncluded'.tr(),
                      _formatInr(row['lateFeeAmount']),
                      AppColors.error,
                    ),
                  if ((row['pendingAmount'] ?? 0) > 0)
                    _buildAmountRow(
                      'feeClearance'.tr(),
                      _formatInr(row['pendingAmount']),
                      AppColors.primaryTeal,
                    ),
                ],
              ),
            ),
        ],
      if (balance > 0) ...[
        const Divider(color: AppColors.border),
        _buildAmountRow(
          'feeOutstanding'.tr(),
          _formatInr(balance + (_summary['totalBalance'] ?? 0)),
          AppColors.textMain,
        ),
      ],
    ]);
  }

  Widget _arrow(bool expanded) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: Icon(
      expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
      size: 16,
      color: AppColors.textMuted,
    ),
  );

  Widget _panel(VoidCallback tap, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: AppColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: tap,
        child: AnimatedSize(
          duration: const Duration(milliseconds: 180),
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(children: children),
          ),
        ),
      ),
    ),
  );

  Widget _buildInstallmentCard(Installment item) {
    final inst = item.row;
    final expanded = _expanded == inst['id'];
    final lateFees = (inst['lateFees'] as List? ?? const []).whereType<FeeRow>();
    final discount = inst['concessionAmount'] ?? 0;
    final lateAmount = inst['lateFeeAmount'] ?? 0;
    final color = switch (item.state) {
      InstallmentState.overdue => AppColors.error,
      InstallmentState.today || InstallmentState.partial => AppColors.warning,
      InstallmentState.paid => AppColors.success,
      _ => AppColors.primaryTeal,
    };
    return _panel(
      () => setState(() => _expanded = expanded ? null : inst['id']),
      [
        Row(
          children: [
            Expanded(
              child: Text(
                inst['name'],
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textMain,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _formatInr(item.amount),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: item.state == InstallmentState.paid
                    ? const Color(0xFF047857)
                    : AppColors.textMain,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${'dueOn'.tr()} ${_formatDate(item.date)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      item.state.label.tr(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: switch (item.state) {
                          InstallmentState.overdue => const Color(0xFFB91C1C),
                          InstallmentState.paid => const Color(0xFF047857),
                          InstallmentState.today ||
                          InstallmentState.partial => const Color(0xFFC2410C),
                          _ => AppColors.primaryTealDark,
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _arrow(expanded),
          ],
        ),
        if (!expanded && lateAmount > 0)
          _buildAmountRow(
            'feeLateIncluded'.tr(),
            _formatInr(lateAmount),
            AppColors.error,
          ),
        if (expanded) ...[
          const Divider(color: AppColors.border),
          _buildAmountRow(
            'feeInstallmentAmount'.tr(),
            _formatInr(inst['baseAmount'] ?? inst['netAmount']),
            AppColors.textMain,
          ),
          if (discount > 0)
            _buildAmountRow(
              'feeDiscountApplied'.tr(),
              '-${_formatInr(discount)}',
              AppColors.success,
            ),
          for (final fee in lateFees) _lateFeeDetail(fee),
          if (discount > 0 || lateFees.isNotEmpty)
            _buildAmountRow(
              'feeNetTotal'.tr(),
              _formatInr(inst['netAmount']),
              AppColors.textMain,
            ),
          _buildAmountRow(
            'feePaidAmount'.tr(),
            _formatInr(inst['paidAmount']),
            const Color(0xFF047857),
          ),
          if (item.pending > 0)
            _buildAmountRow(
              'feeClearance'.tr(),
              _formatInr(item.pending),
              AppColors.primaryTeal,
            ),
          _buildAmountRow(
            'remaining'.tr(),
            _formatInr(item.balance),
            AppColors.textMain,
          ),
        ],
      ],
    );
  }

  Widget _lateFeeDetail(FeeRow fee) {
    final waived = fee['status'] == 'waived';
    final label = waived
        ? 'feeLateWaived'
        : fee['automatic'] == true ? 'feeLateAuto' : 'feeLateManual';
    final notes = [
      if (fee['graceEnd'] != null)
        'feeLateGrace'.tr(args: [_formatDate(fee['graceEnd'])]),
      if (fee['annualRate'] != null && fee['days'] != null)
        'feeLateRate'.tr(args: [
          fee['annualRate'].toString(),
          fee['days'].toString(),
        ]),
      if (fee['through'] != null)
        'feeLateThrough'.tr(args: [_formatDate(fee['through'])]),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildAmountRow(
            label.tr(),
            _formatInr(fee['amount']),
            waived ? AppColors.success : AppColors.error,
          ),
          if (notes.isNotEmpty)
            Text(
              notes.join(' \u00b7 '),
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
        ],
      ),
    );
  }

  Widget _buildAmountRow(String label, String amount, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted),
          ),
        ),
        Text(
          amount,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }

  String _formatPaymentMode(dynamic raw) => switch (raw) {
    'upi_manual' || 'upi' => 'feeUpi'.tr(),
    'dd' => 'feeDd'.tr(),
    'cash' => 'payCash'.tr(),
    'cheque' => 'payCheque'.tr(),
    'bank_transfer' => 'payBank'.tr(),
    'card' => 'payCard'.tr(),
    _ => '—',
  };

  Widget _buildPaymentCard(FeeRow p) {
    final state = PaymentState.of(p);
    final confirmed = state == PaymentState.confirmed;
    final busy = _downloadingReceiptIds.contains(p['receiptId']);
    final color = switch (state) {
      PaymentState.confirmed => const Color(0xFF047857),
      PaymentState.pending => const Color(0xFFC2410C),
      _ => const Color(0xFFB91C1C),
    };
    final yearId = _offline ? p['year']['id'] : _yearId;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _formatDate(p['paymentDate']),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: AppColors.textMain,
                  ),
                ),
              ),
              Flexible(
                child: Text(
                  _formatInr(p['amountPaid']),
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: AppColors.textMain,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            "${p['receiptNumber'] ?? '—'} • ${_formatPaymentMode(p['paymentMode'])}",
            style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
          if (p['academicYearId'] != yearId && p['feeAcademicYearName'] != null)
            Text(
              'payAgainst'.tr(args: [p['feeAcademicYearName']]),
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    state.label.tr(),
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (confirmed &&
                    p['receiptStatus'] == 'active' &&
                    p['receiptId'] != null)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.secondaryOrange,
                          foregroundColor: AppColors.textMain,
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        ),
                        onPressed: busy || !canDownload(p)
                            ? null
                            : () => _handleReceiptTap(p),
                        icon: busy
                            ? const SizedBox.square(
                                dimension: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(LucideIcons.download, size: 15),
                        label: Text(
                          'download'.tr(),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (!canDownload(p))
                        Text(
                          'payPreparing'.tr(),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textMuted,
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
