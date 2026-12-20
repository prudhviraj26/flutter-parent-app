import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../constants/colors.dart';
import '../models/marksheet.dart';
import '../services/parent_api_service.dart';
import '../state/app_state.dart';
import '../utils/date_formatter.dart';
import '../widgets/safe_back_scope.dart';

class ExamResultsScreen extends StatelessWidget {
  const ExamResultsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final child = state.currentChild;
    final enabled =
        state.examinationsEnabled &&
        state.children.any((c) => c.id == child.id);
    return SafeBackScope(
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.primaryTeal,
          foregroundColor: Colors.white,
          title: Text(
            'examResults'.tr(),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        body: !enabled
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('resultUnavailable'.tr()),
                ),
              )
            : SafeArea(
                child: Column(
                  children: [
                    Container(
                      color: AppColors.card,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.school_outlined,
                            color: AppColors.primaryTeal,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: state.children.length == 1
                                ? Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                    ),
                                    child: Text(
                                      child.name,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  )
                                : DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      isExpanded: true,
                                      value: child.id,
                                      items: [
                                        for (final c in state.children)
                                          DropdownMenuItem(
                                            value: c.id,
                                            child: Text(
                                              c.name,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                      ],
                                      onChanged: (id) {
                                        if (id != null && id != child.id) {
                                          state.switchToChildById(id);
                                        }
                                      },
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: PublishedResults(
                        studentId: child.id,
                        load: ParentApiService.getExamResults,
                        translate: (key) => key.tr(),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class PublishedResults extends StatefulWidget {
  final String studentId;
  final Future<List<Marksheet>> Function(String) load;
  final String Function(String) translate;
  const PublishedResults({
    super.key,
    required this.studentId,
    required this.load,
    required this.translate,
  });
  @override
  State<PublishedResults> createState() => _PublishedResultsState();
}

class _PublishedResultsState extends State<PublishedResults> {
  List<Marksheet> sheets = [];
  String? year;
  bool loading = true, failed = false;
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
      year = null;
      refresh();
    }
  }

  Future<void> refresh() async {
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
        sheets = results;
        if (!sheets.any((s) => s.year == year)) year = sheets.firstOrNull?.year;
        loading = false;
      });
    } catch (_) {
      if (!mounted || current != request) return;
      setState(() {
        loading = false;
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
    final years = sheets.map((s) => s.year).toSet();
    final visible = sheets.where((s) => s.year == year);
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (failed)
            TextButton.icon(
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
              label: Text(t('resultRetry')),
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
            Row(
              children: [
                Expanded(
                  child: years.length == 1
                      ? Text(
                          '${t("resultYear")} · $year',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        )
                      : DropdownButton<String>(
                          isExpanded: true,
                          value: year,
                          items: [
                            for (final y in years)
                              DropdownMenuItem(
                                value: y,
                                child: Text('${t("resultYear")} · $y'),
                              ),
                          ],
                          onChanged: (v) => setState(() => year = v),
                        ),
                ),
                IconButton(
                  tooltip: t('resultRefresh'),
                  onPressed: refresh,
                  icon: const Icon(Icons.refresh, color: AppColors.primaryTeal),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final sheet in visible)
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
                  initiallyExpanded: sheet == visible.first,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  iconColor: AppColors.primaryTeal,
                  title: Text(
                    sheet.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: AppColors.primaryTealDark,
                    ),
                  ),
                  subtitle: Text(
                    '${sheet.section}\n${t("published")} · ${DateFormatter.formatDisplayDate(sheet.publishedAt)}',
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
                        note: m.belowPass ? t('resultBelowPass') : null,
                      ),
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

  Widget _row(String label, String value, {bool header = false, String? note}) {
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
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.error,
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
