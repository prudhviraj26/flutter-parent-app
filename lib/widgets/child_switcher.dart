import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../state/app_state.dart';
import '../constants/colors.dart';

class ChildSwitcher extends StatelessWidget {
  final VoidCallback onClose;

  const ChildSwitcher({super.key, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final children = appState.children;
    final currentChild = appState.currentChild;

    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(8),
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.36),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              const Expanded(child: Text('Switch student', style: TextStyle(fontWeight: FontWeight.w600))),
              IconButton(tooltip: 'Refresh students', icon: const Icon(Icons.refresh, size: 20),
                onPressed: () => appState.fetchLiveProfile(silent: true)),
              IconButton(tooltip: 'Close', icon: const Icon(Icons.close, size: 20), onPressed: onClose),
            ]),
            if (appState.profileIssue != null)
              const Text('Unable to refresh. Showing the last available list.')
            else if (children.isEmpty)
              const Text('No linked students. Contact your school office.'),
            for (final child in children)
              Material(
                borderRadius: BorderRadius.circular(12),
                color: child.id == currentChild.id
                    ? AppColors.primaryTeal.withValues(alpha: 0.1) : Colors.transparent,
                child: ListTile(
                  selected: child.id == currentChild.id,
                  selectedColor: AppColors.primaryTeal,
                  leading: CircleAvatar(
                    backgroundImage: appState.childAvatarBytesFor(child.id) == null
                        ? null : MemoryImage(appState.childAvatarBytesFor(child.id)!),
                    child: appState.childAvatarBytesFor(child.id) == null
                        ? Text(child.name.isEmpty ? 'S' : child.name.substring(0, 1)) : null,
                  ),
                  title: Text(child.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text([child.grade, if (child.enrollmentNo.isNotEmpty) 'GR ${child.enrollmentNo}']
                      .where((s) => s.trim().isNotEmpty).join(' / ')),
                  trailing: child.id == currentChild.id ? const Icon(Icons.check, color: AppColors.primaryTeal) : null,
                  onTap: () {
                    if (child.id != currentChild.id) appState.setCurrentChild(child);
                    onClose();
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
