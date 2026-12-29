import '../services/api_service.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../constants/colors.dart';
import '../models/marksheet.dart';
import '../services/parent_api_service.dart';
import '../state/app_state.dart';
import '../utils/date_formatter.dart';
import '../widgets/safe_back_scope.dart';

class ExamResultsScreen extends StatefulWidget {
  const ExamResultsScreen({super.key, this.load});
  final Future<ExamResults> Function(String)? load;

  @override
  State<ExamResultsScreen> createState() => _ExamResultsScreenState();
}

class _ExamResultsScreenState extends State<ExamResultsScreen> {
  String? _year;
  String? _student;
  int? _revision;
  var _results = GlobalKey<_PublishedResultsState>();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final child = state.currentChild;
    if (_revision != state.yearRevision) {
      _revision = state.yearRevision;
      _results = GlobalKey<_PublishedResultsState>();
      _year = null;
    }
    final enabled =
        state.examinationsEnabled &&
        state.children.any((c) => c.id == child.id);
    return SafeBackScope(
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.primaryTeal,
          foregroundColor: Colors.white,
          elevation: 0,
          title: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'examResults'.tr(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              if (enabled)
                DefaultTextStyle(
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.85),
                  ),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          [
                            child.grade,
                            child.name,
                          ].where((part) => part.trim().isNotEmpty).join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (_student == child.id && _year != null)
                        Text(' ($_year)'),
                    ],
                  ),
                ),
            ],
          ),
          actions: [
            if (enabled)
              IconButton(
                tooltip: 'resultRefresh'.tr(),
                icon: const Icon(LucideIcons.refreshCw, size: 20),
                onPressed: () => _results.currentState?.refresh(),
              ),
          ],
        ),
        body: state.yearUnavailable ? Center(child: Text('noActiveYear'.tr())) : !enabled
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('resultUnavailable'.tr()),
                ),
              )
            : SafeArea(
                child: PublishedResults(
                  key: _results,
                  studentId: child.id,
                  currentGrade: child.grade,
                  onYear: (year) => setState(() {
                    _year = year;
                    _student = child.id;
                  }),
                  load: widget.load ?? ParentApiService.getExamResults,
                  translate: (key) => key.tr(),
                ),
              ),
      ),
    );
  }
}

class PublishedResults extends StatefulWidget {
  final String studentId;
  final String? currentGrade;
  final ValueChanged<String?>? onYear;
  final Future<ExamResults> Function(String) load;
  final String Function(String) translate;
  const PublishedResults({
    super.key,
    required this.studentId,
    this.currentGrade,
    this.onYear,
    required this.load,
    required this.translate,
  });
  @override
  State<PublishedResults> createState() => _PublishedResultsState();
}

class _PublishedResultsState extends State<PublishedResults> {
  List<Marksheet> sheets = [];
  List<Map<String, dynamic>> timetables = [];
  bool loading = true, failed = false, denied = false;
  int request = 0;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void didUpdateWidget(PublishedResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.studentId != widget.studentId) {
      refresh();
    }
  }

  Future<void>? _pending;
  String? _pendingStudent;

  Future<void> refresh() async {
    if (_pendingStudent == widget.studentId && _pending != null) return _pending!;
    _pendingStudent = widget.studentId;
    final pending = _pending = _fetch();
    try {
      await pending;
    } finally {
      if (_pending == pending) _pending = null;
    }
  }

  Future<void> _fetch() async {
    final current = ++request;
    setState(() {
      loading = true;
      failed = false;
      sheets = [];
    });
    try {
      final results = await widget.load(widget.studentId);
      if (!mounted || current != request) return;
      setState(() {
        sheets = results.results;
        timetables = results.timetables;
        loading = false;
      });
      widget.onYear?.call(results.year);
    } catch (e) {
      if (!mounted || current != request) return;
      setState(() {
        loading = false;
        denied = e is ApiFailure && e.denied;
        failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.translate;
    if (loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primaryTeal),
      );
    }
    return RefreshIndicator(
      color: AppColors.primaryTeal,
      onRefresh: refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (!failed)
            for (final table in timetables)
              Card(child: ExpansionTile(
                title: Text("Timetable / ${table['name']}"),
                subtitle: Text("${table['section']} / IST"),
                children: [
                  for (final slot in table['slots'] as List)
                    ListTile(
                      title: Text(slot['name']),
                      subtitle: Text("${(slot['date'] as String).split('-').reversed.join('-')}   ${slot['start']} - ${slot['end']}"),
                    ),
                  if ((table['instructions'] ?? '').isNotEmpty)
                    Padding(padding: const EdgeInsets.all(12), child: Text(table['instructions'])),
                ],
              )),
          if (failed)
            TextButton.icon(
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
              label: Text(t(denied ? 'loadDenied' : 'resultRetry')),
            )
          else if (sheets.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 60),
              child: Column(
                children: [
                  const Icon(
                    Icons.workspace_premium_outlined,
                    color: AppColors.primaryTeal,
                    size: 48,
                  ),
                  const SizedBox(height: 14),
                  Text(t('examResultsEmpty'), textAlign: TextAlign.center),
                  TextButton(
                    onPressed: refresh,
                    child: Text(t('resultRefresh')),
                  ),
                ],
              ),
            )
          else ...[
            for (final sheet in sheets)
              Card(
                key: ValueKey(sheet.id),
                elevation: 0,
                color: AppColors.card,
                clipBehavior: Clip.antiAlias,
                margin: const EdgeInsets.only(bottom: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: AppColors.border),
                ),
                child: ExpansionTile(
                  shape: const Border(),
                  collapsedShape: const Border(),
                  collapsedIconColor: AppColors.textMuted,
                  iconColor: AppColors.primaryTeal,
                  title: Text(
                    sheet.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: AppColors.primaryTealDark,
                    ),
                  ),
                  subtitle: Text(
                    [
                      if (sheet.section.replaceAll(' · ', ' ').trim() !=
                          widget.currentGrade)
                        sheet.section,
                      '${t("published")} · ${DateFormatter.formatDisplayDate(sheet.publishedAt)}',
                      if (sheet.revisedAt != null)
                        'Revised ${DateFormatter.formatDisplayDate(sheet.revisedAt!.toLocal())} at ${TimeOfDay.fromDateTime(sheet.revisedAt!.toLocal()).format(context)}',
                    ].join('\n'),
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                  children: [
                    _row(t('subject'), t('resultValue'), header: true),
                    for (final m in sheet.subjects)
                      _row(
                        m.name,
                        m.absent
                            ? t('absent')
                            : m.maximum == null
                            ? m.value
                            : '${m.value} / ${m.maximum}',
                        failed: m.failed || m.belowPass,
                    note: m.summary.isNotEmpty ? m.summary : m.belowPass ? t('resultBelowPass') : null,
                      ),
                    if (sheet.summary.isNotEmpty)
                      _row('Result', sheet.summary, header: true),
                    if (sheet.total != null)
                      _row(t('resultTotal'), sheet.total!, header: true)
                    else if (sheet.subjects.any(
                      (m) => m.maximum != null && m.absent,
                    ))
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          t('resultNoTotal'),
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 13,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _row(String label, String value, {bool header = false, String? note, bool failed = false}) {
    final style = TextStyle(
      fontSize: 14,
      fontWeight: header ? FontWeight.w700 : FontWeight.w500,
      color: header ? AppColors.primaryTealDark : AppColors.textMain,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: header
            ? AppColors.primaryTeal.withValues(alpha: 0.07)
            : AppColors.card,
        border: const Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          Expanded(flex: 5, child: Text(label, style: style)),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(value, textAlign: TextAlign.end, style: style),
                if (note != null)
                  Text(
                    note,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 12,
                      color: failed ? AppColors.error : AppColors.textMuted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
