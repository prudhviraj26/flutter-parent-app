import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import '../constants/colors.dart';
import '../state/app_state.dart';

/// Retain usable data on a transient failure. A rejected request must not
/// show the previous copy as if access had been verified.
class LoadGuard extends StatefulWidget {
  final LoadIssue? issue;
  final bool hasData;
  final Future<void> Function() retry;
  final Widget child;

  const LoadGuard({
    super.key,
    required this.issue,
    required this.hasData,
    required this.retry,
    required this.child,
  });

  @override
  State<LoadGuard> createState() => _LoadGuardState();
}

class _LoadGuardState extends State<LoadGuard> {
  bool waiting = false;

  Future<void> _retry() async {
    if (waiting) return;
    setState(() => waiting = true);
    try {
      await widget.retry();
    } finally {
      if (mounted) setState(() => waiting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final denied = widget.issue == LoadIssue.denied;
    final key = denied
        ? 'loadDenied'
        : widget.hasData
        ? 'loadStale'
        : 'loadFailed';
    final action = TextButton.icon(
      onPressed: waiting ? null : _retry,
      icon: waiting
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh, size: 18),
      label: Text(key.tr(), textAlign: TextAlign.center),
      style: TextButton.styleFrom(foregroundColor: AppColors.primaryTeal),
    );
    if (widget.issue != null && (denied || !widget.hasData)) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: action,
        ),
      );
    }
    return Column(
      children: [
        if (widget.issue != null) action,
        Expanded(key: const ValueKey('content'), child: widget.child),
      ],
    );
  }
}
