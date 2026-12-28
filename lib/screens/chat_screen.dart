import '../widgets/load_guard.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:easy_localization/easy_localization.dart';
import '../state/app_state.dart';
import '../models/models.dart';
import '../utils/date_formatter.dart';
import '../constants/colors.dart';
import '../widgets/bottom_nav.dart';
import '../widgets/safe_back_scope.dart';
import '../services/notification_navigation_service.dart';

class TalkToTeacherScreen extends StatefulWidget {
  const TalkToTeacherScreen({super.key});

  @override
  State<TalkToTeacherScreen> createState() => _TalkToTeacherScreenState();
}

bool _canPoll(BuildContext context) =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    ModalRoute.isCurrentOf(context) == true;

class _TalkToTeacherScreenState extends State<TalkToTeacherScreen> {
  String _activeFilter = 'all'; // 'all' or 'unread'
  Timer? _threadListTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final appState = Provider.of<AppState>(context, listen: false);
      appState.fetchChatForActiveChild();
    });
    // Auto-refresh conversation list every 8 seconds while screen is open
    _threadListTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (mounted && _canPoll(context)) {
        final appState = Provider.of<AppState>(context, listen: false);
        appState.fetchChatForActiveChild();
      }
    });
  }

  @override
  void dispose() {
    _threadListTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    final allTeachers = List<Teacher>.from(appState.teachers);
    // Limit chatting to Class Teacher only
    final classTeachers = allTeachers.where((t) => t.isClassTeacher).toList();
    final displayedTeachers = classTeachers.isNotEmpty ? classTeachers : (allTeachers.isNotEmpty ? [allTeachers.first] : <Teacher>[]);

    // Sort descending by lastMessageAt or creation date
    displayedTeachers.sort((a, b) {
      final aDate = a.lastMessageAt ?? DateTime(2000);
      final bDate = b.lastMessageAt ?? DateTime(2000);
      return bDate.compareTo(aDate);
    });

    final totalUnread = appState.unreadTeacherMessagesCount;

    final filteredTeachers = _activeFilter == 'unread'
        ? displayedTeachers.where((t) => t.unreadCount > 0 || t.unread).toList()
        : displayedTeachers;

    return SafeBackScope(
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          title: Text(
            'talkToTeacher'.tr(),
            style: const TextStyle(color: AppColors.textMain, fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.white,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
            onPressed: () {
              if (Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              } else {
                Navigator.pushReplacementNamed(context, '/home');
              }
            },
          ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(color: AppColors.border, height: 1),
        ),
      ),
      body: LoadGuard(
        issue: appState.chatIssue,
        hasData: allTeachers.isNotEmpty,
        retry: appState.fetchChatForActiveChild,
        child: Column(
        children: [
          // Filter Chips: All & Unread
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Row(
              children: [
                _buildFilterChip(
                  label: 'all'.tr(),
                  isActive: _activeFilter == 'all',
                  onTap: () {
                    setState(() {
                      _activeFilter = 'all';
                    });
                  },
                ),
                const SizedBox(width: 10),
                _buildFilterChip(
                  label: 'unread'.tr(),
                  badgeCount: totalUnread,
                  isActive: _activeFilter == 'unread',
                  onTap: () {
                    setState(() {
                      _activeFilter = 'unread';
                    });
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),

          // Teacher List
          Expanded(
            child: RefreshIndicator(
              color: AppColors.primaryTeal,
              onRefresh: () async {
                await appState.fetchChatForActiveChild();
              },
              child: filteredTeachers.isEmpty
                  ? Center(
                      child: Text(
                        appState.yearUnavailable ? 'noActiveYear'.tr() : _activeFilter == 'unread'
                            ? 'No unread conversations'
                            : 'noTeachersAssigned'.tr(),
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 14),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      itemCount: filteredTeachers.length,
                      itemBuilder: (context, idx) {
                        final teacher = filteredTeachers[idx];
                        final studentId = appState.currentChild.id;
                        final hasUnread = teacher.unreadCount > 0 || teacher.unread;

                        return Card(
                          color: hasUnread ? const Color(0xFFF0FDFA) : Colors.white,
                          elevation: hasUnread ? 2 : 1,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                            side: BorderSide(
                              color: hasUnread ? AppColors.primaryTeal : AppColors.border,
                              width: hasUnread ? 1.5 : 1,
                            ),
                          ),
                          margin: const EdgeInsets.only(bottom: 14),
                          child: InkWell(
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) => TeacherChatScreen(teacher: teacher, studentId: studentId),
                                ),
                              ).then((_) {
                                // Auto refresh on pop
                                if (mounted) {
                                  appState.fetchChatForActiveChild();
                                }
                              });
                            },
                            borderRadius: BorderRadius.circular(20),
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Row(
                                children: [
                                  // Teacher initial avatar with indicator
                                  Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      Container(
                                        width: 50,
                                        height: 50,
                                        decoration: BoxDecoration(
                                          color: hasUnread
                                              ? AppColors.primaryTeal.withValues(alpha: 0.15)
                                              : const Color(0xFFE0F7FA),
                                          shape: BoxShape.circle,
                                        ),
                                        alignment: Alignment.center,
                                        child: Text(
                                          teacher.name
                                              .replaceAll('Mrs. ', '')
                                              .replaceAll('Mr. ', '')
                                              .replaceAll('Dr. ', '')
                                              .trim()
                                              .isNotEmpty
                                              ? teacher.name
                                                  .replaceAll('Mrs. ', '')
                                                  .replaceAll('Mr. ', '')
                                                  .replaceAll('Dr. ', '')
                                                  .trim()
                                                  .substring(0, 1)
                                                  .toUpperCase()
                                              : 'T',
                                          style: const TextStyle(
                                            color: AppColors.primaryTeal,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 18,
                                          ),
                                        ),
                                      ),
                                      if (hasUnread)
                                        Positioned(
                                          top: 0,
                                          right: 0,
                                          child: Container(
                                            width: 14,
                                            height: 14,
                                            decoration: BoxDecoration(
                                              color: AppColors.secondaryOrange,
                                              shape: BoxShape.circle,
                                              border: Border.all(color: Colors.white, width: 2),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Expanded(
                                              child: Text(
                                                teacher.name,
                                                style: TextStyle(
                                                  fontSize: 15,
                                                  fontWeight: hasUnread ? FontWeight.bold : FontWeight.w600,
                                                  color: AppColors.textMain,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (teacher.lastMessageAt != null)
                                              Text(
                                                _formatTimeLabel(teacher.lastMessageAt!),
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: hasUnread ? FontWeight.bold : FontWeight.normal,
                                                  color: hasUnread ? AppColors.primaryTeal : AppColors.textMuted,
                                                ),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${teacher.displaySubjects} • ${teacher.teacherClass}',
                                          style: const TextStyle(
                                            color: AppColors.textMuted,
                                            fontSize: 12,
                                          ),
                                        ),
                                        if (teacher.lastMessage != null) ...[
                                          const SizedBox(height: 6),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  teacher.lastMessage!,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: hasUnread ? AppColors.textMain : AppColors.textMuted,
                                                    fontWeight: hasUnread ? FontWeight.w600 : FontWeight.normal,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                              ),
                                              if (teacher.unreadCount > 0) ...[
                                                const SizedBox(width: 8),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                                  decoration: BoxDecoration(
                                                    color: AppColors.primaryTeal,
                                                    borderRadius: BorderRadius.circular(12),
                                                  ),
                                                  child: Text(
                                                    '${teacher.unreadCount > 99 ? "99+" : teacher.unreadCount} new',
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 10,
                                                      fontWeight: FontWeight.bold,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const Icon(LucideIcons.chevronRight, color: AppColors.textMuted, size: 20),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
      ),
        bottomNavigationBar: const BottomNav(active: 'teacher'),
      ),
    );
  }

  Widget _buildFilterChip({
    required String label,
    required bool isActive,
    required VoidCallback onTap,
    int? badgeCount,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: isActive ? AppColors.primaryTeal : Colors.grey.shade100,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isActive ? AppColors.primaryTeal : Colors.grey.shade300,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                color: isActive ? Colors.white : AppColors.textMain,
                fontSize: 13,
                fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
              ),
            ),
            if (badgeCount != null && badgeCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: isActive ? Colors.white : AppColors.secondaryOrange,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  badgeCount.toString(),
                  style: TextStyle(
                    color: isActive ? AppColors.primaryTeal : Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _formatTimeLabel(DateTime dt) {
    final localDt = dt.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDate = DateTime(localDt.year, localDt.month, localDt.day);
    final diffDays = today.difference(msgDate).inDays;

    if (diffDays == 0) {
      final hour12 = localDt.hour == 0 ? 12 : (localDt.hour > 12 ? localDt.hour - 12 : localDt.hour);
      final period = localDt.hour >= 12 ? 'PM' : 'AM';
      return "$hour12:${localDt.minute.toString().padLeft(2, '0')} $period";
    } else if (diffDays == 1) {
      return 'Yesterday';
    }
    return DateFormatter.formatDisplayDate(localDt);
  }
}

class TeacherChatScreen extends StatefulWidget {
  final Teacher teacher;

  final String studentId;
  const TeacherChatScreen({super.key, required this.teacher, required this.studentId});

  @override
  State<TeacherChatScreen> createState() => _TeacherChatScreenState();
}

class _TeacherChatScreenState extends State<TeacherChatScreen> with WidgetsBindingObserver {
  final TextEditingController _msgController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();
  Timer? _smartPollTimer;
  int _charCount = 0;
  late final AppState _appState;
  final _routeToken = Object();
  late final Object _owner;
  late final int _revision;
  bool get _selected => _revision == _appState.yearRevision && _appState.session == _owner &&
      _appState.currentChild.id == widget.studentId;
  double _previousBottomInset = 0.0;
  bool _showScrollToBottom = false;

  @override
  void initState() {
    super.initState();
    _appState = Provider.of<AppState>(context, listen: false);
    _owner = _appState.session;
    _revision = _appState.yearRevision;
    WidgetsBinding.instance.addObserver(this);
    // Track active chat thread & teacher to suppress duplicate foreground push notifications
    NotificationNavigationService.activeChatRoute = _routeToken;
    NotificationNavigationService.activeChatStudentId = widget.studentId;
    NotificationNavigationService.activeTeacherId = widget.teacher.id;
    NotificationNavigationService.activeChatThreadId = widget.teacher.threadId ?? widget.teacher.id;

    // Track scroll position to show/hide "scroll to latest" button
    _scrollController.addListener(_onScrollChanged);

    // Mark conversation read on enter
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_selected) return;
      final appState = Provider.of<AppState>(context, listen: false);
      appState.markTeacherChatRead(widget.teacher.id);
      if (widget.teacher.messages.isEmpty) {
        appState.fetchChatForActiveChild();
      }
    });

    // Auto-scroll to latest message when keyboard pops up if user is near bottom
    _focusNode.addListener(() {
      if (_focusNode.hasFocus && _scrollController.hasClients && _scrollController.offset < 200) {
        _scrollToBottom(delayMs: 100);
      }
    });

    // Start adaptive smart polling (every 3 seconds)
    _smartPollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted && _selected && _canPoll(context)) {
        final appState = Provider.of<AppState>(context, listen: false);
        appState.pollChatDelta(widget.teacher.id);
      }
    });

    _msgController.addListener(() {
      if (mounted) {
        setState(() {
          _charCount = _msgController.text.length;
        });
      }
    });
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final show = _scrollController.offset > 250;
    if (show != _showScrollToBottom && mounted) {
      setState(() {
        _showScrollToBottom = show;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (NotificationNavigationService.activeChatRoute == _routeToken) {
      NotificationNavigationService.activeChatRoute = null;
      NotificationNavigationService.activeChatStudentId = null;
      NotificationNavigationService.activeChatThreadId = null;
      NotificationNavigationService.activeTeacherId = null;
      if (_selected) _appState.markTeacherChatRead(widget.teacher.id);
    }
    _smartPollTimer?.cancel();
    _scrollController.removeListener(_onScrollChanged);
    _msgController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();

    super.dispose();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    final bottomInset = WidgetsBinding.instance.platformDispatcher.views.first.viewInsets.bottom;
    if (bottomInset > _previousBottomInset && bottomInset > 100) {
      // Virtual keyboard expanded: keep latest message in view if user was near bottom
      if (_scrollController.hasClients && _scrollController.offset < 200) {
        _scrollToBottom(delayMs: 100);
      }
    }
    _previousBottomInset = bottomInset;
  }

  void _scrollToBottom({int delayMs = 0}) {
    void execute() {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        0.0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutQuad,
      );
    }

    if (delayMs > 0) {
      Timer(Duration(milliseconds: delayMs), execute);
    } else {
      execute();
    }
  }

  void _sendMessage() {
    final text = _msgController.text.trim();
    if (text.isEmpty) return;

    if (text.length > 1000) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Message cannot exceed 1000 characters')),
      );
      return;
    }

    final appState = Provider.of<AppState>(context, listen: false);
    if (!_selected) return;
    appState.addParentMessage(widget.teacher.id, text);
    
    _msgController.clear();
    _scrollToBottom();
  }

  void _handleDeleteMessage(Message message) {
    if (message.isDeleted || message.sender != 'parent') return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Message'),
        content: const Text('Delete this message for everyone?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              final appState = Provider.of<AppState>(context, listen: false);
              if (!_selected) return;
              appState.deleteParentMessage(widget.teacher.id, message.id);
            },
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);
    if (!_selected) {
      return Scaffold(appBar: AppBar(), body: Center(child: Text('yearChanged'.tr())));
    }
    final activeTeachers = appState.teachers;
    final activeTeacher = activeTeachers.firstWhere(
      (t) => t.matches(widget.teacher.id) ||
             (widget.teacher.staffId != null && t.matches(widget.teacher.staffId!)) ||
             (widget.teacher.threadId != null && t.matches(widget.teacher.threadId!)),
      orElse: () => widget.teacher,
    );
    final messages = activeTeacher.messages;
    final workingHours = appState.schoolWorkingHours.formattedSchedule;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              activeTeacher.name,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.textMain),
            ),
            Text(
              '${activeTeacher.displaySubjects} • ${activeTeacher.teacherClass}',
              style: const TextStyle(fontSize: 11, color: AppColors.textMuted, fontWeight: FontWeight.w400),
            ),
          ],
        ),
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft, color: AppColors.textMain),
          onPressed: () => Navigator.pop(context),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(color: AppColors.border, height: 1),
        ),
      ),
      body: LoadGuard(
        issue: appState.chatIssue,
        hasData: messages.isNotEmpty,
        retry: appState.fetchChatForActiveChild,
        child: Column(
        children: [
          // Dynamic School Working Hours Disclaimer Banner
          Container(
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF3C7).withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFFDE68A)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(LucideIcons.clock, size: 16, color: Color(0xFFD97706)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'School Hours: $workingHours',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF92400E),
                        ),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Teachers review messages during school hours. Response might be delayed — please do not expect an instant response.',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF78350F),
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Message Thread List
          Expanded(
            child: Stack(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => FocusScope.of(context).unfocus(),
                  child: ListView.builder(
                    controller: _scrollController,
                    reverse: true,
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    itemCount: messages.length,
                    itemBuilder: (context, idx) {
                      final k = messages.length - 1 - idx;
                      final message = messages[k];
                      final isMe = message.sender == 'parent';
                      final isDeleted = message.isDeleted;

                      final currDate = _parseMessageDate(message.timestamp);
                      bool showDateSeparator = false;
                      if (currDate != null) {
                        if (k == 0) {
                          showDateSeparator = true;
                        } else {
                          final prevDate = _parseMessageDate(messages[k - 1].timestamp);
                          if (prevDate == null ||
                              prevDate.year != currDate.year ||
                              prevDate.month != currDate.month ||
                              prevDate.day != currDate.day) {
                            showDateSeparator = true;
                          }
                        }
                      }

                      final bubble = GestureDetector(
                        onLongPress: isMe && !isDeleted ? () => _handleDeleteMessage(message) : null,
                        child: Align(
                          alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            constraints: BoxConstraints(
                              maxWidth: MediaQuery.of(context).size.width * 0.78,
                            ),
                            decoration: BoxDecoration(
                              color: isDeleted
                                  ? Colors.grey.shade200
                                  : (isMe ? AppColors.primaryTeal : Colors.white),
                              borderRadius: BorderRadius.only(
                                topLeft: const Radius.circular(16),
                                topRight: const Radius.circular(16),
                                bottomLeft: Radius.circular(isMe ? 16 : 4),
                                bottomRight: Radius.circular(isMe ? 4 : 16),
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black12,
                                  blurRadius: 2,
                                  offset: Offset(0, 1),
                                )
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                              children: [
                                if (isDeleted)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(LucideIcons.ban, size: 13, color: Colors.grey.shade600),
                                      const SizedBox(width: 6),
                                      Text(
                                        'This message was deleted',
                                        style: TextStyle(
                                          color: Colors.grey.shade600,
                                          fontSize: 13,
                                          fontStyle: FontStyle.italic,
                                        ),
                                      ),
                                    ],
                                  )
                                else
                                  Text(
                                    message.text,
                                    style: TextStyle(
                                      color: isMe ? Colors.white : AppColors.textMain,
                                      fontSize: 14,
                                      height: 1.3,
                                    ),
                                  ),
                                if (isMe && message.status == 'unconfirmed')
                                  Text('sendUnconfirmed'.tr(), style: const TextStyle(fontSize: 12, color: Colors.white)),
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _formatMessageTimestamp(message.timestamp),
                                      style: TextStyle(
                                        color: isMe ? Colors.white70 : AppColors.textMuted,
                                        fontSize: 10,
                                      ),
                                    ),
                                    if (isMe && !isDeleted) ...[
                                      const SizedBox(width: 4),
                                      _buildWhatsAppStatusIcon(message.status),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      );

                      if (showDateSeparator && currDate != null) {
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildDateSeparator(currDate),
                            bubble,
                          ],
                        );
                      }
                      return bubble;
                    },
                  ),
                ),
                if (_showScrollToBottom)
                  Positioned(
                    right: 16,
                    bottom: 12,
                    child: Material(
                      elevation: 4,
                      shape: const CircleBorder(),
                      color: Colors.white,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => _scrollToBottom(),
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: AppColors.primaryTeal.withValues(alpha: 0.2)),
                          ),
                          child: const Icon(
                            LucideIcons.chevronDown,
                            size: 20,
                            color: AppColors.primaryTeal,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // Message Input Field Bar
          Container(
            color: Colors.white,
            padding: const EdgeInsets.only(left: 16, right: 16, top: 10, bottom: 20),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _msgController,
                          focusNode: _focusNode,
                          onTap: () {
                            _scrollToBottom(delayMs: 150);
                            _scrollToBottom(delayMs: 350);
                          },
                          keyboardType: TextInputType.text,
                          textCapitalization: TextCapitalization.sentences,
                          enableSuggestions: true,
                          autocorrect: true,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _sendMessage(),
                          maxLength: 1000,
                          maxLines: 4,
                          minLines: 1,
                          style: const TextStyle(color: AppColors.textMain, fontSize: 14),
                          buildCounter: (context, {required currentLength, required isFocused, maxLength}) => null,
                          decoration: InputDecoration(
                            hintText: 'typeMessage'.tr(),
                            hintStyle: const TextStyle(color: Colors.grey),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Builder(
                        builder: (context) {
                          final canSend = _msgController.text.trim().isNotEmpty;
                          return GestureDetector(
                            onTap: canSend ? _sendMessage : null,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: canSend ? AppColors.primaryTeal : AppColors.primaryTeal.withValues(alpha: 0.35),
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: const Icon(LucideIcons.send, color: Colors.white, size: 18),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  if (_charCount > 800)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, right: 54),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          '$_charCount/1000',
                          style: TextStyle(
                            fontSize: 10,
                            color: _charCount >= 1000 ? Colors.red : Colors.grey,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildWhatsAppStatusIcon(String status) {
    if (status == 'unconfirmed') {
      return Tooltip(message: 'sendUnconfirmed'.tr(),
          child: const Icon(Icons.error_outline, size: 16, color: Colors.white));
    }
    if (status == 'sending') {
      return const Icon(LucideIcons.clock, size: 11, color: Colors.white70);
    } else if (status == 'sent') {
      return const Icon(Icons.done, size: 14, color: Colors.white70);
    } else if (status == 'read') {
      // Double sky-blue tick
      return const Icon(Icons.done_all, size: 14, color: Color(0xFF38BDF8));
    } else {
      // Double gray tick (delivered)
      return const Icon(Icons.done_all, size: 14, color: Colors.white70);
    }
  }

  DateTime? _parseMessageDate(String ts) {
    if (ts.isEmpty) return null;
    try {
      return DateTime.parse(ts).toLocal();
    } catch (_) {
      return null;
    }
  }

  Widget _buildDateSeparator(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDate = DateTime(date.year, date.month, date.day);
    final diffDays = today.difference(msgDate).inDays;

    String text;
    if (diffDays == 0) {
      text = 'Today';
    } else if (diffDays == 1) {
      text = 'Yesterday';
    } else {
      text = DateFormatter.formatDisplayDate(date);
    }

    return Center(
      child: Container(
        margin: const EdgeInsets.only(top: 8, bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFFE2E8F0),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: Color(0xFF475569),
          ),
        ),
      ),
    );
  }

  String _formatMessageTimestamp(String ts) {
    if (ts.isEmpty) return '';
    try {
      final dt = DateTime.parse(ts).toLocal();
      final hour12 = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
      final period = dt.hour >= 12 ? 'PM' : 'AM';
      return "$hour12:${dt.minute.toString().padLeft(2, '0')} $period";
    } catch (_) {
      return ts;
    }
  }
}
