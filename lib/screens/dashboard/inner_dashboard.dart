import 'dart:async';
import 'dart:ui';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lunar/lunar.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '/services/notification_service.dart';
import '../../core/constants.dart';
import '../device_list_screen.dart';
import 'analysis_screen.dart';
import 'data_alarm_screens.dart';
import 'home_screen.dart';

typedef JsonMap = Map<String, dynamic>;
typedef JsonMapList = List<JsonMap>;

class InnerDashboardNavigation extends StatefulWidget {
  final String customInverterName;
  final bool isInverterOnline;
  final String deviceDbId;
  final String inverterSn;
  final String accountType;
  final bool isPushedFullScreen;

  const InnerDashboardNavigation({
    super.key,
    required this.customInverterName,
    required this.isInverterOnline,
    required this.deviceDbId,
    required this.inverterSn,
    required this.accountType,
    this.isPushedFullScreen = false,
  });

  @override
  State<InnerDashboardNavigation> createState() => _InnerDashboardNavigationState();
}

class _InnerDashboardNavigationState extends State<InnerDashboardNavigation> with WidgetsBindingObserver {
  // ==========================================
  // 🎨 對齊全站的 Tesla 曜石黑高質感色票
  // ==========================================
  static const Color _kObsidianScaffoldBg = Color(0xFF0A0E14);
  static const Color _kAppBarDarkBg = Color(0xFF0A0E14);
  static const Color _kNavBarDarkBg = Color(0xFF080B10);
  static const Color _kSheetDarkBg = Color(0xFF0E141D);
  static const Color _kAccentTeal = Color(0xFF2DD4BF);
  static const Color _kAccentGreen = Color(0xFF4ADE80);
  static const Color _kAccentAmber = Color(0xFFFBBF24);
  static final RegExp _urlRegExp = RegExp(r'(https?:\/\/[^\s]+)');

  int _currentIndex = 0;
  late Set<int> _activatedTabs; // 👈 新增：記錄已實際點開過的分頁，未造訪前不預先掛載
  bool _isHomeDarkEnv = false;

  String _timeString = '';
  String _lunarString = '';
  Timer? _clockTimer;

  late bool _isDeviceOnline;
  RealtimeChannel? _deviceChannel;
  RealtimeChannel? _notificationChannel;
  RealtimeChannel? _broadcastChannel;
  RealtimeChannel? _readReceiptsChannel;
  StreamSubscription<RemoteMessage>? _fcmSubscription;
  StreamSubscription<AuthState>? _authStateSubscription;

  JsonMapList _notificationList = [];
  JsonMapList _broadcastList = [];
  List<String> _readBroadcastIds = [];

  bool _isOwner = false;
  int _unreadSystemCount = 0;
  int _unreadBroadcastCount = 0;

  JsonMap? _selectedDetailItem;
  bool _isSelectedItemBroadcast = false;
  int _currentTabIndex = 0;
  StateSetter? _sheetSetState;
  bool _isBottomSheetOpen = false;

  SupabaseClient get _supabase => Supabase.instance.client;
  int get _totalUnreadCount => _unreadSystemCount + _unreadBroadcastCount;
  bool get _isAdminObserver => widget.accountType.contains('管理員') && !_isOwner;

  String _twoDigits(int n) => n.toString().padLeft(2, '0');

  @override
  void initState() {
    super.initState();
    _currentIndex = GlobalDeviceState.dashboardTabIndex;
    _activatedTabs = {_currentIndex}; // 👈 僅先掛載當前所在分頁（通常為 0 總覽）
    _isDeviceOnline = widget.isInverterOnline;

    WidgetsBinding.instance.addObserver(this);

    _authStateSubscription = _supabase.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.signedOut && _isBottomSheetOpen && mounted) {
        Navigator.of(context).pop();
        _isBottomSheetOpen = false;
      }
    });

    _updateTimeAndLunar(force: true);
    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) _updateTimeAndLunar();
    });

    _setupDeviceStatusSubscription();
    _setupForegroundMessaging();
    _refreshAllNotifications();
    _setupNotificationSubscription();
    _checkOwnership();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        _updateTimeAndLunar(force: true);
        _refreshAllNotifications();
        _setupNotificationSubscription();
        _setupDeviceStatusSubscription();
      });
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _unsubscribeAllRealtime();
    }
  }

  @override
  void didUpdateWidget(covariant InnerDashboardNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deviceDbId != widget.deviceDbId || oldWidget.inverterSn != widget.inverterSn) {
      _isDeviceOnline = widget.isInverterOnline;
      _activatedTabs = {_currentIndex};
      _refreshAllNotifications();
      _setupNotificationSubscription();
      _setupDeviceStatusSubscription();
      _checkOwnership();
    }
  }

  void _unsubscribeAllRealtime() {
    _deviceChannel?.unsubscribe();
    _notificationChannel?.unsubscribe();
    _broadcastChannel?.unsubscribe();
    _readReceiptsChannel?.unsubscribe();
    _deviceChannel = null;
    _notificationChannel = null;
    _broadcastChannel = null;
    _readReceiptsChannel = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    _authStateSubscription?.cancel();
    _fcmSubscription?.cancel();
    _unsubscribeAllRealtime();
    super.dispose();
  }

  Future<void> _refreshAllNotifications() async {
    await _fetchCloudReadBroadcasts();
    await Future.wait([
      _fetchNotifications(),
      _fetchBroadcasts(),
    ]);
  }

  Future<void> _fetchCloudReadBroadcasts() async {
    final String? userId = _supabase.auth.currentUser?.id;
    if (userId == null) return;
    try {
      final res = await _supabase
          .from('user_broadcast_reads')
          .select('broadcast_id')
          .eq('user_id', userId);
      if (mounted) {
        _readBroadcastIds = (res as List).map((e) => e['broadcast_id'].toString()).toList();
        _updateUnreadCounts();
      }
    } catch (e) {
      debugPrint('讀取雲端已讀紀錄失敗: $e');
    }
  }

  void _updateUnreadCounts() {
    _unreadSystemCount = _notificationList.where((n) => n['is_read'] == false).length;
    _unreadBroadcastCount = _broadcastList.where((b) => !_readBroadcastIds.contains(b['id'].toString())).length;
  }

  Future<void> _checkOwnership() async {
    try {
      final user = _supabase.auth.currentUser;
      if (user == null || widget.deviceDbId.isEmpty) return;

      final data = await _supabase
          .from('devices')
          .select('user_id')
          .eq('id', widget.deviceDbId)
          .maybeSingle();

      if (mounted && data != null) {
        setState(() => _isOwner = data['user_id'] == user.id);
      }
    } catch (e) {
      debugPrint('確認設備擁有權失敗: $e');
    }
  }

  Future<void> _fetchNotifications() async {
    try {
      final List data = await _supabase
          .from('device_notifications')
          .select()
          .eq('device_id', widget.inverterSn)
          .order('created_at', ascending: false)
          .limit(50);

      if (mounted) {
        setState(() {
          _notificationList = data.map((item) => JsonMap.from(item as Map)).toList();
          _updateUnreadCounts();
        });
        _sheetSetState?.call(() {});
      }
    } catch (e) {
      debugPrint('讀取通知失敗: $e');
    }
  }

  Future<void> _fetchBroadcasts() async {
    try {
      final List data = await _supabase
          .from('system_broadcasts')
          .select()
          .order('created_at', ascending: false)
          .limit(20);

      if (mounted) {
        setState(() {
          _broadcastList = data.map((item) => JsonMap.from(item as Map)).toList();
          _updateUnreadCounts();
        });
        _sheetSetState?.call(() {});
      }
    } catch (_) {
      try {
        final List fallback = await _supabase
            .from('device_notifications')
            .select()
            .eq('device_id', 'BROADCAST')
            .order('created_at', ascending: false)
            .limit(20);
        if (mounted) {
          setState(() {
            _broadcastList = fallback.map((item) => JsonMap.from(item as Map)).toList();
            _updateUnreadCounts();
          });
          _sheetSetState?.call(() {});
        }
      } catch (_) {}
    }
  }

  void _setupNotificationSubscription() {
    _notificationChannel?.unsubscribe();
    _broadcastChannel?.unsubscribe();
    _readReceiptsChannel?.unsubscribe();

    if (widget.inverterSn.isNotEmpty) {
      _notificationChannel = _supabase
          .channel('public:device_notifications:${widget.inverterSn}')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'device_notifications',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'device_id',
              value: widget.inverterSn,
            ),
            callback: (_) => _fetchNotifications(),
          )
          .subscribe();
    }

    _broadcastChannel = _supabase
        .channel('public:system_broadcasts_${widget.deviceDbId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'system_broadcasts',
          callback: (payload) {
            if (payload.eventType == PostgresChangeEvent.insert && payload.newRecord.isNotEmpty) {
              final JsonMap newRecord = JsonMap.from(payload.newRecord);
              final String newId = newRecord['id'].toString();
              final bool exists = _broadcastList.any((b) => b['id'].toString() == newId);
              if (!exists && mounted) {
                setState(() {
                  _broadcastList.insert(0, newRecord);
                  _updateUnreadCounts();
                });
                _sheetSetState?.call(() {});
              }
            }
            _fetchBroadcasts();
          },
        )
        .subscribe();

    final String? userId = _supabase.auth.currentUser?.id;
    if (userId != null) {
      _readReceiptsChannel = _supabase
          .channel('public:user_broadcast_reads:$userId')
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'user_broadcast_reads',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: userId,
            ),
            callback: (payload) {
              if (!mounted) return;
              final String newReadId = payload.newRecord['broadcast_id'].toString();
              if (!_readBroadcastIds.contains(newReadId)) {
                setState(() {
                  _readBroadcastIds.add(newReadId);
                  _updateUnreadCounts();
                });
                _sheetSetState?.call(() {});
              }
            },
          )
          .subscribe();
    }
  }

  void _setupForegroundMessaging() {
    _fcmSubscription = FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      if (message.notification != null) {
        NotificationService.showSystemNotification(
          title: message.notification!.title ?? '⚠️ 設備連線狀態通知',
          body: message.notification!.body ?? '您的設備狀態已更新',
        );
        _fetchNotifications();
        _fetchBroadcasts();
      }
    });
  }

  void _setupDeviceStatusSubscription() {
    if (widget.deviceDbId.isEmpty) return;
    _deviceChannel?.unsubscribe();
    _deviceChannel = _supabase.channel('public:devices_inner:id=eq.${widget.deviceDbId}')
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'devices',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'id', value: widget.deviceDbId),
        callback: (payload) {
          if (mounted && payload.newRecord['is_online'] != null) {
            setState(() => _isDeviceOnline = payload.newRecord['is_online'] as bool);
          }
        },
      ).subscribe();
  }

  String _calculateTaiwanLunar(DateTime date) {
    final Lunar lunar = Lunar.fromDate(date);
    return '${lunar.getYearInGanZhi()}年 ${lunar.getMonthInChinese()}月${lunar.getDayInChinese()}';
  }

  void _updateTimeAndLunar({bool force = false}) {
    final DateTime now = DateTime.now();
    const List<String> weekDayNames = ['週一', '週二', '週三', '週四', '週五', '週六', '週日'];
    final String nextTimeStr =
        '${now.year}/${_twoDigits(now.month)}/${_twoDigits(now.day)} (${weekDayNames[now.weekday - 1]}) ${_twoDigits(now.hour)}:${_twoDigits(now.minute)}';

    // 僅在分鐘數實際改變或強制刷新時才呼叫 setState，減少無效重建
    if (!force && nextTimeStr == _timeString) return;

    setState(() {
      _timeString = nextTimeStr;
      _lunarString = _calculateTaiwanLunar(now);
    });
  }

  Future<void> _markAllSystemAsRead(StateSetter setSheetState) async {
    if (_isAdminObserver || _unreadSystemCount == 0) return;
    try {
      await _supabase
          .from('device_notifications')
          .update({'is_read': true})
          .eq('device_id', widget.inverterSn)
          .eq('is_read', false);
      await _fetchNotifications();
      setSheetState(() {});
    } catch (e) {
      debugPrint('標記系統通知已讀失敗: $e');
    }
  }

  Future<void> _clearAllSystemNotifications(StateSetter setSheetState) async {
    if (_isAdminObserver) return;
    try {
      await _supabase
          .from('device_notifications')
          .delete()
          .eq('device_id', widget.inverterSn);
      await _fetchNotifications();
      setSheetState(() {});
    } catch (e) {
      debugPrint('清空通知失敗: $e');
    }
  }

  Future<void> _markAllBroadcastAsRead(StateSetter setSheetState) async {
    if (_isAdminObserver || _unreadBroadcastCount == 0 || _broadcastList.isEmpty) return;

    final String? userId = _supabase.auth.currentUser?.id;
    if (userId == null) return;

    final JsonMapList inserts = [];
    for (final b in _broadcastList) {
      final String bId = b['id'].toString();
      if (!_readBroadcastIds.contains(bId)) {
        _readBroadcastIds.add(bId);
        inserts.add({'user_id': userId, 'broadcast_id': bId});
      }
    }

    setState(_updateUnreadCounts);
    setSheetState(() {});

    if (inserts.isNotEmpty) {
      try {
        await _supabase.from('user_broadcast_reads').upsert(inserts);
      } catch (e) {
        debugPrint('雲端同步已讀狀態失敗: $e');
      }
    }
  }

  // ==========================================
  // 🔔 深色曜石毛玻璃通知中心
  // ==========================================
  Widget _buildMessageWithLinks(String text) {
    final Iterable<RegExpMatch> matches = _urlRegExp.allMatches(text);
    const TextStyle bodyStyle = TextStyle(fontSize: 15, color: Colors.white70, height: 1.6);

    if (matches.isEmpty) {
      return Text(text, style: bodyStyle);
    }

    final List<TextSpan> spans = [];
    int lastMatchEnd = 0;

    for (final match in matches) {
      final String url = match.group(0)!;
      if (match.start > lastMatchEnd) {
        spans.add(TextSpan(text: text.substring(lastMatchEnd, match.start)));
      }
      spans.add(
        TextSpan(
          text: url,
          style: const TextStyle(color: _kAccentTeal, decoration: TextDecoration.underline),
          recognizer: TapGestureRecognizer()
            ..onTap = () async {
              final Uri uri = Uri.parse(url);
              if (await canLaunchUrl(uri)) {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
        ),
      );
      lastMatchEnd = match.end;
    }

    if (lastMatchEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastMatchEnd)));
    }

    return RichText(text: TextSpan(style: bodyStyle, children: spans));
  }

  Widget _buildObsidianSheetShell({required Widget child}) {
    return FractionallySizedBox(
      heightFactor: 0.72,
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            decoration: BoxDecoration(
              color: _kSheetDarkBg.withValues(alpha: 0.92),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(
                top: BorderSide(color: Colors.white.withValues(alpha: 0.16), width: 1.2),
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }

  void _showNotificationSheet() {
    _selectedDetailItem = null;
    _currentTabIndex = 0;
    _isBottomSheetOpen = true;

    showModalBottomSheet(
      context: context,
      useRootNavigator: !context.useWideLayout,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      isScrollControlled: true,
      builder: (context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            _sheetSetState = setSheetState;

            // 1. 單筆訊息詳情視圖
            if (_selectedDetailItem != null) {
              final DateTime time = DateTime.parse(_selectedDetailItem!['created_at'].toString()).toLocal();
              final String fullTimeStr =
                  '${time.year}/${_twoDigits(time.month)}/${_twoDigits(time.day)} ${_twoDigits(time.hour)}:${_twoDigits(time.minute)}:${_twoDigits(time.second)}';
              final Color badgeColor = _isSelectedItemBroadcast ? _kAccentAmber : _kAccentTeal;

              return _buildObsidianSheetShell(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 16, 4),
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                            onPressed: () => setSheetState(() => _selectedDetailItem = null),
                          ),
                          const Spacer(),
                        ],
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(fullTimeStr, style: const TextStyle(fontSize: 12, color: Colors.white54)),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    _selectedDetailItem!['title'] ?? '',
                                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: Colors.white),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Icon(
                                    _isSelectedItemBroadcast ? Icons.campaign_rounded : Icons.notifications_active_rounded,
                                    color: badgeColor,
                                    size: 26,
                                  ),
                                ),
                              ],
                            ),
                            Divider(height: 32, color: Colors.white.withValues(alpha: 0.10)),
                            _buildMessageWithLinks(_selectedDetailItem!['message'] ?? ''),
                            const SizedBox(height: 40),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            // 2. 訊息通知列表雙頁籤視圖
            return _buildObsidianSheetShell(
              child: DefaultTabController(
                length: 2,
                initialIndex: _currentTabIndex,
                child: Column(
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.24),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 10, 8, 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('訊息通知', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white)),
                          IconButton(
                            icon: const Icon(Icons.close_rounded, color: Colors.white60),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ),
                    TabBar(
                      onTap: (idx) => _currentTabIndex = idx,
                      indicatorColor: _kAccentTeal,
                      indicatorWeight: 2.5,
                      dividerColor: Colors.white.withValues(alpha: 0.08),
                      labelColor: _kAccentTeal,
                      unselectedLabelColor: Colors.white54,
                      labelPadding: EdgeInsets.zero,
                      tabs: [
                        _buildNotificationTabLabel('系統通知', _unreadSystemCount),
                        _buildNotificationTabLabel('官方公告', _unreadBroadcastCount),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          // (A) 系統通知列表
                          Column(
                            children: [
                              if (_notificationList.isNotEmpty && !_isAdminObserver)
                                Padding(
                                  padding: const EdgeInsets.only(right: 12.0, top: 6.0),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      TextButton.icon(
                                        icon: const Icon(Icons.checklist_rounded, size: 16),
                                        label: const Text('全部已讀', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                        onPressed: () => _markAllSystemAsRead(setSheetState),
                                        style: TextButton.styleFrom(
                                          foregroundColor: _kAccentTeal,
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      TextButton.icon(
                                        icon: const Icon(Icons.delete_outline_rounded, size: 16),
                                        label: const Text('全部刪除', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                        onPressed: () => _confirmDeleteAllNotifications(context, setSheetState),
                                        style: TextButton.styleFrom(
                                          foregroundColor: const Color(0xFFF87171),
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              Expanded(
                                child: _notificationList.isEmpty
                                    ? const Center(child: Text('目前沒有任何系統通知', style: TextStyle(color: Colors.white38, fontSize: 14)))
                                    : ListView.separated(
                                        itemCount: _notificationList.length,
                                        separatorBuilder: (_, _) => Divider(height: 1, indent: 20, endIndent: 20, color: Colors.white.withValues(alpha: 0.08)),
                                        itemBuilder: (context, index) {
                                          final noti = _notificationList[index];
                                          final DateTime time = DateTime.parse(noti['created_at'].toString()).toLocal();
                                          final String timeStr = '${time.month}/${time.day} ${_twoDigits(time.hour)}:${_twoDigits(time.minute)}';
                                          final bool isUnread = noti['is_read'] == false;

                                          String msgText = (noti['message'] ?? '').toString().replaceAll('\n', ' ');
                                          if (msgText.length > 35) msgText = '${msgText.substring(0, 35)} >>';

                                          return Material(
                                            type: MaterialType.transparency,
                                            child: ListTile(
                                            tileColor: isUnread ? _kAccentTeal.withValues(alpha: 0.07) : Colors.transparent,
                                            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                                            leading: CircleAvatar(
                                              backgroundColor: isUnread ? _kAccentTeal.withValues(alpha: 0.18) : Colors.white.withValues(alpha: 0.06),
                                              child: Icon(Icons.notifications_active_rounded, color: isUnread ? _kAccentTeal : Colors.white38, size: 20),
                                            ),
                                            title: Text(
                                              noti['title'] ?? '',
                                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: isUnread ? Colors.white : Colors.white60),
                                            ),
                                            subtitle: Padding(
                                              padding: const EdgeInsets.only(top: 4.0),
                                              child: Text(msgText, style: TextStyle(color: isUnread ? Colors.white70 : Colors.white38, fontSize: 13, height: 1.4)),
                                            ),
                                            trailing: Text(timeStr, style: const TextStyle(color: Colors.white38, fontSize: 11)),
                                            onTap: () async {
                                              if (isUnread && !_isAdminObserver) {
                                                await _supabase.from('device_notifications').update({'is_read': true}).eq('id', noti['id']);
                                                if (mounted) {
                                                  setState(() {
                                                    noti['is_read'] = true;
                                                    _updateUnreadCounts();
                                                  });
                                                }
                                              }
                                              setSheetState(() {
                                                _selectedDetailItem = noti;
                                                _isSelectedItemBroadcast = false;
                                              });
                                            },
                                            ),
                                          );
                                        },
                                      ),
                              ),
                            ],
                          ),

                          // (B) 官方公告列表
                          Column(
                            children: [
                              if (_broadcastList.isNotEmpty && !_isAdminObserver)
                                Padding(
                                  padding: const EdgeInsets.only(right: 12.0, top: 6.0),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      TextButton.icon(
                                        icon: const Icon(Icons.checklist_rounded, size: 16),
                                        label: const Text('全部已讀', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                        onPressed: () => _markAllBroadcastAsRead(setSheetState),
                                        style: TextButton.styleFrom(
                                          foregroundColor: _kAccentTeal,
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              Expanded(
                                child: _broadcastList.isEmpty
                                    ? const Center(child: Text('目前沒有官方公告', style: TextStyle(color: Colors.white38, fontSize: 14)))
                                    : ListView.separated(
                                        itemCount: _broadcastList.length,
                                        separatorBuilder: (_, _) => Divider(height: 1, indent: 20, endIndent: 20, color: Colors.white.withValues(alpha: 0.08)),
                                        itemBuilder: (context, index) {
                                          final noti = _broadcastList[index];
                                          final DateTime time = DateTime.parse(noti['created_at'].toString()).toLocal();
                                          final String timeStr = '${time.month}/${time.day} ${_twoDigits(time.hour)}:${_twoDigits(time.minute)}';
                                          final bool isUnread = !_readBroadcastIds.contains(noti['id'].toString());

                                          String msgText = (noti['message'] ?? '').toString().replaceAll('\n', ' ');
                                          if (msgText.length > 35) msgText = '${msgText.substring(0, 35)} >>';

                                          return Material(
                                            type: MaterialType.transparency,
                                            child: ListTile(
                                            tileColor: isUnread ? _kAccentAmber.withValues(alpha: 0.07) : Colors.transparent,
                                            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                                            leading: CircleAvatar(
                                              backgroundColor: isUnread ? _kAccentAmber.withValues(alpha: 0.18) : Colors.white.withValues(alpha: 0.06),
                                              child: Icon(Icons.campaign_rounded, color: isUnread ? _kAccentAmber : Colors.white38, size: 22),
                                            ),
                                            title: Text(
                                              noti['title'] ?? '',
                                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: isUnread ? Colors.white : Colors.white60),
                                            ),
                                            subtitle: Padding(
                                              padding: const EdgeInsets.only(top: 4.0),
                                              child: Text(msgText, style: TextStyle(color: isUnread ? Colors.white70 : Colors.white38, fontSize: 13, height: 1.4)),
                                            ),
                                            trailing: Text(timeStr, style: const TextStyle(color: Colors.white38, fontSize: 11)),
                                            onTap: () {
                                              if (isUnread && !_isAdminObserver) {
                                                final String bId = noti['id'].toString();
                                                _readBroadcastIds.add(bId);
                                                setState(_updateUnreadCounts);

                                                final String? userId = _supabase.auth.currentUser?.id;
                                                if (userId != null) {
                                                  _supabase
                                                      .from('user_broadcast_reads')
                                                      .upsert({'user_id': userId, 'broadcast_id': bId})
                                                      .catchError((e) => debugPrint('雲端同步單筆已讀失敗: $e'));
                                                }
                                              }
                                              setSheetState(() {
                                                _selectedDetailItem = noti;
                                                _isSelectedItemBroadcast = true;
                                              });
                                            },
                                            ),
                                          );
                                        },
                                      ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      _sheetSetState = null;
      _isBottomSheetOpen = false;
    });
  }

  Widget _buildNotificationTabLabel(String title, int unreadCount) {
    return Tab(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
          if (unreadCount > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(10)),
              child: Text(
                '$unreadCount',
                style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold, height: 1.1),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _confirmDeleteAllNotifications(BuildContext context, StateSetter setSheetState) {
    showDialog(
      context: context,
      builder: (BuildContext dialogContext) {
        return BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: AlertDialog(
            backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.92),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.16), width: 1.2),
            ),
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.redAccent, size: 22),
                SizedBox(width: 8),
                Text('刪除確認', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white)),
              ],
            ),
            content: const Text(
              '確定要刪除所有系統通知嗎？\n此操作無法復原。',
              style: TextStyle(fontSize: 13, color: Colors.white70, height: 1.5),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消', style: TextStyle(color: Colors.white54)),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  _clearAllSystemNotifications(setSheetState);
                },
                child: const Text('確定刪除', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );
      },
    );
  }

  // ==========================================
  // 🖥️ 主框架建構：智慧雙態 AppBar ＋ 曜石黑底部導覽列
  // ==========================================
  @override
  Widget build(BuildContext context) {
    final bool isWideScreen = context.useWideLayout;

    if (context.isWebLayout && widget.isPushedFullScreen && isWideScreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.canPop(context)) {
          Navigator.pop(context, 'resize');
        }
      });
    }

    final bool isHomeTab = _currentIndex == 0;
    // 🎯 在「分析 / 數據 / 告警 (!isHomeTab)」強制使用亮白文字與曜石黑底；
    //    在「總覽 (isHomeTab)」則維持透明底，並依日夜/陰雨天氣自動切換黑白字體！
    final bool useLightAppBarText = !isHomeTab || _isHomeDarkEnv;
    final Color primaryAppBarColor = useLightAppBarText ? Colors.white : Colors.black87;
    final Color secondaryAppBarColor = useLightAppBarText ? Colors.white70 : Colors.black54;

    return PopScope(
      canPop: isHomeTab,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !isHomeTab) {
          setState(() {
            _currentIndex = 0;
            _activatedTabs.add(0);
            GlobalDeviceState.dashboardTabIndex = 0;
          });
        }
      },
      child: Scaffold(
        // 總覽頁讓天氣背景延伸到螢幕最頂端；其餘深色分頁由 AppBar 自然銜接不重疊
        extendBodyBehindAppBar: isHomeTab,
        backgroundColor: _kObsidianScaffoldBg,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: useLightAppBarText ? Brightness.light : Brightness.dark,
            statusBarBrightness: useLightAppBarText ? Brightness.dark : Brightness.light,
          ),
          backgroundColor: isHomeTab ? Colors.transparent : _kAppBarDarkBg,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          automaticallyImplyLeading: !isWideScreen,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      widget.customInverterName,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        color: primaryAppBarColor,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    width: 8.5,
                    height: 8.5,
                    decoration: BoxDecoration(
                      color: _isDeviceOnline ? _kAccentGreen : Colors.redAccent,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: (_isDeviceOnline ? _kAccentGreen : Colors.redAccent).withValues(alpha: 0.65),
                          blurRadius: 5,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Text(
                'SN: ${widget.inverterSn}',
                style: TextStyle(
                  fontSize: 11,
                  color: secondaryAppBarColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          leading: isWideScreen
              ? null
              : IconButton(
                  icon: Icon(Icons.arrow_back_ios_new_rounded, size: 17, color: primaryAppBarColor),
                  onPressed: () {
                    if (!isHomeTab) {
                      setState(() {
                        _currentIndex = 0;
                        _activatedTabs.add(0);
                        GlobalDeviceState.dashboardTabIndex = 0;
                      });
                    } else {
                      Navigator.pop(context);
                    }
                  },
                ),
          actions: [
            Stack(
              alignment: Alignment.center,
              children: [
                IconButton(
                  icon: Icon(Icons.notifications_none_rounded, color: primaryAppBarColor, size: 25),
                  onPressed: _showNotificationSheet,
                ),
                if (_totalUnreadCount > 0)
                  Positioned(
                    right: 8,
                    top: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 2),
                      constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                      decoration: const BoxDecoration(
                        color: Colors.redAccent,
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: Text(
                          _totalUnreadCount > 99 ? '99+' : '$_totalUnreadCount',
                          style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold, height: 1.0),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: IndexedStack(
          index: _currentIndex,
          children: [
            _activatedTabs.contains(0)
                ? TickerMode(
                    enabled: _currentIndex == 0,
                    child: HomeScreen(
                      timeString: _timeString,
                      lunarString: _lunarString,
                      deviceDbId: widget.deviceDbId,
                      customInverterName: widget.customInverterName,
                      isDeviceOnline: _isDeviceOnline,
                      accountType: widget.accountType,
                      inverterSn: widget.inverterSn,
                      onDarkEnvChanged: (isDark) {
                        if (mounted && _isHomeDarkEnv != isDark) {
                          setState(() => _isHomeDarkEnv = isDark);
                        }
                      },
                    ),
                  )
                : const SizedBox.shrink(),
            _activatedTabs.contains(1)
                ? TickerMode(
                    enabled: _currentIndex == 1,
                    child: AnalysisScreen(
                      deviceDbId: widget.deviceDbId,
                      isActive: _currentIndex == 1,
                    ),
                  )
                : const SizedBox.shrink(),
            _activatedTabs.contains(2)
                ? TickerMode(
                    enabled: _currentIndex == 2,
                    child: RawDataScreen(
                      deviceDbId: widget.deviceDbId,
                      inverterSn: widget.inverterSn,
                    ),
                  )
                : const SizedBox.shrink(),
            _activatedTabs.contains(3)
                ? TickerMode(
                    enabled: _currentIndex == 3,
                    child: AlarmListScreen(
                      deviceDbId: widget.deviceDbId,
                      inverterSn: widget.inverterSn,
                    ),
                  )
                : const SizedBox.shrink(),
          ],
        ),
        // 🎯 全天候曜石黑跨平台智慧底部導覽列（支援 Android 三鍵與 iOS 展開/直立安全區）
        bottomNavigationBar: Builder(
          builder: (context) {
            final double sysBottomInset = MediaQuery.viewPaddingOf(context).bottom;
            final double navBarHeight = isWideScreen ? 54.0 : 58.0;
            final double extraBottomPadding = isWideScreen
                ? (sysBottomInset > 24.0 ? sysBottomInset : 0.0)
                : sysBottomInset;

            return Container(
              padding: EdgeInsets.only(bottom: extraBottomPadding),
              decoration: BoxDecoration(
                color: _kNavBarDarkBg,
                border: Border(
                  top: BorderSide(color: Colors.white.withValues(alpha: 0.08), width: 0.8),
                ),
              ),
              child: MediaQuery.removePadding(
                context: context,
                removeBottom: true,
                child: SizedBox(
                  height: navBarHeight,
                  child: BottomNavigationBar(
                    type: BottomNavigationBarType.fixed,
                    backgroundColor: Colors.transparent,
                    elevation: 0,
                    selectedItemColor: _kAccentTeal,
                    unselectedItemColor: Colors.white54,
                    selectedLabelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                    unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 12),
                    iconSize: 20,
                    currentIndex: _currentIndex,
                    onTap: (index) {
                      setState(() {
                        _currentIndex = index;
                        _activatedTabs.add(index);
                        GlobalDeviceState.dashboardTabIndex = index;
                      });
                    },
                    items: const [
                      BottomNavigationBarItem(
                        icon: Icon(Icons.bolt_outlined),
                        activeIcon: Icon(Icons.bolt_rounded),
                        label: '總覽',
                      ),
                      BottomNavigationBarItem(
                        icon: Icon(Icons.analytics_outlined),
                        activeIcon: Icon(Icons.analytics_rounded),
                        label: '分析',
                      ),
                      BottomNavigationBarItem(
                        icon: Icon(Icons.bar_chart_rounded),
                        activeIcon: Icon(Icons.bar_chart_rounded),
                        label: '數據',
                      ),
                      BottomNavigationBarItem(
                        icon: Icon(Icons.warning_amber_rounded),
                        activeIcon: Icon(Icons.warning_rounded),
                        label: '告警',
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}