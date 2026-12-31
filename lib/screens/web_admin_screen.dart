import 'dart:convert';
import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:universal_html/html.dart' as html;
import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../utils/mqtt_factory.dart';

import 'device_list_screen.dart';
import 'dashboard/inner_dashboard.dart';
import '../main.dart';
import '../utils/audit_logger.dart';
import 'profile_screen.dart';
import '../widgets/web_session_timeout_listener.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dtu_connection_status_dialog.dart';

// ─── 深色毛玻璃彈窗共用色票常數 ───
const Color _kGlassDialogBg = Color(0xFF141B24);
const Color _kGlassSurfaceBg = Color(0xFF1A232E);
const Color _kGlassInputBg = Color(0xFF0D131A);
const Color _kGlassTableHeaderBg = Color(0xFF1E2836);
const Color _kGlassRowEvenBg = Color(0xFF131A23);
const Color _kGlassRowOddBg = Color(0xFF18212D);
const Color _kGlassMutedText = Color(0xFF94A3B8);

// 🎯 共用深色毛玻璃 Dialog 外框封裝（單層局部模糊，省去全螢幕雙重 GPU 離屏緩衝）
Widget _buildFrostedDarkDialog({
  required double maxWidth,
  double? maxHeight,
  EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(22, 16, 22, 20),
  required Widget child,
}) {
  return Dialog(
    backgroundColor: Colors.transparent,
    elevation: 0,
    insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        maxHeight: maxHeight ?? double.infinity,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: _kGlassDialogBg.withValues(alpha: 0.90),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.13),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.55),
                  blurRadius: 32,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: child,
          ),
        ),
      ),
    ),
  );
}

// 🎯 共用深色毛玻璃二次確認小視窗
Future<bool?> _showFrostedConfirmDialog({
  required BuildContext context,
  required IconData icon,
  required Color accentColor,
  required String title,
  required String content,
  required String confirmLabel,
}) {
  return showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
      child: AlertDialog(
        backgroundColor: _kGlassDialogBg.withValues(alpha: 0.95),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: accentColor.withValues(alpha: 0.42),
            width: 1.1,
          ),
        ),
        title: Row(
          children: [
            Icon(icon, color: accentColor, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          content,
          style: const TextStyle(
            height: 1.5,
            fontSize: 13.5,
            color: Colors.white70,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              '取消',
              style: TextStyle(color: Colors.white54),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: accentColor,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              confirmLabel,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

// 🎯 共用深色輸入框樣式
InputDecoration _frostedInputDecoration({
  required String hintText,
  required Color accentColor,
  Widget? prefixIcon,
  Widget? suffixIcon,
  String? suffixText,
  EdgeInsetsGeometry contentPadding = const EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 11,
  ),
}) {
  return InputDecoration(
    hintText: hintText,
    hintStyle: const TextStyle(
      fontSize: 12.5,
      color: Colors.white38,
      fontWeight: FontWeight.normal,
    ),
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    suffixText: suffixText,
    suffixStyle: const TextStyle(color: Colors.white54, fontSize: 12.5),
    filled: true,
    fillColor: _kGlassInputBg.withValues(alpha: 0.85),
    isDense: true,
    contentPadding: contentPadding,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
    ),
    disabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: accentColor, width: 1.5),
    ),
  );
}

class WebAdminScreen extends StatefulWidget {
  const WebAdminScreen({super.key});

  @override
  State<WebAdminScreen> createState() => _WebAdminScreenState();
}

class _WebAdminScreenState extends State<WebAdminScreen> {
  int _selectedIndex = 0;
  String? _selectedDeviceDbId;
  bool _selectedDeviceIsOnline = false;
  String _selectedDeviceName = '';
  String _selectedDeviceSn = '';

  bool _isAdmin = false;
  bool _isRoot = false;
  String _userRole = '一般使用者';
  String _nickname = '使用者';
  String? _avatarUrl;

  Timer? _loginTimer;
  DateTime? _loginTime;
  final ValueNotifier<String> _loginDurationNotifier =
      ValueNotifier<String>('00:00:00');
  final ValueNotifier<String> _currentTimeNotifier = ValueNotifier<String>('');
  String _appVersion = '讀取中...';

  RealtimeChannel? _profileChannel;

  @override
  void initState() {
    super.initState();

    final DateTime now = DateTime.now();
    _currentTimeNotifier.value =
        "${now.year}/${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}";

    _initPackageInfo();
    _fetchUserProfile();
    _initLoginTimer();
    _setupProfileSubscription();

    if (GlobalDeviceState.deviceId != null) {
      _selectedDeviceDbId = GlobalDeviceState.deviceId;
      _selectedDeviceIsOnline = GlobalDeviceState.isOnline;
      _selectedDeviceName = GlobalDeviceState.customName;
      _selectedDeviceSn = GlobalDeviceState.sn;
    }
  }

  Future<void> _initPackageInfo() async {
    try {
      final PackageInfo info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() {
          _appVersion = 'v${info.version} (Build ${info.buildNumber})';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _appVersion = '版本讀取失敗';
        });
      }
    }
  }

  void _setupProfileSubscription() {
    final User? user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _profileChannel = Supabase.instance.client
        .channel('public:profiles:id=eq.${user.id}')
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'profiles',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: user.id,
          ),
          callback: (PostgresChangePayload payload) {
            if (mounted) {
              final String newRole =
                  (payload.newRecord['role'] ?? '一般使用者').toString();
              setState(() {
                _userRole = newRole;
                _isAdmin = _userRole.contains('系統管理員') || _userRole == 'admin';
                _isRoot = _userRole == '系統管理員(root)';
                final dynamic fetchedUrl = payload.newRecord['avatar_url'];
                _avatarUrl = fetchedUrl != null
                    ? '$fetchedUrl?v=${DateTime.now().millisecondsSinceEpoch}'
                    : null;
                _nickname =
                    (payload.newRecord['nickname'] ?? '使用者').toString();

                if (!_isAdmin && _selectedIndex == 2) {
                  _selectedIndex = 0;
                }
              });
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.delete,
          schema: 'public',
          table: 'profiles',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: user.id,
          ),
          callback: (PostgresChangePayload payload) {
            // 🎯 當 root 從後台刪除此帳號時，Realtime 立即收到 DELETE 事件並強制踢回登入頁
            _handleForceTerminated();
          },
        )
        .subscribe();
  }

  void _initLoginTimer() {
    final User? user = Supabase.instance.client.auth.currentUser;
    if (user?.lastSignInAt != null) {
      _loginTime = DateTime.parse(user!.lastSignInAt!).toLocal();
    } else {
      _loginTime = DateTime.now();
    }

    _loginTimer = Timer.periodic(const Duration(seconds: 1), (Timer timer) {
      if (_loginTime == null || !mounted) return;
      final DateTime now = DateTime.now();
      final String timeStr =
          "${now.year}/${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}";

      final Duration diff = now.difference(_loginTime!);
      final String h = diff.inHours.toString().padLeft(2, '0');
      final String m = (diff.inMinutes % 60).toString().padLeft(2, '0');
      final String s = (diff.inSeconds % 60).toString().padLeft(2, '0');

      // 🎯 僅更新局部 Notifier，不再每秒觸發整頁 setState 重建右側面板
      _loginDurationNotifier.value = '$h:$m:$s';
      _currentTimeNotifier.value = timeStr;
    });
  }

  Future<void> _fetchUserProfile() async {
    final User? user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final _DiagDeviceMap? data = await Supabase.instance.client
          .from('profiles')
          .select('role, avatar_url, nickname')
          .eq('id', user.id)
          .maybeSingle();

      // 🎯 若帳號已遭 root 刪除，查無 profile 資料列時立即強制登出
      if (data == null) {
        await _handleForceTerminated();
        return;
      }

      if (mounted) {
        setState(() {
          _userRole = (data['role'] ?? '一般使用者').toString();
          _isAdmin = _userRole.contains('系統管理員') || _userRole == 'admin';
          _isRoot = _userRole == '系統管理員(root)';
          final dynamic fetchedUrl = data['avatar_url'];
          _avatarUrl = fetchedUrl != null
              ? '$fetchedUrl?v=${DateTime.now().millisecondsSinceEpoch}'
              : null;
          _nickname = (data['nickname'] ?? '使用者').toString();
        });
      }
    } catch (e) {
      debugPrint('讀取使用者資料失敗: $e');
    }
  }

  Future<void> _handleLogout() async {
    GlobalDeviceState.clear();
    await logUserAction('登出', details: '使用者自 網頁版管理平台 登出');
    await Supabase.instance.client.auth.signOut();
    if (mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (BuildContext context) => const RootScreen()),
        (Route<dynamic> route) => false,
      );
    }
  }

  bool _isForceTerminating = false;

  Future<void> _handleForceTerminated() async {
    if (_isForceTerminating || !mounted) return;
    _isForceTerminating = true;

    GlobalDeviceState.clear();
    final ScaffoldMessengerState? rootMessenger =
        ScaffoldMessenger.maybeOf(context);

    // 帳號已於雲端銷毀，僅清除本地殘留的 JWT Session，不呼叫遠端 API 亦不寫入登出日誌
    try {
      await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
    } catch (_) {}

    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (BuildContext context) => const RootScreen()),
      (Route<dynamic> route) => false,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      rootMessenger
        ?..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: const Text(
              '此帳號已被系統移除或不存在，系統已自動登出。',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            duration: const Duration(seconds: 4),
          ),
        );
    });
  }

  @override
  void dispose() {
    _loginTimer?.cancel();
    _loginDurationNotifier.dispose();
    _currentTimeNotifier.dispose();
    _profileChannel?.unsubscribe();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String userEmail =
        Supabase.instance.client.auth.currentUser?.email ?? '使用者帳號';

    return Scaffold(
      backgroundColor: const Color(0xFF090D12),
      body: Stack(
        children: [
          Positioned(
            left: 250,
            top: 0,
            bottom: 0,
            right: 0,
            child: Container(
              color: const Color(0xFF090D12),
              child: _buildRightPanelContent(),
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 250,
            child: Container(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black, Colors.teal],
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: 20,
                    offset: const Offset(8, 0),
                  ),
                ],
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                  const SizedBox(height: 40),
                  const Text(
                    'FTESS Home',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.normal,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _appVersion,
                    style: const TextStyle(
                      color: Colors.tealAccent,
                      fontSize: 11,
                      letterSpacing: 0.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 32),
                  ListTile(
                    leading: Icon(
                      Icons.dashboard,
                      color:
                          _selectedIndex == 0 ? Colors.tealAccent : Colors.white,
                    ),
                    title: Text(
                      '設備列表',
                      style: TextStyle(
                        color: _selectedIndex == 0
                            ? Colors.tealAccent
                            : Colors.white,
                      ),
                    ),
                    selected: _selectedIndex == 0,
                    selectedTileColor: Colors.white.withValues(alpha: 0.15),
                    onTap: () {
                      setState(() {
                        _selectedIndex = 0;
                        _selectedDeviceDbId = null;
                        GlobalDeviceState.clear();
                      });
                    },
                  ),
                  ListTile(
                    leading: Icon(
                      Icons.apps_rounded,
                      color:
                          _selectedIndex == 1 ? Colors.tealAccent : Colors.white,
                    ),
                    title: Text(
                      '系統功能',
                      style: TextStyle(
                        color: _selectedIndex == 1
                            ? Colors.tealAccent
                            : Colors.white,
                      ),
                    ),
                    selected: _selectedIndex == 1,
                    selectedTileColor: Colors.white.withValues(alpha: 0.15),
                    onTap: () {
                      setState(() {
                        _selectedIndex = 1;
                      });
                    },
                  ),
                  if (_isAdmin)
                    ListTile(
                      leading: Icon(
                        Icons.settings_applications_rounded,
                        color: _selectedIndex == 2
                            ? Colors.tealAccent
                            : Colors.white,
                      ),
                      title: Text(
                        '進階功能',
                        style: TextStyle(
                          color: _selectedIndex == 2
                              ? Colors.tealAccent
                              : Colors.white,
                        ),
                      ),
                      selected: _selectedIndex == 2,
                      selectedTileColor: Colors.white.withValues(alpha: 0.15),
                      onTap: () {
                        setState(() {
                          _selectedIndex = 2;
                        });
                      },
                    ),
                  const Spacer(),
                  const Divider(color: Colors.white24, height: 1),
                  Material(
                    color: _selectedIndex == 3
                        ? Colors.white.withValues(alpha: 0.15)
                        : Colors.transparent,
                    child: PopupMenuButton<String>(
                      offset: const Offset(0, -160),
                      position: PopupMenuPosition.over,
                      color: const Color(0xFF18222F),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      onSelected: (String value) async {
                        if (value == 'profile') {
                          setState(() {
                            _selectedIndex = 3;
                            _selectedDeviceDbId = null;
                            GlobalDeviceState.clear();
                          });
                        } else if (value == 'idle_timeout') {
                          _showIdleTimeoutSettingsDialog();
                        } else if (value == 'logout') {
                          await _handleLogout();
                        }
                      },
                      itemBuilder: (BuildContext context) => [
                        const PopupMenuItem(
                          value: 'profile',
                          child: Row(
                            children: [
                              Icon(
                                Icons.person_rounded,
                                color: Color(0xFF2DD4BF),
                                size: 20,
                              ),
                              SizedBox(width: 8),
                              Text(
                                '關於我',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'idle_timeout',
                          child: Row(
                            children: [
                              Icon(
                                Icons.timer_outlined,
                                color: Color(0xFFFBBF24),
                                size: 20,
                              ),
                              SizedBox(width: 8),
                              Text(
                                '閒置逾時設定',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const PopupMenuDivider(),
                        const PopupMenuItem(
                          value: 'logout',
                          child: Row(
                            children: [
                              Icon(
                                Icons.logout_rounded,
                                color: Color(0xFFF87171),
                                size: 20,
                              ),
                              SizedBox(width: 8),
                              Text(
                                '登出系統',
                                style: TextStyle(
                                  color: Color(0xFFF87171),
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16.0,
                          vertical: 12.0,
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 16,
                              backgroundColor: Colors.white24,
                              backgroundImage: _avatarUrl != null
                                  ? NetworkImage(_avatarUrl!)
                                  : null,
                              child: _avatarUrl == null
                                  ? const Icon(
                                      Icons.person,
                                      size: 20,
                                      color: Colors.white,
                                    )
                                  : null,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    userEmail,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _userRole,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 11,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  ValueListenableBuilder<String>(
                                    valueListenable: _loginDurationNotifier,
                                    builder: (
                                      BuildContext context,
                                      String durationStr,
                                      _,
                                    ) {
                                      return Text(
                                        '已登入時間: $durationStr',
                                        style: const TextStyle(
                                          color: Colors.tealAccent,
                                          fontSize: 10,
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const Divider(color: Colors.white24, height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: ValueListenableBuilder<String>(
                      valueListenable: _currentTimeNotifier,
                      builder: (BuildContext context, String timeStr, _) {
                        return Text(
                          timeStr,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                            letterSpacing: 1.5,
                            fontFamily: 'Courier',
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
  }

  Widget _buildRightPanelContent() {
    if (_selectedIndex == 3) {
      return Navigator(
        key: const ValueKey('web_profile_nav'),
        onGenerateRoute: (RouteSettings settings) => MaterialPageRoute(
          builder: (BuildContext context) => ProfileScreen(
            nickname: _nickname,
            accountType: _userRole,
            userEmail: Supabase.instance.client.auth.currentUser?.email ?? '',
            avatarUrl: _avatarUrl,
            onLogout: _handleLogout,
            onProfileDataChanged: _fetchUserProfile,
          ),
        ),
      );
    }
    if (_selectedIndex == 2 && _isAdmin) {
      return _buildAdvancedFeaturesView();
    }
    if (_selectedIndex == 1) {
      return _buildSystemSettingsView();
    }

    if (_selectedDeviceDbId != null) {
      return Navigator(
        key: ValueKey('web_nav_$_selectedDeviceDbId'),
        onGenerateRoute: (RouteSettings settings) {
          return MaterialPageRoute(
            builder: (BuildContext context) => InnerDashboardNavigation(
              customInverterName: _selectedDeviceName,
              isInverterOnline: _selectedDeviceIsOnline,
              deviceDbId: _selectedDeviceDbId!,
              inverterSn: _selectedDeviceSn,
              accountType: _userRole,
            ),
          );
        },
      );
    } else {
      return DeviceListScreen(
        accountType: _userRole,
        onSelectedInverterChanged: (
          String deviceDbId,
          bool isOnline,
          String customName,
          String sn,
        ) {
          setState(() {
            _selectedDeviceDbId = deviceDbId;
            _selectedDeviceIsOnline = isOnline;
            _selectedDeviceName = customName;
            _selectedDeviceSn = sn;
          });
        },
      );
    }
  }

  // 🎯 與 DeviceListScreen 完全一致的 Scaffold + AppBar + 曜石黑漸層結構（零像素偏差）
  Widget _buildDarkFeaturePageLayout({
    required String title,
    required List<Widget> cards,
  }) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        centerTitle: false, // 👈 補上這一行，強制靠左與「設備列表」完全切齊
        title: Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: const Color(0xFF0F141C).withValues(alpha: 0.92),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: SizedBox.expand(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xFF0A0E14),
                Color(0xFF030406),
              ],
            ),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              children: cards,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSystemSettingsView() {
    return _buildDarkFeaturePageLayout(
      title: '系統功能',
      cards: [
        _buildSettingCard(
          title: '系統紀錄',
          subtitle: '匯出指定時段的設備運作數據 (.CSV)',
          icon: Icons.history_edu_rounded,
          color: const Color(0xFFC084FC),
          onTap: () => _showExportLogsDialog(),
        ),
        ValueListenableBuilder<int>(
          valueListenable: WebSessionTimeoutListener.timeoutMinutesNotifier,
          builder: (BuildContext context, int currentMinutes, _) {
            final bool isPresentationMode = currentMinutes <= 0;
            final Color accentColor = isPresentationMode
                ? const Color(0xFF2DD4BF)
                : const Color(0xFFFBBF24);

            return _buildSettingCard(
              title: '閒置逾時設定',
              subtitle: '自訂未操作自動登出等待時間',
              statusText:
                  '目前：${WebSessionTimeoutListener.formatTimeoutLabel(currentMinutes)}',
              statusColor: accentColor,
              icon: isPresentationMode
                  ? Icons.tv_rounded
                  : Icons.timer_outlined,
              color: accentColor,
              onTap: () => _showIdleTimeoutSettingsDialog(),
            );
          },
        ),
      ],
    );
  }

  Widget _buildAdvancedFeaturesView() {
    final List<Widget> generalAdminCards = [
      _buildSettingCard(
        title: '使用者操作紀錄',
        subtitle: '查詢與匯出全站使用者的操作稽核紀錄',
        icon: Icons.manage_search_rounded,
        color: const Color(0xFF818CF8),
        onTap: () => _showAuditLogsDialog(),
      ),
      _buildSettingCard(
        title: '全域公告',
        subtitle: '發送重要官方推播通知及管理歷史公告',
        icon: Icons.campaign_rounded,
        color: const Color(0xFFFBBF24),
        onTap: () => _showGlobalPushDialog(),
      ),
      _buildSettingCard(
        title: '遠端偵錯',
        subtitle: '逆變器遠端指令發送與即時回傳檢視',
        icon: Icons.terminal_rounded,
        color: const Color(0xFF2DD4BF),
        onTap: () => _showRemoteDiagnosticsDialog(),
      ),
      _buildSettingCard(
        title: 'DTU連線狀態',
        subtitle: '檢視所有 DTU 連線狀態與心跳訊號',
        icon: Icons.hub_rounded,
        color: const Color(0xFF38BDF8),
        onTap: () => _showDtuConnectionStatusDialog(),
      ),
    ];

    final List<Widget> rootOnlyCards = [
      _buildSettingCard(
        title: '管理員權限',
        subtitle: '指派、升降級或撤銷系統管理員身分',
        icon: Icons.admin_panel_settings_rounded,
        color: const Color(0xFF60A5FA),
        badgeLabel: 'ROOT',
        badgeColor: const Color(0xFFF87171),
        onTap: () => _showAdminPromotionDialog(),
      ),
      _buildSettingCard(
        title: '設備所有權強制移轉',
        subtitle: '強制轉移指定設備所有權並清除分享紀錄',
        icon: Icons.gavel_rounded,
        color: const Color(0xFFF87171),
        badgeLabel: 'ROOT',
        badgeColor: const Color(0xFFF87171),
        onTap: () => _showForceTransferDialog(),
      ),
      _buildSettingCard(
        title: '帳號刪除管理',
        subtitle: '查詢全站使用者狀態並刪除無設備之指定帳號',
        icon: Icons.person_remove_rounded,
        color: const Color(0xFFF87171),
        badgeLabel: 'ROOT',
        badgeColor: const Color(0xFFF87171),
        onTap: () => _showRootAccountDeletionDialog(),
      ),
    ];

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        centerTitle: false,
        title: const Text(
          '進階功能',
          style: TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: const Color(0xFF0F141C).withValues(alpha: 0.92),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: SizedBox.expand(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xFF0A0E14),
                Color(0xFF030406),
              ],
            ),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 16,
                  runSpacing: 16,
                  children: generalAdminCards,
                ),
                if (_isRoot) ...[
                  const SizedBox(height: 28),
                  Row(
                    children: [
                      const Icon(
                        Icons.shield_rounded,
                        size: 15,
                        color: Color(0xFFF87171),
                      ),
                      const SizedBox(width: 6),
                      const Text(
                        'ROOT 最高權限專區',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFFFCA5A5),
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Divider(
                          height: 1,
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 16,
                    runSpacing: 16,
                    children: rootOnlyCards,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    String? statusText,
    Color? statusColor,
    String? badgeLabel,
    Color? badgeColor,
  }) {
    final Color effectiveStatusColor = statusColor ?? const Color(0xFF2DD4BF);
    final Color effectiveBadgeColor = badgeColor ?? color;

    return Container(
      width: 340,
      constraints: const BoxConstraints(minHeight: 152),
      decoration: BoxDecoration(
        color: const Color(0xFF1C232E),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.10),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          hoverColor: Colors.white.withValues(alpha: 0.04),
          splashColor: color.withValues(alpha: 0.10),
          highlightColor: Colors.white.withValues(alpha: 0.03),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: color.withValues(alpha: 0.30),
                              width: 1,
                            ),
                          ),
                          child: Icon(icon, size: 22, color: color),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                        if (badgeLabel != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  effectiveBadgeColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color:
                                    effectiveBadgeColor.withValues(alpha: 0.40),
                              ),
                            ),
                            child: Text(
                              badgeLabel,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: effectiveBadgeColor,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        const Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: Colors.white38,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 13,
                        color: _kGlassMutedText,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
                if (statusText != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: effectiveStatusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: effectiveStatusColor.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      statusText,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: effectiveStatusColor,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────
  // 1. 使用者操作紀錄（深色毛玻璃版）
  // ─────────────────────────────────────────────────────────
  void _showAuditLogsDialog() {
    final TextEditingController searchController = TextEditingController();
    bool isLoading = true;
    bool isDownloading = false;
    String categoryFilter = 'all';
    List<_DiagDeviceMap> logs = [];
    bool isInitialized = false;

    const Color accentIndigo = Color(0xFF818CF8);

    String classifyAction(String action) {
      if (action.contains('刪除') ||
          action.contains('強制移轉') ||
          action.contains('踢除') ||
          action.contains('註銷')) {
        return 'danger';
      }
      if (action.contains('權限')) return 'role';
      if (action.contains('登入') || action.contains('登出')) return 'auth';
      if (action.contains('設備') ||
          action.contains('參數') ||
          action.contains('電價') ||
          action.contains('排程') ||
          action.contains('備援') ||
          action.contains('區域') ||
          action.contains('電池')) {
        return 'device';
      }
      return 'other';
    }

    Color colorForCategory(String cat) {
      switch (cat) {
        case 'auth':
          return const Color(0xFF2DD4BF);
        case 'device':
          return const Color(0xFFFBBF24);
        case 'role':
          return const Color(0xFF60A5FA);
        case 'danger':
          return const Color(0xFFF87171);
        default:
          return const Color(0xFF94A3B8);
      }
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> loadData() async {
            setDialogState(() => isLoading = true);
            try {
              final dynamic data = await Supabase.instance.client
                  .from('user_activity_logs')
                  .select()
                  .order('created_at', ascending: false)
                  .limit(1000);

              if (dialogContext.mounted && data is List) {
                setDialogState(() {
                  logs = data
                      .map((dynamic e) => _DiagDeviceMap.from(e as Map))
                      .toList();
                  isLoading = false;
                });
              }
            } catch (e) {
              debugPrint('讀取日誌失敗: $e');
              if (dialogContext.mounted) {
                setDialogState(() => isLoading = false);
              }
            }
          }

          if (!isInitialized) {
            isInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              loadData();
            });
          }

          final String keyword = searchController.text.trim().toLowerCase();

          final List<_DiagDeviceMap> keywordMatched = logs.where(
            (_DiagDeviceMap log) {
              if (keyword.isEmpty) return true;
              final String email =
                  (log['user_email'] ?? '').toString().toLowerCase();
              final String action =
                  (log['action'] ?? '').toString().toLowerCase();
              final String details =
                  (log['details'] ?? '').toString().toLowerCase();
              return email.contains(keyword) ||
                  action.contains(keyword) ||
                  details.contains(keyword);
            },
          ).toList();

          final int totalCount = keywordMatched.length;
          final int authCount = keywordMatched
              .where(
                (_DiagDeviceMap l) =>
                    classifyAction((l['action'] ?? '').toString()) == 'auth',
              )
              .length;
          final int deviceCount = keywordMatched
              .where(
                (_DiagDeviceMap l) =>
                    classifyAction((l['action'] ?? '').toString()) == 'device',
              )
              .length;
          final int roleCount = keywordMatched
              .where(
                (_DiagDeviceMap l) =>
                    classifyAction((l['action'] ?? '').toString()) == 'role',
              )
              .length;
          final int dangerCount = keywordMatched
              .where(
                (_DiagDeviceMap l) =>
                    classifyAction((l['action'] ?? '').toString()) == 'danger',
              )
              .length;

          final List<_DiagDeviceMap> filteredLogs = keywordMatched.where(
            (_DiagDeviceMap log) {
              if (categoryFilter == 'all') return true;
              return classifyAction((log['action'] ?? '').toString()) ==
                  categoryFilter;
            },
          ).toList();

          Widget buildFilterChip({
            required String keyVal,
            required String label,
            required int count,
            required Color activeColor,
          }) {
            final bool selected = categoryFilter == keyVal;
            return ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                '$label ($count)',
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white70,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
              selected: selected,
              selectedColor: activeColor.withValues(alpha: 0.28),
              backgroundColor: _kGlassSurfaceBg,
              showCheckmark: false,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(
                  color: selected
                      ? activeColor.withValues(alpha: 0.75)
                      : Colors.white.withValues(alpha: 0.12),
                ),
              ),
              onSelected: (_) => setDialogState(() => categoryFilter = keyVal),
            );
          }

          return _buildFrostedDarkDialog(
            maxWidth: 1020,
            maxHeight: 620,
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.manage_search_rounded,
                      color: accentIndigo,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '使用者操作紀錄',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '最近 1,000 筆',
                      style: TextStyle(fontSize: 12, color: Colors.white38),
                    ),
                    const Spacer(),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF2DD4BF),
                        side: BorderSide(
                          color:
                              const Color(0xFF2DD4BF).withValues(alpha: 0.45),
                        ),
                        backgroundColor:
                            const Color(0xFF2DD4BF).withValues(alpha: 0.08),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: (isDownloading || filteredLogs.isEmpty)
                          ? null
                          : () async {
                              setDialogState(() => isDownloading = true);
                              try {
                                const List<String> headers = [
                                  '時間',
                                  '使用者帳號',
                                  '操作類型',
                                  '詳細內容',
                                ];
                                final List<String> csvRows = [
                                  headers.join(','),
                                ];

                                for (final _DiagDeviceMap log in filteredLogs) {
                                  final DateTime time = DateTime.parse(
                                    log['created_at'].toString(),
                                  ).toLocal();
                                  final String timeStr =
                                      '${time.year}/${time.month.toString().padLeft(2, '0')}/${time.day.toString().padLeft(2, '0')} '
                                      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}';

                                  String details = log['details']
                                          ?.toString()
                                          .replaceAll('"', '""') ??
                                      '';
                                  if (details.contains(',') ||
                                      details.contains('\n')) {
                                    details = '"$details"';
                                  }

                                  csvRows.add(
                                    [
                                      timeStr,
                                      (log['user_email'] ?? '').toString(),
                                      (log['action'] ?? '').toString(),
                                      details,
                                    ].join(','),
                                  );
                                }

                                final String csvContent =
                                    '\uFEFF${csvRows.join('\n')}';
                                final List<int> bytes = utf8.encode(csvContent);

                                if (kIsWeb) {
                                  html.AnchorElement(
                                    href: html.Url.createObjectUrlFromBlob(
                                      html.Blob([bytes]),
                                    ),
                                  )
                                    ..setAttribute(
                                      'download',
                                      'FTESS_系統操作紀錄.csv',
                                    )
                                    ..click();
                                }

                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('✅ 操作紀錄已成功匯出 CSV！'),
                                      backgroundColor: Colors.teal,
                                    ),
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('匯出失敗: $e'),
                                      backgroundColor: Colors.redAccent,
                                    ),
                                  );
                                }
                              } finally {
                                if (dialogContext.mounted) {
                                  setDialogState(() => isDownloading = false);
                                }
                              }
                            },
                      icon: isDownloading
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                color: Color(0xFF2DD4BF),
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(Icons.download_rounded, size: 15),
                      label: const Text(
                        '匯出 CSV',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF4F46E5),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        elevation: 0,
                      ),
                      onPressed: isLoading ? null : () => loadData(),
                      icon: isLoading
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                      label: const Text(
                        '刷新',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: '關閉',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(dialogContext),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Wrap(
                      spacing: 6,
                      children: [
                        buildFilterChip(
                          keyVal: 'all',
                          label: '全部',
                          count: totalCount,
                          activeColor: accentIndigo,
                        ),
                        buildFilterChip(
                          keyVal: 'auth',
                          label: '登入登出',
                          count: authCount,
                          activeColor: const Color(0xFF2DD4BF),
                        ),
                        buildFilterChip(
                          keyVal: 'device',
                          label: '設備設定',
                          count: deviceCount,
                          activeColor: const Color(0xFFFBBF24),
                        ),
                        buildFilterChip(
                          keyVal: 'role',
                          label: '權限異動',
                          count: roleCount,
                          activeColor: const Color(0xFF60A5FA),
                        ),
                        buildFilterChip(
                          keyVal: 'danger',
                          label: '危險操作',
                          count: dangerCount,
                          activeColor: const Color(0xFFF87171),
                        ),
                      ],
                    ),
                    const Spacer(),
                    SizedBox(
                      width: 250,
                      child: TextField(
                        controller: searchController,
                        onChanged: (_) => setDialogState(() {}),
                        onSubmitted: (_) => loadData(),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white,
                        ),
                        cursorColor: accentIndigo,
                        decoration: _frostedInputDecoration(
                          hintText: '搜尋帳號、動作或內容...',
                          accentColor: accentIndigo,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 9,
                            horizontal: 10,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            color: accentIndigo,
                            size: 18,
                          ),
                          suffixIcon: searchController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 15,
                                    color: Colors.white54,
                                  ),
                                  onPressed: () {
                                    searchController.clear();
                                    setDialogState(() {});
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: isLoading
                      ? const Center(
                          child: CircularProgressIndicator(color: accentIndigo),
                        )
                      : filteredLogs.isEmpty
                          ? const Center(
                              child: Text(
                                '查無符合條件的操作紀錄',
                                style: TextStyle(
                                  color: Colors.white38,
                                  fontSize: 13.5,
                                ),
                              ),
                            )
                          : Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.10),
                                ),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Column(
                                  children: [
                                    Container(
                                      color: _kGlassTableHeaderBg,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: const Row(
                                        children: [
                                          SizedBox(
                                            width: 124,
                                            child: Text(
                                              '操作類型',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          Expanded(
                                            flex: 3,
                                            child: Text(
                                              '使用者帳號',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          Expanded(
                                            flex: 5,
                                            child: Text(
                                              '詳細內容',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 148,
                                            child: Text(
                                              '紀錄時間',
                                              maxLines: 1,
                                              textAlign: TextAlign.right,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Divider(
                                      height: 1,
                                      color:
                                          Colors.white.withValues(alpha: 0.08),
                                    ),
                                    Expanded(
                                      child: ListView.separated(
                                        itemCount: filteredLogs.length,
                                        separatorBuilder: (_, _) => Divider(
                                          height: 1,
                                          color: Colors.white
                                              .withValues(alpha: 0.06),
                                        ),
                                        itemBuilder: (
                                          BuildContext context,
                                          int index,
                                        ) {
                                          final _DiagDeviceMap log =
                                              filteredLogs[index];
                                          final String actionStr =
                                              (log['action'] ?? '--')
                                                  .toString();
                                          final String emailStr =
                                              (log['user_email'] ?? '--')
                                                  .toString();
                                          final String detailStr =
                                              (log['details'] ?? '--')
                                                  .toString();

                                          final DateTime time = DateTime.parse(
                                            log['created_at'].toString(),
                                          ).toLocal();
                                          final String timeStr =
                                              '${time.year}/${time.month.toString().padLeft(2, '0')}/${time.day.toString().padLeft(2, '0')} '
                                              '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}';

                                          final String cat =
                                              classifyAction(actionStr);
                                          final Color badgeColor =
                                              colorForCategory(cat);

                                          return Container(
                                            color: index.isEven
                                                ? _kGlassRowEvenBg
                                                : _kGlassRowOddBg,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 9.5,
                                            ),
                                            child: Row(
                                              children: [
                                                SizedBox(
                                                  width: 124,
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    child: Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 8,
                                                        vertical: 3,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: badgeColor
                                                            .withValues(
                                                              alpha: 0.14,
                                                            ),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(6),
                                                        border: Border.all(
                                                          color: badgeColor
                                                              .withValues(
                                                                alpha: 0.42,
                                                              ),
                                                        ),
                                                      ),
                                                      child: Text(
                                                        actionStr,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: badgeColor,
                                                          fontSize: 11.5,
                                                          fontWeight:
                                                              FontWeight.bold,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 3,
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: 10,
                                                    ),
                                                    child: SelectableText(
                                                      emailStr,
                                                      maxLines: 1,
                                                      style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 12.5,
                                                        color: Colors.white,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  flex: 5,
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: 10,
                                                    ),
                                                    child: SelectableText(
                                                      detailStr,
                                                      style: const TextStyle(
                                                        fontSize: 12.5,
                                                        color: Color(
                                                          0xFFCBD5E1,
                                                        ),
                                                        height: 1.35,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                SizedBox(
                                                  width: 148,
                                                  child: Text(
                                                    timeStr,
                                                    textAlign: TextAlign.right,
                                                    maxLines: 1,
                                                    style: const TextStyle(
                                                      fontFamily: 'Courier',
                                                      fontSize: 11.5,
                                                      color: _kGlassMutedText,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ─────────────────────────────────────────────────────────
  // 2. 管理員權限（深色毛玻璃版）
  // ─────────────────────────────────────────────────────────
  void _showAdminPromotionDialog() {
    if (!_isRoot) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text('權限不足：此功能僅限系統管理員(root)使用'),
            backgroundColor: Colors.redAccent,
          ),
        );
      return;
    }

    final TextEditingController emailController = TextEditingController();
    final String currentLoginEmail =
        (Supabase.instance.client.auth.currentUser?.email ?? '')
            .trim()
            .toLowerCase();
    final String currentLoginUid =
        Supabase.instance.client.auth.currentUser?.id ?? '';

    bool isProcessing = false;
    bool isLoadingList = true;
    String roleFilter = 'all';
    List<_DiagDeviceMap> adminList = [];
    bool isInitialized = false;

    const Color accentBlue = Color(0xFF60A5FA);

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> loadAdmins() async {
            setDialogState(() => isLoadingList = true);
            try {
              final dynamic res =
                  await Supabase.instance.client.rpc('get_admin_users');
              if (dialogContext.mounted && res is List) {
                setDialogState(() {
                  adminList = res
                      .map((dynamic e) => _DiagDeviceMap.from(e as Map))
                      .toList();
                  isLoadingList = false;
                });
              }
            } catch (e) {
              debugPrint('讀取管理員清單失敗: $e');
              if (dialogContext.mounted) {
                setDialogState(() => isLoadingList = false);
              }
            }
          }

          if (!isInitialized) {
            isInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              loadAdmins();
            });
          }

          Future<void> changeAdminRole(
            bool makeAdmin, {
            String? targetEmail,
          }) async {
            final String email = (targetEmail ?? emailController.text).trim();
            if (email.isEmpty) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('請輸入欲新增的管理員信箱'),
                    backgroundColor: Colors.orange,
                  ),
                );
              return;
            }

            if (!makeAdmin && email.toLowerCase() == currentLoginEmail) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('安全限制：無法撤銷或降級自己的帳號權限'),
                    backgroundColor: Colors.redAccent,
                  ),
                );
              return;
            }

            if (!makeAdmin) {
              final bool? confirm = await _showFrostedConfirmDialog(
                context: context,
                icon: Icons.remove_moderator_rounded,
                accentColor: Colors.redAccent,
                title: '撤銷管理員權限',
                content: '確定將「$email」降回一般使用者？\n對方將立即失去全站設備檢視與後台權限。',
                confirmLabel: '確定撤銷',
              );
              if (confirm != true) return;
            }

            setDialogState(() => isProcessing = true);
            try {
              final String rpcName = makeAdmin
                  ? 'promote_to_admin_by_email'
                  : 'demote_from_admin_by_email';
              final dynamic response = await Supabase.instance.client.rpc(
                rpcName,
                params: {'target_email': email},
              );

              if (!dialogContext.mounted || !context.mounted) return;

              if (response['success'] == true) {
                await logUserAction(
                  '權限變動',
                  details:
                      '將帳號 $email ${makeAdmin ? '升級為系統管理員' : '降級為一般使用者'}',
                );
                emailController.clear();
                await loadAdmins();

                if (!dialogContext.mounted || !context.mounted) return;
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(response['message'].toString()),
                      backgroundColor: Colors.teal,
                    ),
                  );
              } else {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(response['message'].toString()),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } catch (e) {
              if (dialogContext.mounted && context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text('發生錯誤: $e'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } finally {
              if (dialogContext.mounted) {
                setDialogState(() => isProcessing = false);
              }
            }
          }

          Future<void> changeRootRole({
            required String targetEmail,
            required bool makeRoot,
          }) async {
            final String cleanEmail = targetEmail.trim();
            if (cleanEmail.isEmpty) return;

            if (!makeRoot && cleanEmail.toLowerCase() == currentLoginEmail) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('安全限制：無法將自己的帳號降級'),
                    backgroundColor: Colors.redAccent,
                  ),
                );
              return;
            }

            final bool? confirm = await _showFrostedConfirmDialog(
              context: context,
              icon: makeRoot
                  ? Icons.shield_rounded
                  : Icons.arrow_downward_rounded,
              accentColor:
                  makeRoot ? Colors.deepOrangeAccent : Colors.orange.shade700,
              title: makeRoot ? '升級為 root 確認' : '降級為一般管理員確認',
              content: makeRoot
                  ? '確定將「$cleanEmail」升級為「系統管理員(root)」？\n升級後將擁有管理員指派與設備強制移轉等最高權限。'
                  : '確定撤銷「$cleanEmail」的 root 身分並降為一般「系統管理員」？',
              confirmLabel: makeRoot ? '確定升級' : '確定降級',
            );

            if (confirm != true) return;

            setDialogState(() => isProcessing = true);
            try {
              final dynamic response = await Supabase.instance.client.rpc(
                'change_root_role_by_email',
                params: {
                  'target_email': cleanEmail,
                  'make_root': makeRoot,
                },
              );

              if (!dialogContext.mounted || !context.mounted) return;

              if (response['success'] == true) {
                await logUserAction(
                  '權限變動',
                  details: makeRoot
                      ? '將系統管理員 $cleanEmail 升級為「系統管理員(root)」'
                      : '撤銷 $cleanEmail 的 root 權限，降級為「系統管理員」',
                );
                await loadAdmins();

                if (!dialogContext.mounted || !context.mounted) return;
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(response['message'].toString()),
                      backgroundColor: Colors.teal,
                    ),
                  );
              } else {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(response['message'].toString()),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } catch (e) {
              if (dialogContext.mounted && context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text('權限變更失敗: $e'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } finally {
              if (dialogContext.mounted) {
                setDialogState(() => isProcessing = false);
              }
            }
          }

          Widget buildRoleChip({
            required String keyVal,
            required String label,
            required int count,
            required Color activeColor,
          }) {
            final bool selected = roleFilter == keyVal;
            return ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                '$label ($count)',
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white70,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
              selected: selected,
              selectedColor: activeColor.withValues(alpha: 0.28),
              backgroundColor: _kGlassSurfaceBg,
              showCheckmark: false,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(
                  color: selected
                      ? activeColor.withValues(alpha: 0.75)
                      : Colors.white.withValues(alpha: 0.12),
                ),
              ),
              onSelected: (_) => setDialogState(() => roleFilter = keyVal),
            );
          }

          final int totalCount = adminList.length;
          final int rootCount = adminList
              .where((_DiagDeviceMap a) => a['role'] == '系統管理員(root)')
              .length;
          final int generalAdminCount = totalCount - rootCount;

          final List<_DiagDeviceMap> filteredList = adminList.where(
            (_DiagDeviceMap a) {
              final bool isTargetRoot = a['role'] == '系統管理員(root)';
              if (roleFilter == 'root') return isTargetRoot;
              if (roleFilter == 'admin') return !isTargetRoot;
              return true;
            },
          ).toList();

          return _buildFrostedDarkDialog(
            maxWidth: 780,
            maxHeight: 540,
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.admin_panel_settings_rounded,
                      color: accentBlue,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '管理員權限',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF2563EB),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        elevation: 0,
                      ),
                      onPressed: (isLoadingList || isProcessing)
                          ? null
                          : () => loadAdmins(),
                      icon: isLoadingList
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                      label: const Text(
                        '刷新',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: '關閉',
                      visualDensity: VisualDensity.compact,
                      onPressed: isProcessing
                          ? null
                          : () => Navigator.pop(dialogContext),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Wrap(
                      spacing: 6,
                      children: [
                        buildRoleChip(
                          keyVal: 'all',
                          label: '全部',
                          count: totalCount,
                          activeColor: accentBlue,
                        ),
                        buildRoleChip(
                          keyVal: 'root',
                          label: 'root',
                          count: rootCount,
                          activeColor: const Color(0xFFF87171),
                        ),
                        buildRoleChip(
                          keyVal: 'admin',
                          label: '一般管理員',
                          count: generalAdminCount,
                          activeColor: const Color(0xFF2DD4BF),
                        ),
                      ],
                    ),
                    const Spacer(),
                    SizedBox(
                      width: 250,
                      child: TextField(
                        controller: emailController,
                        keyboardType: TextInputType.emailAddress,
                        onChanged: (_) => setDialogState(() {}),
                        onSubmitted: (_) {
                          if (!isProcessing) changeAdminRole(true);
                        },
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white,
                        ),
                        cursorColor: accentBlue,
                        decoration: _frostedInputDecoration(
                          hintText: '輸入信箱新增管理員...',
                          accentColor: accentBlue,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 9,
                            horizontal: 10,
                          ),
                          prefixIcon: const Icon(
                            Icons.person_add_alt_1_rounded,
                            color: accentBlue,
                            size: 17,
                          ),
                          suffixIcon: emailController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 15,
                                    color: Colors.white54,
                                  ),
                                  onPressed: () {
                                    emailController.clear();
                                    setDialogState(() {});
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 34,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF2563EB),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          minimumSize: Size.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          elevation: 0,
                        ),
                        onPressed:
                            isProcessing ? null : () => changeAdminRole(true),
                        child: isProcessing
                            ? const SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text(
                                '新增',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: isLoadingList
                      ? const Center(
                          child: CircularProgressIndicator(color: accentBlue),
                        )
                      : filteredList.isEmpty
                          ? const Center(
                              child: Text(
                                '無符合條件的管理員帳號',
                                style: TextStyle(
                                  color: Colors.white38,
                                  fontSize: 13.5,
                                ),
                              ),
                            )
                          : Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.10),
                                ),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Column(
                                  children: [
                                    Container(
                                      color: _kGlassTableHeaderBg,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: const Row(
                                        children: [
                                          SizedBox(
                                            width: 136,
                                            child: Text(
                                              '權限角色',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          Expanded(
                                            child: Text(
                                              '帳號信箱 / 暱稱',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 164,
                                            child: Text(
                                              '操作',
                                              maxLines: 1,
                                              textAlign: TextAlign.right,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Divider(
                                      height: 1,
                                      color:
                                          Colors.white.withValues(alpha: 0.08),
                                    ),
                                    Expanded(
                                      child: ListView.separated(
                                        itemCount: filteredList.length,
                                        separatorBuilder: (_, _) => Divider(
                                          height: 1,
                                          color: Colors.white
                                              .withValues(alpha: 0.06),
                                        ),
                                        itemBuilder: (
                                          BuildContext context,
                                          int index,
                                        ) {
                                          final _DiagDeviceMap admin =
                                              filteredList[index];
                                          final String email =
                                              (admin['email'] ?? '').toString();
                                          final String nickname =
                                              (admin['nickname'] ?? '')
                                                  .toString()
                                                  .trim();
                                          final String uid =
                                              (admin['id'] ?? '').toString();
                                          final String role =
                                              (admin['role'] ?? '系統管理員')
                                                  .toString();
                                          final bool isTargetRoot =
                                              role == '系統管理員(root)';
                                          final bool isSelf =
                                              (email.toLowerCase() ==
                                                      currentLoginEmail &&
                                                  currentLoginEmail
                                                      .isNotEmpty) ||
                                              (uid == currentLoginUid &&
                                                  currentLoginUid.isNotEmpty);

                                          final Color badgeColor = isTargetRoot
                                              ? const Color(0xFFF87171)
                                              : const Color(0xFF2DD4BF);

                                          return Container(
                                            color: index.isEven
                                                ? _kGlassRowEvenBg
                                                : _kGlassRowOddBg,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 10,
                                            ),
                                            child: Row(
                                              children: [
                                                SizedBox(
                                                  width: 136,
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    child: Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 8,
                                                        vertical: 3.5,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: badgeColor
                                                            .withValues(
                                                              alpha: 0.14,
                                                            ),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(6),
                                                        border: Border.all(
                                                          color: badgeColor
                                                              .withValues(
                                                                alpha: 0.42,
                                                              ),
                                                        ),
                                                      ),
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          Icon(
                                                            isTargetRoot
                                                                ? Icons
                                                                    .shield_rounded
                                                                : Icons
                                                                    .verified_user_outlined,
                                                            size: 13,
                                                            color: badgeColor,
                                                          ),
                                                          const SizedBox(
                                                            width: 4,
                                                          ),
                                                          Text(
                                                            isTargetRoot
                                                                ? '系統管理員(root)'
                                                                : '系統管理員',
                                                            style: TextStyle(
                                                              fontSize: 11.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                              color: badgeColor,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: 10,
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Row(
                                                          children: [
                                                            Flexible(
                                                              child:
                                                                  SelectableText(
                                                                email,
                                                                maxLines: 1,
                                                                style:
                                                                    const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  fontSize: 13,
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                              ),
                                                            ),
                                                            if (isSelf) ...[
                                                              const SizedBox(
                                                                width: 6,
                                                              ),
                                                              const Text(
                                                                '(本人)',
                                                                style:
                                                                    TextStyle(
                                                                  fontSize:
                                                                      11.5,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                  color: Colors
                                                                      .white54,
                                                                ),
                                                              ),
                                                            ],
                                                          ],
                                                        ),
                                                        if (nickname
                                                            .isNotEmpty) ...[
                                                          const SizedBox(
                                                            height: 2,
                                                          ),
                                                          Text(
                                                            nickname,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style:
                                                                const TextStyle(
                                                              fontSize: 11.5,
                                                              color:
                                                                  _kGlassMutedText,
                                                            ),
                                                          ),
                                                        ],
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                SizedBox(
                                                  width: 164,
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerRight,
                                                    child: isSelf
                                                        ? const Padding(
                                                            padding:
                                                                EdgeInsets.only(
                                                              right: 12,
                                                            ),
                                                            child: Text(
                                                              '--',
                                                              style: TextStyle(
                                                                color: Colors
                                                                    .white24,
                                                              ),
                                                            ),
                                                          )
                                                        : isTargetRoot
                                                            ? OutlinedButton(
                                                                style: OutlinedButton
                                                                    .styleFrom(
                                                                  foregroundColor:
                                                                      const Color(
                                                                    0xFFFBBF24,
                                                                  ),
                                                                  side:
                                                                      BorderSide(
                                                                    color: const Color(
                                                                      0xFFFBBF24,
                                                                    ).withValues(
                                                                      alpha:
                                                                          0.45,
                                                                    ),
                                                                  ),
                                                                  backgroundColor:
                                                                      const Color(
                                                                    0xFFFBBF24,
                                                                  ).withValues(
                                                                    alpha: 0.08,
                                                                  ),
                                                                  padding:
                                                                      const EdgeInsets
                                                                          .symmetric(
                                                                    horizontal:
                                                                        10,
                                                                    vertical: 5,
                                                                  ),
                                                                  minimumSize:
                                                                      Size.zero,
                                                                  tapTargetSize:
                                                                      MaterialTapTargetSize
                                                                          .shrinkWrap,
                                                                  shape:
                                                                      RoundedRectangleBorder(
                                                                    borderRadius:
                                                                        BorderRadius
                                                                            .circular(
                                                                      6,
                                                                    ),
                                                                  ),
                                                                ),
                                                                onPressed: isProcessing
                                                                    ? null
                                                                    : () => changeRootRole(
                                                                          targetEmail:
                                                                              email,
                                                                          makeRoot:
                                                                              false,
                                                                        ),
                                                                child:
                                                                    const Text(
                                                                  '降為管理員',
                                                                  style:
                                                                      TextStyle(
                                                                    fontSize:
                                                                        11.5,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .bold,
                                                                  ),
                                                                ),
                                                              )
                                                            : Row(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  OutlinedButton(
                                                                    style: OutlinedButton
                                                                        .styleFrom(
                                                                      foregroundColor:
                                                                          const Color(
                                                                        0xFFFB923C,
                                                                      ),
                                                                      side:
                                                                          BorderSide(
                                                                        color: const Color(
                                                                          0xFFFB923C,
                                                                        ).withValues(
                                                                          alpha:
                                                                              0.50,
                                                                        ),
                                                                      ),
                                                                      backgroundColor:
                                                                          const Color(
                                                                        0xFFFB923C,
                                                                      ).withValues(
                                                                        alpha:
                                                                            0.08,
                                                                      ),
                                                                      padding: const EdgeInsets
                                                                          .symmetric(
                                                                        horizontal:
                                                                            10,
                                                                        vertical:
                                                                            5,
                                                                      ),
                                                                      minimumSize:
                                                                          Size
                                                                              .zero,
                                                                      tapTargetSize:
                                                                          MaterialTapTargetSize
                                                                              .shrinkWrap,
                                                                      shape:
                                                                          RoundedRectangleBorder(
                                                                        borderRadius:
                                                                            BorderRadius.circular(
                                                                          6,
                                                                        ),
                                                                      ),
                                                                    ),
                                                                    onPressed: isProcessing
                                                                        ? null
                                                                        : () => changeRootRole(
                                                                              targetEmail:
                                                                                  email,
                                                                              makeRoot:
                                                                                  true,
                                                                            ),
                                                                    child:
                                                                        const Text(
                                                                      '升為 root',
                                                                      style:
                                                                          TextStyle(
                                                                        fontSize:
                                                                            11.5,
                                                                        fontWeight:
                                                                            FontWeight.bold,
                                                                      ),
                                                                    ),
                                                                  ),
                                                                  const SizedBox(
                                                                    width: 6,
                                                                  ),
                                                                  OutlinedButton(
                                                                    style: OutlinedButton
                                                                        .styleFrom(
                                                                      foregroundColor:
                                                                          const Color(
                                                                        0xFFF87171,
                                                                      ),
                                                                      side:
                                                                          BorderSide(
                                                                        color: const Color(
                                                                          0xFFF87171,
                                                                        ).withValues(
                                                                          alpha:
                                                                              0.50,
                                                                        ),
                                                                      ),
                                                                      backgroundColor:
                                                                          const Color(
                                                                        0xFFF87171,
                                                                      ).withValues(
                                                                        alpha:
                                                                            0.08,
                                                                      ),
                                                                      padding: const EdgeInsets
                                                                          .symmetric(
                                                                        horizontal:
                                                                            10,
                                                                        vertical:
                                                                            5,
                                                                      ),
                                                                      minimumSize:
                                                                          Size
                                                                              .zero,
                                                                      tapTargetSize:
                                                                          MaterialTapTargetSize
                                                                              .shrinkWrap,
                                                                      shape:
                                                                          RoundedRectangleBorder(
                                                                        borderRadius:
                                                                            BorderRadius.circular(
                                                                          6,
                                                                        ),
                                                                      ),
                                                                    ),
                                                                    onPressed: isProcessing
                                                                        ? null
                                                                        : () => changeAdminRole(
                                                                              false,
                                                                              targetEmail:
                                                                                  email,
                                                                            ),
                                                                    child:
                                                                        const Text(
                                                                      '撤銷',
                                                                      style:
                                                                          TextStyle(
                                                                        fontSize:
                                                                            11.5,
                                                                        fontWeight:
                                                                            FontWeight.bold,
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ─────────────────────────────────────────────────────────
  // 3. 全域公告（深色毛玻璃版）
  // ─────────────────────────────────────────────────────────
  void _showGlobalPushDialog() {
    final TextEditingController titleController = TextEditingController();
    final TextEditingController bodyController = TextEditingController();
    final TextEditingController searchController = TextEditingController();

    bool isSending = false;
    bool isLoadingList = true;
    String? deletingId;
    List<_DiagDeviceMap> broadcasts = [];
    bool isInitialized = false;

    const Color accentAmber = Color(0xFFFBBF24);
    final Color primaryOrangeBtn = Colors.orange.shade800;

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> loadBroadcasts() async {
            setDialogState(() => isLoadingList = true);
            try {
              final dynamic data = await Supabase.instance.client
                  .from('system_broadcasts')
                  .select()
                  .order('created_at', ascending: false);
              if (dialogContext.mounted && data is List) {
                setDialogState(() {
                  broadcasts = data
                      .map((dynamic e) => _DiagDeviceMap.from(e as Map))
                      .toList();
                  isLoadingList = false;
                });
              }
            } catch (e) {
              debugPrint('讀取公告失敗: $e');
              if (dialogContext.mounted) {
                setDialogState(() => isLoadingList = false);
              }
            }
          }

          if (!isInitialized) {
            isInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              loadBroadcasts();
            });
          }

          Future<void> publishBroadcast() async {
            final String title = titleController.text.trim();
            final String message = bodyController.text.trim();

            if (title.isEmpty || message.isEmpty) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('公告標題與內容均不得為空'),
                    backgroundColor: Colors.orange,
                  ),
                );
              return;
            }

            setDialogState(() => isSending = true);
            try {
              await Supabase.instance.client.from('system_broadcasts').insert({
                'title': title,
                'message': message,
              });

              await Supabase.instance.client.functions.invoke(
                'broadcast-notification',
                body: {'title': title, 'body': message},
              );

              await logUserAction('發送全域公告', details: '標題: $title');

              titleController.clear();
              bodyController.clear();
              await loadBroadcasts();

              if (context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    const SnackBar(
                      content: Text('✅ 系統公告已發佈並推播通知全站用戶'),
                      backgroundColor: Colors.teal,
                    ),
                  );
              }
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text('公告發送失敗: $e'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } finally {
              if (dialogContext.mounted) {
                setDialogState(() => isSending = false);
              }
            }
          }

          Future<void> deleteBroadcast(String id, String titleText) async {
            final bool? confirm = await _showFrostedConfirmDialog(
              context: context,
              icon: Icons.delete_outline_rounded,
              accentColor: Colors.redAccent,
              title: '刪除公告確認',
              content: '確定要刪除「$titleText」嗎？\n刪除後，所有使用者端將不再顯示此筆公告。',
              confirmLabel: '確定刪除',
            );

            if (confirm != true) return;

            setDialogState(() => deletingId = id);
            try {
              await Supabase.instance.client
                  .from('system_broadcasts')
                  .delete()
                  .eq('id', id);
              await logUserAction('刪除全域公告', details: '刪除公告標題: $titleText');
              await loadBroadcasts();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('✅ 公告已成功刪除'),
                    backgroundColor: Colors.teal,
                  ),
                );
              }
            } catch (e) {
              debugPrint('刪除公告失敗: $e');
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('刪除失敗: $e'),
                    backgroundColor: Colors.redAccent,
                  ),
                );
              }
            } finally {
              if (dialogContext.mounted) {
                setDialogState(() => deletingId = null);
              }
            }
          }

          final String query = searchController.text.trim().toLowerCase();
          final List<_DiagDeviceMap> filteredBroadcasts = broadcasts.where(
            (_DiagDeviceMap b) {
              if (query.isEmpty) return true;
              final String t = (b['title'] ?? '').toString().toLowerCase();
              final String m = (b['message'] ?? '').toString().toLowerCase();
              return t.contains(query) || m.contains(query);
            },
          ).toList();

          final bool hasDraft =
              titleController.text.isNotEmpty || bodyController.text.isNotEmpty;

          return _buildFrostedDarkDialog(
            maxWidth: 860,
            maxHeight: 620,
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.campaign_rounded,
                      color: accentAmber,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '全域公告',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primaryOrangeBtn,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        elevation: 0,
                      ),
                      onPressed: (isLoadingList || isSending)
                          ? null
                          : () => loadBroadcasts(),
                      icon: isLoadingList
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                      label: const Text(
                        '刷新',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: '關閉',
                      visualDensity: VisualDensity.compact,
                      onPressed: isSending
                          ? null
                          : () => Navigator.pop(dialogContext),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _kGlassSurfaceBg.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.09),
                    ),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: titleController,
                              onChanged: (_) => setDialogState(() {}),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                              cursorColor: accentAmber,
                              decoration: _frostedInputDecoration(
                                hintText: '輸入公告標題...',
                                accentColor: accentAmber,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                prefixIcon: const Icon(
                                  Icons.title_rounded,
                                  size: 17,
                                  color: accentAmber,
                                ),
                              ),
                            ),
                          ),
                          if (hasDraft) ...[
                            const SizedBox(width: 8),
                            SizedBox(
                              height: 36,
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white70,
                                  side: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.18),
                                  ),
                                  backgroundColor: _kGlassInputBg,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  minimumSize: Size.zero,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                                onPressed: isSending
                                    ? null
                                    : () {
                                        titleController.clear();
                                        bodyController.clear();
                                        setDialogState(() {});
                                      },
                                child: const Text(
                                  '清空',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 8),
                          SizedBox(
                            height: 36,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: primaryOrangeBtn,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                minimumSize: Size.zero,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                elevation: 0,
                              ),
                              onPressed: isSending ? null : publishBroadcast,
                              icon: isSending
                                  ? const SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.send_rounded,
                                      size: 14,
                                      color: Colors.white,
                                    ),
                              label: const Text(
                                '發佈推播',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: bodyController,
                        maxLines: 2,
                        onChanged: (_) => setDialogState(() {}),
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: Colors.white,
                        ),
                        cursorColor: accentAmber,
                        decoration: _frostedInputDecoration(
                          hintText: '輸入欲發佈的公告內容（點擊下方歷史紀錄可快速帶入範本）...',
                          accentColor: accentAmber,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        '歷史公告 (${filteredBroadcasts.length})',
                        style: const TextStyle(
                          color: accentAmber,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                      selected: true,
                      selectedColor: accentAmber.withValues(alpha: 0.16),
                      backgroundColor: _kGlassSurfaceBg,
                      showCheckmark: false,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: BorderSide(
                          color: accentAmber.withValues(alpha: 0.55),
                        ),
                      ),
                      onSelected: (_) {},
                    ),
                    const Spacer(),
                    SizedBox(
                      width: 240,
                      child: TextField(
                        controller: searchController,
                        onChanged: (_) => setDialogState(() {}),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white,
                        ),
                        cursorColor: accentAmber,
                        decoration: _frostedInputDecoration(
                          hintText: '搜尋公告標題或內容...',
                          accentColor: accentAmber,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 9,
                            horizontal: 10,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            color: accentAmber,
                            size: 18,
                          ),
                          suffixIcon: searchController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 15,
                                    color: Colors.white54,
                                  ),
                                  onPressed: () {
                                    searchController.clear();
                                    setDialogState(() {});
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: isLoadingList
                      ? const Center(
                          child: CircularProgressIndicator(color: accentAmber),
                        )
                      : filteredBroadcasts.isEmpty
                          ? const Center(
                              child: Text(
                                '目前無符合條件的公告紀錄',
                                style: TextStyle(
                                  color: Colors.white38,
                                  fontSize: 13.5,
                                ),
                              ),
                            )
                          : Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.10),
                                ),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Column(
                                  children: [
                                    Container(
                                      color: _kGlassTableHeaderBg,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: const Row(
                                        children: [
                                          SizedBox(
                                            width: 136,
                                            child: Text(
                                              '發佈時間',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          Expanded(
                                            flex: 3,
                                            child: Text(
                                              '公告標題',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          Expanded(
                                            flex: 6,
                                            child: Text(
                                              '公告內容 (點擊列可帶入上方)',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 68,
                                            child: Text(
                                              '操作',
                                              maxLines: 1,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Divider(
                                      height: 1,
                                      color:
                                          Colors.white.withValues(alpha: 0.08),
                                    ),
                                    Expanded(
                                      child: ListView.separated(
                                        itemCount: filteredBroadcasts.length,
                                        separatorBuilder: (_, _) => Divider(
                                          height: 1,
                                          color: Colors.white
                                              .withValues(alpha: 0.06),
                                        ),
                                        itemBuilder: (
                                          BuildContext context,
                                          int index,
                                        ) {
                                          final _DiagDeviceMap b =
                                              filteredBroadcasts[index];
                                          final String id =
                                              (b['id'] ?? '').toString();
                                          final String bTitle =
                                              (b['title'] ?? '').toString();
                                          final String bMsg =
                                              (b['message'] ?? '').toString();

                                          final DateTime time = DateTime.parse(
                                            b['created_at'].toString(),
                                          ).toLocal();
                                          final String timeStr =
                                              '${time.year}/${time.month.toString().padLeft(2, '0')}/${time.day.toString().padLeft(2, '0')} '
                                              '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

                                          final bool isDeletingThis =
                                              deletingId == id;

                                          return Material(
                                            color: index.isEven
                                                ? _kGlassRowEvenBg
                                                : _kGlassRowOddBg,
                                            child: InkWell(
                                              hoverColor: Colors.white
                                                  .withValues(alpha: 0.04),
                                              onTap: () {
                                                setDialogState(() {
                                                  titleController.text = bTitle;
                                                  bodyController.text = bMsg;
                                                });
                                              },
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 14,
                                                  vertical: 10,
                                                ),
                                                child: Row(
                                                  children: [
                                                    SizedBox(
                                                      width: 136,
                                                      child: Text(
                                                        timeStr,
                                                        maxLines: 1,
                                                        style: const TextStyle(
                                                          fontFamily: 'Courier',
                                                          fontSize: 12,
                                                          color:
                                                              _kGlassMutedText,
                                                        ),
                                                      ),
                                                    ),
                                                    Expanded(
                                                      flex: 3,
                                                      child: Padding(
                                                        padding:
                                                            const EdgeInsets
                                                                .only(
                                                          right: 12,
                                                        ),
                                                        child: Text(
                                                          bTitle,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            fontSize: 13,
                                                            color: Colors.white,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                    Expanded(
                                                      flex: 6,
                                                      child: Padding(
                                                        padding:
                                                            const EdgeInsets
                                                                .only(
                                                          right: 10,
                                                        ),
                                                        child: Text(
                                                          bMsg,
                                                          maxLines: 2,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                            fontSize: 12.5,
                                                            color: Color(
                                                              0xFFCBD5E1,
                                                            ),
                                                            height: 1.35,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                    SizedBox(
                                                      width: 68,
                                                      child: Center(
                                                        child: OutlinedButton(
                                                          style: OutlinedButton
                                                              .styleFrom(
                                                            foregroundColor:
                                                                const Color(
                                                              0xFFF87171,
                                                            ),
                                                            side: BorderSide(
                                                              color: const Color(
                                                                0xFFF87171,
                                                              ).withValues(
                                                                alpha: 0.45,
                                                              ),
                                                            ),
                                                            backgroundColor:
                                                                const Color(
                                                              0xFFF87171,
                                                            ).withValues(
                                                              alpha: 0.08,
                                                            ),
                                                            padding:
                                                                const EdgeInsets
                                                                    .symmetric(
                                                              horizontal: 10,
                                                              vertical: 5,
                                                            ),
                                                            minimumSize:
                                                                Size.zero,
                                                            tapTargetSize:
                                                                MaterialTapTargetSize
                                                                    .shrinkWrap,
                                                            shape:
                                                                RoundedRectangleBorder(
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                6,
                                                              ),
                                                            ),
                                                          ),
                                                          onPressed:
                                                              isDeletingThis
                                                                  ? null
                                                                  : () =>
                                                                      deleteBroadcast(
                                                                        id,
                                                                        bTitle,
                                                                      ),
                                                          child: isDeletingThis
                                                              ? const SizedBox(
                                                                  width: 12,
                                                                  height: 12,
                                                                  child:
                                                                      CircularProgressIndicator(
                                                                    strokeWidth:
                                                                        2,
                                                                    color: Color(
                                                                      0xFFF87171,
                                                                    ),
                                                                  ),
                                                                )
                                                              : const Text(
                                                                  '刪除',
                                                                  style:
                                                                      TextStyle(
                                                                    fontSize:
                                                                        11.5,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .bold,
                                                                  ),
                                                                ),
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ─────────────────────────────────────────────────────────
  // 4. 設備所有權強制移轉（深色毛玻璃版）
  // ─────────────────────────────────────────────────────────
  void _showForceTransferDialog() {
    if (!_isRoot) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text('權限不足：此功能僅限系統管理員(root)使用'),
            backgroundColor: Colors.redAccent,
          ),
        );
      return;
    }

    TextEditingController? snController;
    final TextEditingController emailController = TextEditingController();
    bool isProcessing = false;
    bool isPreloaded = false;
    List<_DiagDeviceMap> deviceCatalog = [];
    _DiagDeviceMap? selectedMeta;

    const Color accentRed = Color(0xFFF87171);

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> preloadCatalog() async {
            try {
              final dynamic res = await Supabase.instance.client
                  .rpc('get_all_devices_admin');
              if (dialogContext.mounted && res is List) {
                setDialogState(() {
                  deviceCatalog = res
                      .map((dynamic e) => _DiagDeviceMap.from(e as Map))
                      .where(
                        (_DiagDeviceMap m) =>
                            (m['sn'] ?? '').toString().isNotEmpty,
                      )
                      .toList();
                });
              }
            } catch (_) {}
          }

          if (!isPreloaded) {
            isPreloaded = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              preloadCatalog();
            });
          }

          void syncSelectedMeta(String rawSn) {
            final String target = rawSn.trim().toLowerCase();
            _DiagDeviceMap? hit;
            if (target.isNotEmpty) {
              for (final _DiagDeviceMap d in deviceCatalog) {
                if ((d['sn'] ?? '').toString().toLowerCase() == target) {
                  hit = d;
                  break;
                }
              }
            }
            setDialogState(() => selectedMeta = hit);
          }

          Future<void> submitTransfer() async {
            final String targetSn = snController?.text.trim() ?? '';
            final String targetEmail = emailController.text.trim();

            if (targetSn.isEmpty || targetEmail.isEmpty) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('逆變器序號與接收者信箱均不得為空'),
                    backgroundColor: Colors.orange,
                  ),
                );
              return;
            }

            setDialogState(() => isProcessing = true);

            try {
              final _DiagDeviceMap? deviceData = await Supabase.instance.client
                  .from('devices')
                  .select('id')
                  .eq('sn', targetSn)
                  .maybeSingle();

              if (!dialogContext.mounted || !context.mounted) return;

              if (deviceData == null) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    const SnackBar(
                      content: Text('查無此設備序號，請重新確認'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
                setDialogState(() => isProcessing = false);
                return;
              }

              final int deviceId = deviceData['id'] as int;

              final dynamic response = await Supabase.instance.client.rpc(
                'force_transfer_device_ownership',
                params: {
                  'p_device_id': deviceId,
                  'p_target_email': targetEmail,
                },
              );

              if (!dialogContext.mounted || !context.mounted) return;

              if (response['success'] == true) {
                await logUserAction(
                  '強制移轉設備',
                  details: '將設備 (SN: $targetSn) 強制移轉給 $targetEmail',
                );
                if (!dialogContext.mounted || !context.mounted) return;
                Navigator.pop(dialogContext);
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(
                        (response['message'] ?? '設備移轉成功！').toString(),
                      ),
                      backgroundColor: Colors.teal,
                    ),
                  );
              } else {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(
                        (response['message'] ?? '設備移轉失敗').toString(),
                      ),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
                setDialogState(() => isProcessing = false);
              }
            } catch (e) {
              if (dialogContext.mounted && context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text('發生錯誤: $e'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
                setDialogState(() => isProcessing = false);
              }
            }
          }

          return _buildFrostedDarkDialog(
            maxWidth: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.gavel_rounded,
                      color: accentRed,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '設備所有權強制移轉',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '關閉',
                      visualDensity: VisualDensity.compact,
                      onPressed: isProcessing
                          ? null
                          : () => Navigator.pop(dialogContext),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: accentRed.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: accentRed.withValues(alpha: 0.35),
                    ),
                  ),
                  child: const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: accentRed,
                        size: 17,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '此操作將無條件轉移指定設備所有權至新帳號，並自動清除所有歷史分享紀錄。',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFFFCA5A5),
                            height: 1.45,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  '目標逆變器序號 (SN)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _kGlassMutedText,
                  ),
                ),
                const SizedBox(height: 6),
                Autocomplete<String>(
                  optionsBuilder: (TextEditingValue textEditingValue) async {
                    final String q =
                        textEditingValue.text.trim().toLowerCase();
                    if (q.isEmpty) return const Iterable<String>.empty();

                    if (deviceCatalog.isNotEmpty) {
                      return deviceCatalog
                          .where((_DiagDeviceMap d) {
                            final String sn =
                                (d['sn'] ?? '').toString().toLowerCase();
                            final String name =
                                (d['name'] ?? '').toString().toLowerCase();
                            final String owner = (d['owner_email'] ?? '')
                                .toString()
                                .toLowerCase();
                            return sn.contains(q) ||
                                name.contains(q) ||
                                owner.contains(q);
                          })
                          .take(10)
                          .map(
                            (_DiagDeviceMap d) => (d['sn'] ?? '').toString(),
                          );
                    }

                    try {
                      final dynamic res = await Supabase.instance.client
                          .from('devices')
                          .select('sn')
                          .ilike('sn', '%$q%')
                          .limit(10);
                      return (res as List)
                          .map((dynamic e) => e['sn'].toString());
                    } catch (_) {
                      return const Iterable<String>.empty();
                    }
                  },
                  onSelected: (String selection) {
                    syncSelectedMeta(selection);
                  },
                  fieldViewBuilder: (
                    BuildContext context,
                    TextEditingController controller,
                    FocusNode focusNode,
                    VoidCallback onFieldSubmitted,
                  ) {
                    snController = controller;
                    return TextField(
                      controller: controller,
                      focusNode: focusNode,
                      enabled: !isProcessing,
                      onChanged: syncSelectedMeta,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                      cursorColor: accentRed,
                      decoration: _frostedInputDecoration(
                        hintText: '輸入序號、名稱或原擁有者信箱搜尋...',
                        accentColor: accentRed,
                        prefixIcon: const Icon(
                          Icons.qr_code_rounded,
                          size: 17,
                          color: accentRed,
                        ),
                        suffixIcon:
                            (!isProcessing && controller.text.isNotEmpty)
                                ? IconButton(
                                    icon: const Icon(
                                      Icons.clear_rounded,
                                      size: 15,
                                      color: Colors.white54,
                                    ),
                                    onPressed: () {
                                      controller.clear();
                                      syncSelectedMeta('');
                                    },
                                  )
                                : null,
                      ),
                    );
                  },
                  optionsViewBuilder: (
                    BuildContext context,
                    AutocompleteOnSelected<String> onSelected,
                    Iterable<String> options,
                  ) {
                    return Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 10,
                        color: const Color(0xFF18222F),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxHeight: 220,
                            maxWidth: 436,
                          ),
                          child: ListView.separated(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            itemCount: options.length,
                            separatorBuilder: (_, _) => Divider(
                              height: 1,
                              color: Colors.white.withValues(alpha: 0.08),
                            ),
                            itemBuilder: (BuildContext context, int index) {
                              final String sn = options.elementAt(index);
                              _DiagDeviceMap? meta;
                              for (final _DiagDeviceMap d in deviceCatalog) {
                                if (d['sn'].toString() == sn) {
                                  meta = d;
                                  break;
                                }
                              }
                              return InkWell(
                                hoverColor:
                                    Colors.white.withValues(alpha: 0.06),
                                onTap: () => onSelected(sn),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 9,
                                  ),
                                  child: Row(
                                    children: [
                                      Text(
                                        sn,
                                        style: const TextStyle(
                                          fontFamily: 'Courier',
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12.5,
                                          color: Colors.white,
                                        ),
                                      ),
                                      if (meta != null) ...[
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            '${meta['name'] ?? ''} · ${meta['owner_email'] ?? '--'}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: _kGlassMutedText,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    );
                  },
                ),
                if (selectedMeta != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 2),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.info_outline_rounded,
                          size: 13,
                          color: _kGlassMutedText,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            '目前歸屬：${selectedMeta!['name'] ?? '未命名'}  ·  ${selectedMeta!['owner_email'] ?? '--'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: _kGlassMutedText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 14),
                const Text(
                  '接收者帳號 (新擁有者信箱)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _kGlassMutedText,
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: emailController,
                  enabled: !isProcessing,
                  keyboardType: TextInputType.emailAddress,
                  onChanged: (_) => setDialogState(() {}),
                  onSubmitted: (_) {
                    if (!isProcessing) submitTransfer();
                  },
                  style: const TextStyle(fontSize: 13, color: Colors.white),
                  cursorColor: accentRed,
                  decoration: _frostedInputDecoration(
                    hintText: '輸入新擁有者的註冊電子郵件...',
                    accentColor: accentRed,
                    prefixIcon: const Icon(
                      Icons.person_outline_rounded,
                      size: 18,
                      color: accentRed,
                    ),
                    suffixIcon:
                        (!isProcessing && emailController.text.isNotEmpty)
                            ? IconButton(
                                icon: const Icon(
                                  Icons.clear_rounded,
                                  size: 15,
                                  color: Colors.white54,
                                ),
                                onPressed: () {
                                  emailController.clear();
                                  setDialogState(() {});
                                },
                              )
                            : null,
                  ),
                ),
                const SizedBox(height: 20),
                Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    height: 36,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        elevation: 0,
                      ),
                      onPressed: isProcessing ? null : submitTransfer,
                      icon: isProcessing
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(
                              Icons.gavel_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                      label: const Text(
                        '強制移轉',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ─────────────────────────────────────────────────────────
  // 5. 閒置逾時設定（深色毛玻璃版）
  // ─────────────────────────────────────────────────────────
  void _showIdleTimeoutSettingsDialog() {
    const List<int> presetMinutes = [5, 15, 30, 60, 240, 0];
    final int initialVal =
        WebSessionTimeoutListener.timeoutMinutesNotifier.value;
    final bool isInitialCustom = !presetMinutes.contains(initialVal);

    int selectedOption = isInitialCustom ? -1 : initialVal;
    final TextEditingController customMinutesController = TextEditingController(
      text: isInitialCustom ? initialVal.toString() : '120',
    );

    const Color accentTeal = Color(0xFF2DD4BF);
    const Color accentAmber = Color(0xFFFBBF24);

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Widget buildOptionChip(int value, String label, {IconData? icon}) {
            final bool isSelected = selectedOption == value;
            return ChoiceChip(
              visualDensity: VisualDensity.compact,
              avatar: icon != null
                  ? Icon(
                      icon,
                      size: 15,
                      color: isSelected ? accentTeal : Colors.white54,
                    )
                  : null,
              label: Text(
                label,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.white70,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
              selected: isSelected,
              selectedColor: accentTeal.withValues(alpha: 0.24),
              backgroundColor: _kGlassSurfaceBg,
              showCheckmark: false,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(
                  color: isSelected
                      ? accentTeal.withValues(alpha: 0.75)
                      : Colors.white.withValues(alpha: 0.12),
                ),
              ),
              onSelected: (_) {
                setDialogState(() => selectedOption = value);
              },
            );
          }

          Future<void> saveTimeout() async {
            int targetMinutes = selectedOption;
            if (selectedOption == -1) {
              final int? parsed =
                  int.tryParse(customMinutesController.text.trim());
              if (parsed == null || parsed < 1 || parsed > 1440) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    const SnackBar(
                      content: Text('請輸入 1 至 1440 之間的有效分鐘數'),
                      backgroundColor: Colors.orange,
                    ),
                  );
                return;
              }
              targetMinutes = parsed;
            }

            await WebSessionTimeoutListener.setTimeoutMinutes(targetMinutes);
            final String label =
                WebSessionTimeoutListener.formatTimeoutLabel(targetMinutes);
            await logUserAction('變更閒置逾時設定', details: '設定網頁閒置時間為：$label');

            if (!dialogContext.mounted || !mounted) return;
            Navigator.pop(dialogContext);
            ScaffoldMessenger.of(context)
              ..clearSnackBars()
              ..showSnackBar(
                SnackBar(
                  content: Text('✅ 已將閒置逾時時間設定為：$label'),
                  backgroundColor: Colors.teal,
                ),
              );
          }

          final String currentStatusText =
              WebSessionTimeoutListener.formatTimeoutLabel(initialVal);

          return _buildFrostedDarkDialog(
            maxWidth: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.timer_outlined,
                      color: accentAmber,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '閒置逾時設定',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: _kGlassSurfaceBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      child: Text(
                        '目前：$currentStatusText',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: _kGlassMutedText,
                        ),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '關閉',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(dialogContext),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text(
                  '選擇未操作自動登出等待時間（展場常駐顯示請選「永不逾時」）：',
                  style: TextStyle(fontSize: 12.5, color: _kGlassMutedText),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    buildOptionChip(5, '5 分鐘 (預設)'),
                    buildOptionChip(15, '15 分鐘'),
                    buildOptionChip(30, '30 分鐘'),
                    buildOptionChip(60, '1 小時'),
                    buildOptionChip(240, '4 小時'),
                    buildOptionChip(
                      0,
                      '永不逾時 (展示模式)',
                      icon: Icons.tv_rounded,
                    ),
                    buildOptionChip(
                      -1,
                      '自訂分鐘',
                      icon: Icons.edit_outlined,
                    ),
                  ],
                ),
                if (selectedOption == -1) ...[
                  const SizedBox(height: 14),
                  TextField(
                    controller: customMinutesController,
                    keyboardType: TextInputType.number,
                    onSubmitted: (_) => saveTimeout(),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                    cursorColor: accentTeal,
                    decoration: _frostedInputDecoration(
                      hintText: '輸入 1 ~ 1440 分鐘 (例：120 代表 2 小時)',
                      accentColor: accentTeal,
                      suffixText: '分鐘',
                      prefixIcon: const Icon(
                        Icons.schedule_rounded,
                        size: 17,
                        color: accentTeal,
                      ),
                    ),
                  ),
                ],
                if (selectedOption == 0) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: accentTeal.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: accentTeal.withValues(alpha: 0.35),
                      ),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: accentTeal,
                          size: 16,
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '開啟靜態展示模式後，系統將保持常駐登入，展示結束後請記得手動登出或調回預設時間。',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF99F6E4),
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    height: 36,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal.shade600,
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        elevation: 0,
                      ),
                      onPressed: saveTimeout,
                      icon: const Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                      label: const Text(
                        '儲存設定',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ─────────────────────────────────────────────────────────
  // 6. 匯出系統紀錄（深色毛玻璃版 + 深色日曆選擇器）
  // ─────────────────────────────────────────────────────────
  void _showExportLogsDialog() {
    DateTime startDate = DateTime.now().subtract(const Duration(days: 7));
    DateTime endDate = DateTime.now();
    bool isDownloading = false;
    bool isPreloaded = false;
    TextEditingController? snController;
    DateTime? earliestDataDate;
    List<_DiagDeviceMap> deviceCatalog = [];

    const Color accentPurple = Color(0xFFC084FC);
    const Color accentTeal = Color(0xFF2DD4BF);

    String fmtDate(DateTime d) =>
        '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';

    Future<DateTime?> pickDarkDate({
      required BuildContext ctx,
      required DateTime initialDate,
      required DateTime firstDate,
      required DateTime lastDate,
    }) {
      return showDatePicker(
        context: ctx,
        initialDate: initialDate,
        firstDate: firstDate,
        lastDate: lastDate,
        builder: (BuildContext context, Widget? child) {
          return Theme(
            data: ThemeData.dark().copyWith(
              colorScheme: const ColorScheme.dark(
                primary: accentPurple,
                onPrimary: Colors.black,
                surface: _kGlassDialogBg,
                onSurface: Colors.white,
              ),
              dialogTheme: const DialogThemeData(
                backgroundColor: _kGlassDialogBg,
              ),
            ),
            child: child!,
          );
        },
      );
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> preloadCatalog() async {
            try {
              final SupabaseClient supabase = Supabase.instance.client;
              final dynamic res = _isAdmin
                  ? await supabase.rpc('get_all_devices_admin')
                  : await supabase.rpc('get_accessible_devices');
              if (dialogContext.mounted && res is List) {
                setDialogState(() {
                  deviceCatalog = res
                      .map((dynamic e) => _DiagDeviceMap.from(e as Map))
                      .where(
                        (_DiagDeviceMap m) =>
                            (m['sn'] ?? '').toString().isNotEmpty,
                      )
                      .toList();
                });
              }
            } catch (_) {}
          }

          if (!isPreloaded) {
            isPreloaded = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              preloadCatalog();
            });
          }

          Future<void> queryEarliestDate(String sn) async {
            final String clean = sn.trim();
            if (clean.isEmpty) return;
            try {
              final List<dynamic> earliestRes = await Supabase.instance.client
                  .from('telemetry_test')
                  .select('created_at')
                  .eq('device_id', clean)
                  .order('created_at', ascending: true)
                  .limit(1);

              if (earliestRes.isNotEmpty && dialogContext.mounted) {
                final String rawTime =
                    earliestRes.first['created_at'].toString();
                if (rawTime.length >= 19) {
                  setDialogState(() {
                    earliestDataDate = DateTime.parse(rawTime.substring(0, 19));
                  });
                }
              }
            } catch (_) {}
          }

          Future<void> startExport() async {
            final String targetSn = snController?.text.trim() ?? '';
            if (targetSn.isEmpty) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('請先輸入或選擇逆變器序號'),
                    backgroundColor: Colors.orange,
                  ),
                );
              return;
            }

            setDialogState(() => isDownloading = true);

            try {
              if (!_isAdmin) {
                final dynamic check = await Supabase.instance.client
                    .rpc('get_accessible_devices');
                if (!context.mounted) return;

                final List<String> allowedSns = (check as List)
                    .map((dynamic e) => e['sn'].toString())
                    .toList();
                if (!allowedSns.contains(targetSn)) {
                  ScaffoldMessenger.of(context)
                    ..clearSnackBars()
                    ..showSnackBar(
                      const SnackBar(
                        content: Text('權限不足，您只能匯出擁有的設備紀錄'),
                        backgroundColor: Colors.redAccent,
                      ),
                    );
                  setDialogState(() => isDownloading = false);
                  return;
                }
              }

              final String startIso = DateTime(
                startDate.year,
                startDate.month,
                startDate.day,
                0,
                0,
                0,
              ).toIso8601String();
              final String endIso = DateTime(
                endDate.year,
                endDate.month,
                endDate.day,
                23,
                59,
                59,
              ).toIso8601String();

              Future<List<dynamic>> fetchAllPages(
                String tableName,
                String selectFields,
              ) async {
                final List<dynamic> allData = [];
                int offset = 0;
                const int limitSize = 1000;
                bool hasMore = true;

                while (hasMore) {
                  final List<dynamic> chunk = await Supabase.instance.client
                      .from(tableName)
                      .select(selectFields)
                      .eq('device_id', targetSn)
                      .gte('created_at', startIso)
                      .lte('created_at', endIso)
                      .order('created_at', ascending: true)
                      .range(offset, offset + limitSize - 1);

                  allData.addAll(chunk);
                  if (chunk.length < limitSize) {
                    hasMore = false;
                  } else {
                    offset += limitSize;
                  }
                }
                return allData;
              }

              final List<dynamic> testData = await fetchAllPages(
                'telemetry_test',
                'created_at, battery_voltage, battery_capacity, battery_current, ac_in_v_r, ac_in_v_s, ac_in_freq, ac_out_v_r, ac_out_v_s',
              );

              final List<dynamic> invPsData = await fetchAllPages(
                'telemetry_inv_ps',
                'created_at, solar1_input_power, solar2_input_power, ac_in_total_active_power, ac_out_total_active_power, ac_out_power_percentage',
              );

              final Map<String, _DiagDeviceMap> combined = {};

              void mergeData(List<dynamic> rows) {
                for (final dynamic rawRow in rows) {
                  final _DiagDeviceMap row = _DiagDeviceMap.from(rawRow as Map);
                  final String timeStr = row['created_at'].toString();
                  if (timeStr.length >= 16) {
                    final String key = timeStr.substring(0, 16);
                    combined.putIfAbsent(
                      key,
                      () => {'created_at': timeStr},
                    );
                    combined[key]!.addAll(row);
                  }
                }
              }

              mergeData(testData);
              mergeData(invPsData);

              if (!dialogContext.mounted || !context.mounted) return;

              if (combined.isEmpty) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    const SnackBar(
                      content: Text('該日期區間查無任何運作紀錄'),
                      backgroundColor: Colors.orange,
                    ),
                  );
                setDialogState(() => isDownloading = false);
                return;
              }

              const List<String> headers = [
                '時間',
                '電池電壓(V)',
                '電池容量(%)',
                '電池電流(A)',
                'L1市電電壓(V)',
                'L2市電電壓(V)',
                '市電頻率(Hz)',
                'L1輸出電壓(V)',
                'L2輸出電壓(V)',
                'PV1輸入功率(W)',
                'PV2輸入功率(W)',
                '市電總輸入功率(W)',
                '總輸出功率(W)',
                '負載量(%)',
              ];

              final List<String> csvRows = [headers.join(',')];
              final List<String> sortedKeys = combined.keys.toList()..sort();
              final Map<String, String> lastValues = {};

              for (final String key in sortedKeys) {
                final _DiagDeviceMap row = combined[key]!;

                String getValue(String colName) {
                  if (row[colName] != null &&
                      row[colName].toString().isNotEmpty) {
                    lastValues[colName] = row[colName].toString();
                  }
                  return lastValues[colName] ?? '';
                }

                final String formattedTime = key.replaceAll('T', ' ');
                csvRows.add(
                  [
                    formattedTime,
                    getValue('battery_voltage'),
                    getValue('battery_capacity'),
                    getValue('battery_current'),
                    getValue('ac_in_v_r'),
                    getValue('ac_in_v_s'),
                    getValue('ac_in_freq'),
                    getValue('ac_out_v_r'),
                    getValue('ac_out_v_s'),
                    getValue('solar1_input_power'),
                    getValue('solar2_input_power'),
                    getValue('ac_in_total_active_power'),
                    getValue('ac_out_total_active_power'),
                    getValue('ac_out_power_percentage'),
                  ].join(','),
                );
              }

              final String csvContent = '\uFEFF${csvRows.join('\n')}';
              final List<int> bytes = utf8.encode(csvContent);

              if (kIsWeb) {
                html.AnchorElement(
                  href: html.Url.createObjectUrlFromBlob(html.Blob([bytes])),
                )
                  ..setAttribute('download', 'FTESS_系統紀錄_$targetSn.csv')
                  ..click();
              } else {
                final String base64Str = base64Encode(bytes);
                final Uri url =
                    Uri.parse('data:text/csv;charset=utf-8;base64,$base64Str');
                try {
                  await launchUrl(url, webOnlyWindowName: '_blank');
                } catch (e) {
                  debugPrint('開啟下載失敗: $e');
                }
              }

              await logUserAction(
                '匯出系統紀錄',
                details:
                    '匯出設備 $targetSn (${fmtDate(startDate)} ~ ${fmtDate(endDate)}) CSV 紀錄',
              );

              if (!dialogContext.mounted || !context.mounted) return;
              Navigator.pop(dialogContext);

              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  SnackBar(
                    content: Text('✅ 設備 $targetSn 的運作紀錄已成功下載！'),
                    backgroundColor: Colors.teal,
                    duration: const Duration(seconds: 4),
                  ),
                );
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text('匯出失敗: $e'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } finally {
              if (dialogContext.mounted) {
                setDialogState(() => isDownloading = false);
              }
            }
          }

          Widget buildDateBox({
            required String label,
            required DateTime value,
            required VoidCallback onTap,
          }) {
            return InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: isDownloading ? null : onTap,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: _kGlassInputBg.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.calendar_today_rounded,
                      size: 15,
                      color: accentPurple,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: const TextStyle(
                              fontSize: 11,
                              color: _kGlassMutedText,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            fmtDate(value),
                            style: const TextStyle(
                              fontFamily: 'Courier',
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return _buildFrostedDarkDialog(
            maxWidth: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.history_edu_rounded,
                      color: accentPurple,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '匯出系統紀錄',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: accentTeal.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: accentTeal.withValues(alpha: 0.42),
                        ),
                      ),
                      child: const Text(
                        '.CSV',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: accentTeal,
                        ),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '關閉',
                      visualDensity: VisualDensity.compact,
                      onPressed: isDownloading
                          ? null
                          : () => Navigator.pop(dialogContext),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Text(
                  '逆變器序號 (SN)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _kGlassMutedText,
                  ),
                ),
                const SizedBox(height: 6),
                Autocomplete<String>(
                  optionsBuilder: (TextEditingValue textEditingValue) async {
                    final String q =
                        textEditingValue.text.trim().toLowerCase();
                    if (q.isEmpty) return const Iterable<String>.empty();

                    if (deviceCatalog.isNotEmpty) {
                      return deviceCatalog
                          .where((_DiagDeviceMap d) {
                            final String sn =
                                (d['sn'] ?? '').toString().toLowerCase();
                            final String name =
                                (d['name'] ?? '').toString().toLowerCase();
                            final String owner = (d['owner_email'] ?? '')
                                .toString()
                                .toLowerCase();
                            return sn.contains(q) ||
                                name.contains(q) ||
                                (_isAdmin && owner.contains(q));
                          })
                          .take(10)
                          .map(
                            (_DiagDeviceMap d) => (d['sn'] ?? '').toString(),
                          );
                    }

                    try {
                      if (_isAdmin) {
                        final dynamic res = await Supabase.instance.client
                            .from('devices')
                            .select('sn')
                            .ilike('sn', '%$q%')
                            .limit(10);
                        return (res as List)
                            .map((dynamic e) => e['sn'].toString());
                      } else {
                        final dynamic res = await Supabase.instance.client
                            .rpc('get_accessible_devices');
                        return (res as List)
                            .map((dynamic e) => e['sn'].toString())
                            .where(
                              (String sn) => sn.toLowerCase().contains(q),
                            )
                            .take(10);
                      }
                    } catch (_) {
                      return const Iterable<String>.empty();
                    }
                  },
                  onSelected: (String selection) {
                    queryEarliestDate(selection);
                  },
                  fieldViewBuilder: (
                    BuildContext context,
                    TextEditingController controller,
                    FocusNode focusNode,
                    VoidCallback onFieldSubmitted,
                  ) {
                    snController = controller;
                    return TextField(
                      controller: controller,
                      focusNode: focusNode,
                      enabled: !isDownloading,
                      onChanged: (_) => setDialogState(() {}),
                      onEditingComplete: () {
                        focusNode.unfocus();
                        queryEarliestDate(controller.text);
                      },
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                      cursorColor: accentPurple,
                      decoration: _frostedInputDecoration(
                        hintText: _isAdmin
                            ? '輸入序號、名稱或擁有者信箱搜尋...'
                            : '輸入或選擇逆變器序號...',
                        accentColor: accentPurple,
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          size: 18,
                          color: accentPurple,
                        ),
                        suffixIcon:
                            (!isDownloading && controller.text.isNotEmpty)
                                ? IconButton(
                                    icon: const Icon(
                                      Icons.clear_rounded,
                                      size: 15,
                                      color: Colors.white54,
                                    ),
                                    onPressed: () {
                                      controller.clear();
                                      setDialogState(
                                        () => earliestDataDate = null,
                                      );
                                    },
                                  )
                                : null,
                      ),
                    );
                  },
                  optionsViewBuilder: (
                    BuildContext context,
                    AutocompleteOnSelected<String> onSelected,
                    Iterable<String> options,
                  ) {
                    return Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 10,
                        color: const Color(0xFF18222F),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxHeight: 220,
                            maxWidth: 436,
                          ),
                          child: ListView.separated(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            itemCount: options.length,
                            separatorBuilder: (_, _) => Divider(
                              height: 1,
                              color: Colors.white.withValues(alpha: 0.08),
                            ),
                            itemBuilder: (BuildContext context, int index) {
                              final String sn = options.elementAt(index);
                              _DiagDeviceMap? meta;
                              for (final _DiagDeviceMap d in deviceCatalog) {
                                if (d['sn'].toString() == sn) {
                                  meta = d;
                                  break;
                                }
                              }
                              return InkWell(
                                hoverColor:
                                    Colors.white.withValues(alpha: 0.06),
                                onTap: () => onSelected(sn),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 9,
                                  ),
                                  child: Row(
                                    children: [
                                      Text(
                                        sn,
                                        style: const TextStyle(
                                          fontFamily: 'Courier',
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12.5,
                                          color: Colors.white,
                                        ),
                                      ),
                                      if (meta != null) ...[
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _isAdmin
                                                ? '${meta['name'] ?? ''} · ${meta['owner_email'] ?? ''}'
                                                : (meta['name'] ?? '')
                                                    .toString(),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: _kGlassMutedText,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 14),
                const Text(
                  '匯出日期區間',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _kGlassMutedText,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: buildDateBox(
                        label: '起始日期',
                        value: startDate,
                        onTap: () async {
                          final DateTime firstAllowed =
                              earliestDataDate ?? DateTime(2020);
                          final DateTime safeInitial =
                              startDate.isBefore(firstAllowed)
                                  ? firstAllowed
                                  : startDate;
                          final DateTime? picked = await pickDarkDate(
                            ctx: context,
                            initialDate: safeInitial,
                            firstDate: firstAllowed,
                            lastDate: endDate,
                          );
                          if (picked != null) {
                            setDialogState(() => startDate = picked);
                          }
                        },
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10),
                      child: Icon(
                        Icons.arrow_forward_rounded,
                        color: Colors.white38,
                        size: 16,
                      ),
                    ),
                    Expanded(
                      child: buildDateBox(
                        label: '結束日期',
                        value: endDate,
                        onTap: () async {
                          final DateTime? picked = await pickDarkDate(
                            ctx: context,
                            initialDate: endDate,
                            firstDate: startDate,
                            lastDate: DateTime.now(),
                          );
                          if (picked != null) {
                            setDialogState(() => endDate = picked);
                          }
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    height: 36,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF9333EA),
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        elevation: 0,
                      ),
                      onPressed: isDownloading ? null : startExport,
                      icon: isDownloading
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(
                              Icons.download_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                      label: Text(
                        isDownloading ? '匯出中...' : '下載 CSV',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showRemoteDiagnosticsDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext context) =>
          RemoteDiagnosticsDialog(isAdmin: _isAdmin),
    );
  }

  void _showDtuConnectionStatusDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext context) => const DtuConnectionStatusDialog(),
    );
  }
  // ─────────────────────────────────────────────────────────
  // 6.5 帳號刪除管理 - ROOT 專屬（極簡深色毛玻璃對齊版）
  // ─────────────────────────────────────────────────────────
  void _showRootAccountDeletionDialog() {
    if (!_isRoot) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text('權限不足：此功能僅限系統管理員(root)使用'),
            backgroundColor: Colors.redAccent,
          ),
        );
      return;
    }

    final TextEditingController searchController = TextEditingController();
    final String currentLoginUid =
        Supabase.instance.client.auth.currentUser?.id ?? '';
    final String currentLoginEmail =
        (Supabase.instance.client.auth.currentUser?.email ?? '')
            .trim()
            .toLowerCase();

    bool isLoading = true;
    String? deletingUid;
    String statusFilter = 'all'; // 'all' | 'deletable' | 'has_devices'
    List<_DiagDeviceMap> userList = [];
    bool isInitialized = false;

    const Color accentRed = Color(0xFFF87171);
    const Color accentTeal = Color(0xFF2DD4BF);
    const Color accentAmber = Color(0xFFFBBF24);

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> loadUsers() async {
            setDialogState(() => isLoading = true);
            try {
              final dynamic res = await Supabase.instance.client
                  .rpc('get_all_users_for_root');
              if (dialogContext.mounted && res is List) {
                setDialogState(() {
                  userList = res
                      .map((dynamic e) => _DiagDeviceMap.from(e as Map))
                      .toList();
                  isLoading = false;
                });
              }
            } catch (e) {
              debugPrint('讀取全站帳號清單失敗: $e');
              if (dialogContext.mounted) {
                setDialogState(() => isLoading = false);
              }
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text('讀取帳號清單失敗: $e'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            }
          }

          if (!isInitialized) {
            isInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              loadUsers();
            });
          }

          Future<void> executeDeleteUser(_DiagDeviceMap targetUser) async {
            final String uid = (targetUser['id'] ?? '').toString();
            final String email = (targetUser['email'] ?? '').toString();
            final String nickname =
                (targetUser['nickname'] ?? '').toString().trim();

            if (uid.isEmpty) return;

            final String displayTarget =
                nickname.isNotEmpty ? '$email ($nickname)' : email;

            final bool? confirm = await _showFrostedConfirmDialog(
              context: context,
              icon: Icons.person_remove_rounded,
              accentColor: Colors.redAccent,
              title: '刪除帳號確認',
              content:
                  '確定要永久刪除「$displayTarget」嗎？\n此操作將清除該帳號與關聯個人資料，且無法復原。',
              confirmLabel: '確定刪除',
            );
            if (confirm != true || !dialogContext.mounted) return;

            setDialogState(() => deletingUid = uid);
            try {
              try {
                await Supabase.instance.client.storage
                    .from('avatars')
                    .remove(['$uid.jpg']);
              } catch (storageErr) {
                debugPrint('⚠️ [RootDelete] 略過頭像檔移除: $storageErr');
              }

              final dynamic res = await Supabase.instance.client.rpc(
                'root_delete_user_account',
                params: {'p_target_uid': uid},
              );

              if (!dialogContext.mounted || !context.mounted) return;

              if (res is Map && res['success'] == true) {
                await logUserAction(
                  '刪除使用者帳號',
                  details:
                      '系統管理員(root)已永久刪除帳號 $email (暱稱: ${nickname.isEmpty ? "--" : nickname})',
                );
                await loadUsers();

                if (!context.mounted) return;
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(
                        (res['message'] ?? '✅ 帳號已永久刪除').toString(),
                      ),
                      backgroundColor: Colors.teal,
                    ),
                  );
              } else {
                final String errMsg = (res is Map && res['message'] != null)
                    ? res['message'].toString()
                    : '刪除失敗，請確認權限或關聯狀態';
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(errMsg),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Text('刪除執行異常: $e'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
              }
            } finally {
              if (dialogContext.mounted) {
                setDialogState(() => deletingUid = null);
              }
            }
          }

          final String keyword = searchController.text.trim().toLowerCase();

          final List<_DiagDeviceMap> keywordMatched = userList.where(
            (_DiagDeviceMap u) {
              if (keyword.isEmpty) return true;
              final String email =
                  (u['email'] ?? '').toString().toLowerCase();
              final String nickname =
                  (u['nickname'] ?? '').toString().toLowerCase();
              final String role = (u['role'] ?? '').toString().toLowerCase();
              return email.contains(keyword) ||
                  nickname.contains(keyword) ||
                  role.contains(keyword);
            },
          ).toList();

          bool isUserDeletable(_DiagDeviceMap u) {
            final String uid = (u['id'] ?? '').toString();
            final String email =
                (u['email'] ?? '').toString().trim().toLowerCase();
            final String role = (u['role'] ?? '').toString();
            final int devCount =
                int.tryParse((u['device_count'] ?? '0').toString()) ?? 0;
            final bool isSelf =
                uid == currentLoginUid ||
                (email.isNotEmpty && email == currentLoginEmail);
            return !isSelf && role != '系統管理員(root)' && devCount == 0;
          }

          final int totalCount = keywordMatched.length;
          final int deletableCount =
              keywordMatched.where(isUserDeletable).length;
          final int hasDevicesCount = keywordMatched
              .where(
                (_DiagDeviceMap u) =>
                    (int.tryParse((u['device_count'] ?? '0').toString()) ?? 0) >
                    0,
              )
              .length;

          final List<_DiagDeviceMap> filteredUsers = keywordMatched.where(
            (_DiagDeviceMap u) {
              if (statusFilter == 'deletable') return isUserDeletable(u);
              if (statusFilter == 'has_devices') {
                final int devCount =
                    int.tryParse((u['device_count'] ?? '0').toString()) ?? 0;
                return devCount > 0;
              }
              return true;
            },
          ).toList();

          Widget buildFilterChip({
            required String keyVal,
            required String label,
            required int count,
            required Color activeColor,
          }) {
            final bool selected = statusFilter == keyVal;
            return ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                '$label ($count)',
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white70,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
              selected: selected,
              // 強制使用深色基底與暗色調合，徹底消除 Web M3 預設淺色反白塊
              color: WidgetStateProperty.resolveWith<Color>((states) {
                if (states.contains(WidgetState.selected)) {
                  return Color.alphaBlend(
                    activeColor.withValues(alpha: 0.24),
                    _kGlassSurfaceBg,
                  );
                }
                return _kGlassSurfaceBg;
              }),
              surfaceTintColor: Colors.transparent,
              showCheckmark: false,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(
                  color: selected
                      ? activeColor.withValues(alpha: 0.75)
                      : Colors.white.withValues(alpha: 0.12),
                ),
              ),
              onSelected: (_) => setDialogState(() => statusFilter = keyVal),
            );
          }

          return _buildFrostedDarkDialog(
            maxWidth: 840,
            maxHeight: 560,
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1. 簡潔標題列（與管理員權限、全域公告完全一致）
                Row(
                  children: [
                    const Icon(
                      Icons.person_remove_rounded,
                      color: accentRed,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '帳號刪除管理',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red.shade700,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        elevation: 0,
                      ),
                      onPressed: (isLoading || deletingUid != null)
                          ? null
                          : () => loadUsers(),
                      icon: isLoading
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                      label: const Text(
                        '刷新',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: '關閉',
                      visualDensity: VisualDensity.compact,
                      onPressed: deletingUid != null
                          ? null
                          : () => Navigator.pop(dialogContext),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 2. 篩選晶片與搜尋框
                Row(
                  children: [
                    Wrap(
                      spacing: 6,
                      children: [
                        buildFilterChip(
                          keyVal: 'all',
                          label: '全部',
                          count: totalCount,
                          activeColor: accentRed,
                        ),
                        buildFilterChip(
                          keyVal: 'deletable',
                          label: '可刪除',
                          count: deletableCount,
                          activeColor: accentTeal,
                        ),
                        buildFilterChip(
                          keyVal: 'has_devices',
                          label: '有設備',
                          count: hasDevicesCount,
                          activeColor: accentAmber,
                        ),
                      ],
                    ),
                    const Spacer(),
                    SizedBox(
                      width: 250,
                      child: TextField(
                        controller: searchController,
                        onChanged: (_) => setDialogState(() {}),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white,
                        ),
                        cursorColor: accentRed,
                        decoration: _frostedInputDecoration(
                          hintText: '搜尋帳號信箱或暱稱...',
                          accentColor: accentRed,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 9,
                            horizontal: 10,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            color: accentRed,
                            size: 18,
                          ),
                          suffixIcon: searchController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 15,
                                    color: Colors.white54,
                                  ),
                                  onPressed: () {
                                    searchController.clear();
                                    setDialogState(() {});
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 3. 乾淨低噪訊資料表
                Expanded(
                  child: isLoading
                      ? const Center(
                          child: CircularProgressIndicator(color: accentRed),
                        )
                      : filteredUsers.isEmpty
                          ? const Center(
                              child: Text(
                                '查無符合條件的使用者帳號',
                                style: TextStyle(
                                  color: Colors.white38,
                                  fontSize: 13.5,
                                ),
                              ),
                            )
                          : Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.10),
                                ),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Column(
                                  children: [
                                    Container(
                                      color: _kGlassTableHeaderBg,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: const Row(
                                        children: [
                                          SizedBox(
                                            width: 132,
                                            child: Text(
                                              '權限角色',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          Expanded(
                                            child: Text(
                                              '帳號信箱 / 暱稱',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 84,
                                            child: Text(
                                              '綁定設備',
                                              maxLines: 1,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 106,
                                            child: Text(
                                              '註冊日期',
                                              maxLines: 1,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 96,
                                            child: Text(
                                              '操作',
                                              maxLines: 1,
                                              textAlign: TextAlign.right,
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: _kGlassMutedText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Divider(
                                      height: 1,
                                      color:
                                          Colors.white.withValues(alpha: 0.08),
                                    ),
                                    Expanded(
                                      child: ListView.separated(
                                        itemCount: filteredUsers.length,
                                        separatorBuilder: (_, _) => Divider(
                                          height: 1,
                                          color: Colors.white
                                              .withValues(alpha: 0.06),
                                        ),
                                        itemBuilder: (
                                          BuildContext context,
                                          int index,
                                        ) {
                                          final _DiagDeviceMap u =
                                              filteredUsers[index];
                                          final String uid =
                                              (u['id'] ?? '').toString();
                                          final String email =
                                              (u['email'] ?? '').toString();
                                          final String nickname =
                                              (u['nickname'] ?? '')
                                                  .toString()
                                                  .trim();
                                          final String role =
                                              (u['role'] ?? '一般使用者')
                                                  .toString();
                                          final int devCount = int.tryParse(
                                                (u['device_count'] ?? '0')
                                                    .toString(),
                                              ) ??
                                              0;

                                          String createdStr = '--';
                                          final String rawCreated =
                                              (u['created_at'] ?? '')
                                                  .toString();
                                          if (rawCreated.isNotEmpty) {
                                            try {
                                              final DateTime dt =
                                                  DateTime.parse(rawCreated)
                                                      .toLocal();
                                              createdStr =
                                                  '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}';
                                            } catch (_) {}
                                          }

                                          final bool isSelf =
                                              uid == currentLoginUid ||
                                              (email.isNotEmpty &&
                                                  email.toLowerCase() ==
                                                      currentLoginEmail);
                                          final bool isTargetRoot =
                                              role == '系統管理員(root)';
                                          final bool isTargetAdmin =
                                              isTargetRoot ||
                                              role.contains('系統管理員') ||
                                              role == 'admin';

                                          // 與「管理員權限」完全統一的角色色票
                                          final Color roleColor = isTargetRoot
                                              ? accentRed
                                              : (isTargetAdmin
                                                  ? accentTeal
                                                  : const Color(0xFF94A3B8));

                                          final bool canDeleteThis =
                                              !isSelf &&
                                              !isTargetRoot &&
                                              devCount == 0;
                                          final bool isDeletingThis =
                                              deletingUid == uid;

                                          String blockHint = '--';
                                          if (isSelf) {
                                            blockHint = '--';
                                          } else if (isTargetRoot) {
                                            blockHint = 'root 保護';
                                          } else if (devCount > 0) {
                                            blockHint = '需先移轉';
                                          }

                                          return Container(
                                            color: index.isEven
                                                ? _kGlassRowEvenBg
                                                : _kGlassRowOddBg,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 10,
                                            ),
                                            child: Row(
                                              children: [
                                                SizedBox(
                                                  width: 132,
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    child: Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 8,
                                                        vertical: 3.5,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: roleColor
                                                            .withValues(
                                                              alpha: 0.14,
                                                            ),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(6),
                                                        border: Border.all(
                                                          color: roleColor
                                                              .withValues(
                                                                alpha: 0.40,
                                                              ),
                                                        ),
                                                      ),
                                                      child: Text(
                                                        role,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 11.5,
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          color: roleColor,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                Expanded(
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: 10,
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Row(
                                                          children: [
                                                            Flexible(
                                                              child:
                                                                  SelectableText(
                                                                email,
                                                                maxLines: 1,
                                                                style:
                                                                    const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  fontSize: 13,
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                              ),
                                                            ),
                                                            if (isSelf) ...[
                                                              const SizedBox(
                                                                width: 6,
                                                              ),
                                                              const Text(
                                                                '(本人)',
                                                                style:
                                                                    TextStyle(
                                                                  fontSize:
                                                                      11.5,
                                                                  color: Colors
                                                                      .white54,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                ),
                                                              ),
                                                            ],
                                                          ],
                                                        ),
                                                        if (nickname
                                                            .isNotEmpty) ...[
                                                          const SizedBox(
                                                            height: 2,
                                                          ),
                                                          Text(
                                                            nickname,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style:
                                                                const TextStyle(
                                                              fontSize: 11.5,
                                                              color:
                                                                  _kGlassMutedText,
                                                            ),
                                                          ),
                                                        ],
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                SizedBox(
                                                  width: 84,
                                                  child: Text(
                                                    '$devCount 台',
                                                    textAlign: TextAlign.center,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight: devCount > 0
                                                          ? FontWeight.bold
                                                          : FontWeight.w500,
                                                      color: devCount > 0
                                                          ? accentAmber
                                                          : _kGlassMutedText,
                                                    ),
                                                  ),
                                                ),
                                                SizedBox(
                                                  width: 106,
                                                  child: Text(
                                                    createdStr,
                                                    textAlign: TextAlign.center,
                                                    style: const TextStyle(
                                                      fontFamily: 'Courier',
                                                      fontSize: 12,
                                                      color: _kGlassMutedText,
                                                    ),
                                                  ),
                                                ),
                                                SizedBox(
                                                  width: 96,
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerRight,
                                                    child: canDeleteThis
                                                        ? OutlinedButton(
                                                            style:
                                                                OutlinedButton
                                                                    .styleFrom(
                                                              foregroundColor:
                                                                  accentRed,
                                                              side: BorderSide(
                                                                color: accentRed
                                                                    .withValues(
                                                                  alpha: 0.45,
                                                                ),
                                                              ),
                                                              backgroundColor:
                                                                  accentRed
                                                                      .withValues(
                                                                alpha: 0.08,
                                                              ),
                                                              padding:
                                                                  const EdgeInsets
                                                                      .symmetric(
                                                                horizontal: 10,
                                                                vertical: 5,
                                                              ),
                                                              minimumSize:
                                                                  Size.zero,
                                                              tapTargetSize:
                                                                  MaterialTapTargetSize
                                                                      .shrinkWrap,
                                                              shape:
                                                                  RoundedRectangleBorder(
                                                                borderRadius:
                                                                    BorderRadius
                                                                        .circular(
                                                                  6,
                                                                ),
                                                              ),
                                                            ),
                                                            onPressed:
                                                                (deletingUid !=
                                                                        null)
                                                                    ? null
                                                                    : () =>
                                                                        executeDeleteUser(
                                                                          u,
                                                                        ),
                                                            child:
                                                                isDeletingThis
                                                                    ? const SizedBox(
                                                                        width:
                                                                            12,
                                                                        height:
                                                                            12,
                                                                        child:
                                                                            CircularProgressIndicator(
                                                                          strokeWidth:
                                                                              2,
                                                                          color:
                                                                              accentRed,
                                                                        ),
                                                                      )
                                                                    : const Text(
                                                                        '刪除',
                                                                        style:
                                                                            TextStyle(
                                                                          fontSize:
                                                                              11.5,
                                                                          fontWeight:
                                                                              FontWeight.bold,
                                                                        ),
                                                                      ),
                                                          )
                                                        : Padding(
                                                            padding:
                                                                const EdgeInsets
                                                                    .only(
                                                              right: 4,
                                                            ),
                                                            child: Text(
                                                              blockHint,
                                                              style:
                                                                  const TextStyle(
                                                                fontSize: 11.5,
                                                                color: Colors
                                                                    .white30,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                              ),
                                                            ),
                                                          ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// 🎯 單層 typedef 別名，徹底避免複製貼上時雙層角括號遺失
typedef _DiagDeviceMap = Map<String, dynamic>;
typedef _DiagDeviceList = List<_DiagDeviceMap>;
typedef _DiagQuickCmd = Map<String, Object>;
typedef _DiagMqttMsg = MqttReceivedMessage<MqttMessage?>;
typedef _DiagMqttMsgList = List<_DiagMqttMsg>;
typedef _DiagMqttSub = StreamSubscription<_DiagMqttMsgList>;
typedef _DiagAuthSub = StreamSubscription<AuthState>;

// ─────────────────────────────────────────────────────────
// 7. 遠端偵錯（深色毛玻璃版）
// ─────────────────────────────────────────────────────────
class RemoteDiagnosticsDialog extends StatefulWidget {
  final bool isAdmin;
  const RemoteDiagnosticsDialog({super.key, required this.isAdmin});

  @override
  State<RemoteDiagnosticsDialog> createState() =>
      _RemoteDiagnosticsDialogState();
}

class _RemoteDiagnosticsDialogState extends State<RemoteDiagnosticsDialog> {
  TextEditingController? _snController;
  final TextEditingController _commandController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  String _selectedFormat = 'Plaintext';
  String? _connectedSn;
  String? _lastSessionSn;
  bool _isConnecting = false;
  bool _isConnected = false;
  bool _isSending = false;
  bool _isWaitingReply = false;
  String? _pendingCmdLabel;
  Timer? _replyTimeoutTimer;
  bool _isClosingOnSignOut = false;

  bool _filterRoutine = true;
  DateTime? _lastManualSendTime;

  static const int _kReplyTimeoutSeconds = 6;
  static const Color _kDiagTeal = Color(0xFF2DD4BF);

  _DiagDeviceList _deviceCatalog = [];
  _DiagDeviceMap? _selectedDeviceInfo;
  bool _isLoadingDeviceInfo = false;

  final List<String> _terminalLines = [];
  MqttClient? _mqttClient;
  _DiagMqttSub? _mqttSubscription;
  _DiagAuthSub? _authStateSubscription;

  static const String _lastCmdPrefsKey = 'remote_diag_last_command';
  static const String _lastFmtPrefsKey = 'remote_diag_last_format';

  static const List<_DiagQuickCmd> _quickCommands = [
    {'label': '韌體 VFWT', 'cmd': '^P005VFWT', 'sendImmediately': true},
    {'label': '一般 GS', 'cmd': '^P003GS', 'sendImmediately': true},
    {'label': '功率 PS', 'cmd': '^P003PS', 'sendImmediately': true},
    {'label': '電池 BATS', 'cmd': '^P005BATS', 'sendImmediately': true},
    {'label': '警告 WS', 'cmd': '^P003WS', 'sendImmediately': true},
    {'label': '故障 CFS', 'cmd': '^P004CFS', 'sendImmediately': true},
    {'label': '內部 INGS', 'cmd': '^P005INGS', 'sendImmediately': true},
    {'label': '旗標 FLAG', 'cmd': '^P005FLAG', 'sendImmediately': true},
    {'label': '時間 T', 'cmd': '^P002T', 'sendImmediately': true},
  ];

  @override
  void initState() {
    super.initState();
    _appendToTerminal('[系統] 請輸入或選擇逆變器序號以建立連線...');
    _loadLastCommand();
    _preloadDeviceCatalog();

    _authStateSubscription =
        Supabase.instance.client.auth.onAuthStateChange.listen((AuthState data) {
      if (data.event == AuthChangeEvent.signedOut || data.session == null) {
        _closeOnSessionExpired();
      }
    });
  }

  void _cancelReplyTimeout({bool updateUi = true}) {
    _replyTimeoutTimer?.cancel();
    _replyTimeoutTimer = null;
    _pendingCmdLabel = null;
    if (updateUi && _isWaitingReply && mounted) {
      setState(() => _isWaitingReply = false);
    } else {
      _isWaitingReply = false;
    }
  }

  void _startReplyTimeout(String sentCmd) {
    _replyTimeoutTimer?.cancel();
    _pendingCmdLabel = sentCmd;
    setState(() => _isWaitingReply = true);

    _replyTimeoutTimer = Timer(
      const Duration(seconds: _kReplyTimeoutSeconds),
      () {
        if (!mounted || !_isWaitingReply) return;
        final bool isKnownOffline =
            _selectedDeviceInfo != null &&
            _selectedDeviceInfo!['is_online'] != true;
        final String hint = isKnownOffline
            ? '該設備目前為「離線」狀態，現場 DTU 未連上雲端'
            : '請確認現場 DTU 網路或逆變器 RS232 排線是否正常';

        setState(() {
          _isWaitingReply = false;
          _pendingCmdLabel = null;
        });
        _appendToTerminal(
          '[逾時] ⏱ 超過 $_kReplyTimeoutSeconds 秒未收到「$sentCmd」回應（$hint）',
        );
      },
    );
  }

  void _closeOnSessionExpired() {
    if (_isClosingOnSignOut || !mounted) return;
    _isClosingOnSignOut = true;
    _cancelReplyTimeout(updateUi: false);
    _safeDisconnectMqtt(logMessage: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final NavigatorState rootNav = Navigator.of(context, rootNavigator: true);
      if (rootNav.canPop()) {
        rootNav.pop();
      }
    });
  }

  Future<void> _preloadDeviceCatalog() async {
    try {
      final SupabaseClient supabase = Supabase.instance.client;
      final dynamic res = widget.isAdmin
          ? await supabase.rpc('get_all_devices_admin')
          : await supabase.rpc('get_accessible_devices');

      if (!mounted || res is! List) return;
      final String currentEmail = supabase.auth.currentUser?.email ?? '--';

      final _DiagDeviceList list = res
          .map((dynamic raw) {
            final _DiagDeviceMap m = _DiagDeviceMap.from(raw as Map);
            return {
              'sn': (m['sn'] ?? '').toString(),
              'name': (m['name'] ?? '未命名設備').toString(),
              'owner_email':
                  (m['owner_email'] ?? m['user_email'] ?? currentEmail)
                      .toString(),
              'is_online': m['is_online'] == true,
            };
          })
          .where((_DiagDeviceMap m) => (m['sn'] as String).isNotEmpty)
          .toList();

      setState(() {
        _deviceCatalog = list;
      });
    } catch (e) {
      debugPrint('預載遠端偵錯設備清單失敗: $e');
    }
  }

  Future<_DiagDeviceMap?> _resolveDeviceInfo(String sn) async {
    final String target = sn.trim();
    if (target.isEmpty) {
      if (_selectedDeviceInfo != null && mounted) {
        setState(() => _selectedDeviceInfo = null);
      }
      return null;
    }

    for (final _DiagDeviceMap item in _deviceCatalog) {
      if ((item['sn'] as String).toLowerCase() == target.toLowerCase()) {
        if (mounted) setState(() => _selectedDeviceInfo = item);
        return item;
      }
    }

    if (mounted) setState(() => _isLoadingDeviceInfo = true);
    try {
      final SupabaseClient supabase = Supabase.instance.client;
      final _DiagDeviceMap? dev = await supabase
          .from('devices')
          .select('sn, name, user_id, is_online')
          .eq('sn', target)
          .maybeSingle();

      if (!mounted) return null;
      if (dev == null) {
        setState(() {
          _selectedDeviceInfo = null;
          _isLoadingDeviceInfo = false;
        });
        return null;
      }

      String ownerEmail = '--';
      final String uid = (dev['user_id'] ?? '').toString();
      if (uid.isNotEmpty) {
        try {
          final _DiagDeviceMap? prof = await supabase
              .from('profiles')
              .select('email')
              .eq('id', uid)
              .maybeSingle();
          ownerEmail = (prof?['email'] ?? '--').toString();
        } catch (_) {}
      }

      final _DiagDeviceMap resolved = {
        'sn': (dev['sn'] ?? target).toString(),
        'name': (dev['name'] ?? '未命名設備').toString(),
        'owner_email': ownerEmail,
        'is_online': dev['is_online'] == true,
      };

      if (mounted) {
        setState(() {
          _selectedDeviceInfo = resolved;
          _isLoadingDeviceInfo = false;
        });
      }
      return resolved;
    } catch (_) {
      if (mounted) setState(() => _isLoadingDeviceInfo = false);
      return null;
    }
  }

  Future<void> _loadLastCommand() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? savedCmd = prefs.getString(_lastCmdPrefsKey);
      final String? savedFmt = prefs.getString(_lastFmtPrefsKey);
      if (!mounted) return;
      setState(() {
        if (savedFmt != null &&
            (savedFmt == 'Plaintext' || savedFmt == 'Hex')) {
          _selectedFormat = savedFmt;
        }
        if (savedCmd != null && savedCmd.isNotEmpty) {
          _commandController.text = savedCmd;
        }
      });
    } catch (e) {
      debugPrint('讀取歷史偵錯指令失敗: $e');
    }
  }

  void _safeDisconnectMqtt({bool logMessage = false}) {
    _cancelReplyTimeout(updateUi: false);
    _mqttSubscription?.cancel();
    _mqttSubscription = null;

    final MqttClient? oldClient = _mqttClient;
    _mqttClient = null;
    if (mounted) {
      setState(() {
        _isConnected = false;
        _isConnecting = false;
        _isWaitingReply = false;
      });
    } else {
      _isConnected = false;
      _isConnecting = false;
    }

    try {
      oldClient?.onDisconnected = null;
      oldClient?.disconnect();
    } catch (_) {}

    if (logMessage && mounted) {
      _appendToTerminal('[系統] 🛑 已中斷連線');
    }
  }

  @override
  void dispose() {
    _replyTimeoutTimer?.cancel();
    _authStateSubscription?.cancel();
    _mqttSubscription?.cancel();
    _commandController.dispose();
    _scrollController.dispose();
    try {
      _mqttClient?.onDisconnected = null;
      _mqttClient?.disconnect();
    } catch (_) {}
    super.dispose();
  }

  void _appendToTerminal(String message) {
    if (!mounted) return;
    final DateTime now = DateTime.now();
    final String timestamp =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    setState(() {
      _terminalLines.add('$timestamp  $message');
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _connectToMqtt(String rawSn) async {
    final String targetSn = rawSn.trim();
    if (targetSn.isEmpty) {
      _appendToTerminal('[系統] ⚠️ 請先輸入逆變器序號');
      return;
    }

    _safeDisconnectMqtt(logMessage: false);

    if (_lastSessionSn != null && _lastSessionSn != targetSn && mounted) {
      setState(() => _terminalLines.clear());
    }
    _lastSessionSn = targetSn;

    final _DiagDeviceMap? devInfo = await _resolveDeviceInfo(targetSn);

    if (!widget.isAdmin) {
      try {
        final dynamic check =
            await Supabase.instance.client.rpc('get_accessible_devices');
        final List<String> allowedSns =
            (check as List).map((dynamic e) => e['sn'].toString()).toList();
        if (!allowedSns.contains(targetSn)) {
          _appendToTerminal('[系統] ❌ 權限不足，無法連線至非您擁有的設備');
          return;
        }
      } catch (e) {
        _appendToTerminal('[系統] ❌ 權限驗證失敗');
        return;
      }
    }

    setState(() {
      _isConnecting = true;
      _connectedSn = targetSn;
    });

    _appendToTerminal('[系統] 正在建立「$targetSn」連線...');

    final String clientId =
        'flutter_admin_${DateTime.now().millisecondsSinceEpoch}';
    final MqttClient client = getMqttClient(clientId);
    client.logging(on: false);
    client.keepAlivePeriod = 60;

    client.onDisconnected = () {
      if (!mounted || _isClosingOnSignOut) return;
      _cancelReplyTimeout(updateUi: false);
      if (_isConnected) {
        setState(() {
          _isConnected = false;
          _isConnecting = false;
          _isWaitingReply = false;
        });
        _appendToTerminal('[系統] ⚠️ MQTT Broker 連線已中斷');
      }
    };

    client.connectionMessage = MqttConnectMessage()
        .authenticateAs('FTESS', '84268760')
        .withClientIdentifier(clientId)
        .startClean();

    _mqttClient = client;

    try {
      await client.connect();
      if (!mounted || _isClosingOnSignOut) {
        client.disconnect();
        return;
      }

      if (client.connectionStatus?.state == MqttConnectionState.connected) {
        final String topic = 'inverter/telemetry/$targetSn';
        client.subscribe(topic, MqttQos.atMostOnce);

        setState(() {
          _isConnected = true;
          _isConnecting = false;
        });
        _appendToTerminal('[系統] ✅ 已訂閱「$targetSn」回傳通道');

        if (devInfo != null && devInfo['is_online'] != true) {
          _appendToTerminal(
            '[提示] ⚠️ 該設備目前狀態為「離線」，若現場未通電連網，發送指令將於 $_kReplyTimeoutSeconds 秒後逾時',
          );
        }

        _mqttSubscription =
            client.updates?.listen((_DiagMqttMsgList? messages) {
          if (!mounted || messages == null || messages.isEmpty) return;
          final MqttPublishMessage recMess =
              messages[0].payload as MqttPublishMessage;
          final String payloadString =
              String.fromCharCodes(recMess.payload.message);

          final bool isRoutine = payloadString.startsWith('^D107') ||
              payloadString.startsWith('^D050') ||
              payloadString.startsWith('^D119') ||
              payloadString.startsWith('^D092') ||
              payloadString.startsWith('^D102') ||
              payloadString.startsWith('^D008') ||
              payloadString.startsWith('^D037');

          bool isInGracePeriod = _isWaitingReply;
          if (!isInGracePeriod && _lastManualSendTime != null) {
            final Duration diff =
                DateTime.now().difference(_lastManualSendTime!);
            if (diff.inMilliseconds < 3500) {
              isInGracePeriod = true;
            }
          }

          if (_filterRoutine && isRoutine && !isInGracePeriod) {
            return;
          }

          final bool wasWaiting = _isWaitingReply;
          if (wasWaiting) {
            _cancelReplyTimeout(updateUi: true);
          }

          if (_selectedDeviceInfo != null &&
              _selectedDeviceInfo!['is_online'] != true) {
            setState(() {
              _selectedDeviceInfo = {
                ..._selectedDeviceInfo!,
                'is_online': true,
              };
            });
          }

          final String prefix =
              (!wasWaiting && isRoutine && !isInGracePeriod) ? '[輪詢]' : '[回覆]';
          _appendToTerminal('$prefix $payloadString');
        });
      } else {
        _safeDisconnectMqtt(logMessage: false);
        _appendToTerminal('[系統] ❌ Broker 拒絕連線');
      }
    } catch (e) {
      _safeDisconnectMqtt(logMessage: false);
      _appendToTerminal('[系統] ❌ 連線失敗: $e');
    }
  }

  Future<void> _sendCommand() async {
    if (!_isConnected || _connectedSn == null || _mqttClient == null) {
      _appendToTerminal('[系統] ⚠️ 請先連線至逆變器後再發送指令');
      return;
    }
    if (_isSending || _isWaitingReply) return;

    final String cmd = _commandController.text.trim();
    if (cmd.isEmpty) return;

    final MqttClientPayloadBuilder builder = MqttClientPayloadBuilder();

    if (_selectedFormat == 'Hex') {
      try {
        final String cleanHex = cmd.replaceAll(RegExp(r'\s+'), '');
        if (cleanHex.length % 2 != 0) throw Exception('Hex 長度需為偶數');

        final List<int> bytes = [];
        for (int i = 0; i < cleanHex.length; i += 2) {
          bytes.add(int.parse(cleanHex.substring(i, i + 2), radix: 16));
        }
        builder.addString(String.fromCharCodes(bytes));
      } catch (e) {
        _appendToTerminal('[系統] ❌ Hex 格式錯誤，請確認為有效十六進位字元');
        return;
      }
    } else {
      String parsedCmd = cmd.replaceAll('<cr>', '\r').replaceAll('\\r', '\r');
      if (!parsedCmd.endsWith('\r')) {
        parsedCmd += '\r';
      }
      final List<int> bytes = utf8.encode(parsedCmd);
      builder.addString(String.fromCharCodes(bytes));
    }

    _appendToTerminal('[發送] $cmd');
    setState(() {
      _isSending = true;
      _lastManualSendTime = DateTime.now();
    });

    try {
      final String commandTopic = 'inverter/command/$_connectedSn';
      _mqttClient!.publishMessage(
        commandTopic,
        MqttQos.atMostOnce,
        builder.payload!,
      );

      _startReplyTimeout(cmd);

      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastCmdPrefsKey, cmd);
      await prefs.setString(_lastFmtPrefsKey, _selectedFormat);
    } catch (e) {
      _cancelReplyTimeout(updateUi: true);
      _appendToTerminal('[系統] ❌ 發送失敗: $e');
    } finally {
      if (mounted) {
        setState(() => _isSending = false);
      }
    }
  }

  void _onTapQuickCommand(String cmd, {bool sendImmediately = true}) {
    setState(() {
      _selectedFormat = 'Plaintext';
      _commandController.text = cmd;
      _commandController.selection = TextSelection.fromPosition(
        TextPosition(offset: cmd.length),
      );
    });

    if (_isConnected && !_isSending && !_isWaitingReply && sendImmediately) {
      _sendCommand();
    }
  }

  Widget _buildDeviceMetaStrip() {
    if (_isLoadingDeviceInfo) {
      return const Padding(
        padding: EdgeInsets.only(top: 6, left: 4),
        child: Row(
          children: [
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.6,
                color: _kDiagTeal,
              ),
            ),
            SizedBox(width: 6),
            Text(
              '查詢設備資訊中...',
              style: TextStyle(fontSize: 11.5, color: _kGlassMutedText),
            ),
          ],
        ),
      );
    }

    final _DiagDeviceMap? info = _selectedDeviceInfo;
    if (info == null) return const SizedBox.shrink();

    final String devName = (info['name'] ?? '未命名設備').toString();
    final String ownerEmail = (info['owner_email'] ?? '--').toString();
    final bool dbOnline = info['is_online'] == true;

    return Padding(
      padding: const EdgeInsets.only(top: 7, left: 4, right: 4),
      child: Row(
        children: [
          Tooltip(
            message: dbOnline ? '設備在線' : '設備目前離線',
            child: Container(
              width: 7.5,
              height: 7.5,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: dbOnline ? _kDiagTeal : const Color(0xFFFBBF24),
              ),
            ),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: SelectableText(
              devName,
              maxLines: 1,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              '·',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Colors.white38,
              ),
            ),
          ),
          const Icon(
            Icons.person_outline_rounded,
            size: 13.5,
            color: _kGlassMutedText,
          ),
          const SizedBox(width: 3),
          Flexible(
            child: SelectableText(
              ownerEmail,
              maxLines: 1,
              style: const TextStyle(
                fontSize: 12,
                color: _kGlassMutedText,
              ),
            ),
          ),
          if (!dbOnline) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xFFFBBF24).withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: const Color(0xFFFBBF24).withValues(alpha: 0.40),
                ),
              ),
              child: const Text(
                '離線',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFFBBF24),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isBusyWaiting = _isSending || _isWaitingReply;

    return _buildFrostedDarkDialog(
      maxWidth: 680,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.terminal_rounded,
                color: _kDiagTeal,
                size: 22,
              ),
              const SizedBox(width: 8),
              const Text(
                '遠端偵錯',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 17,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: _isWaitingReply
                      ? const Color(0xFFFBBF24).withValues(alpha: 0.16)
                      : (_isConnected
                          ? _kDiagTeal.withValues(alpha: 0.14)
                          : _kGlassSurfaceBg),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: _isWaitingReply
                        ? const Color(0xFFFBBF24).withValues(alpha: 0.50)
                        : (_isConnected
                            ? _kDiagTeal.withValues(alpha: 0.45)
                            : Colors.white.withValues(alpha: 0.14)),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_isWaitingReply)
                      const Padding(
                        padding: EdgeInsets.only(right: 5),
                        child: SizedBox(
                          width: 10,
                          height: 10,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: Color(0xFFFBBF24),
                          ),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: Container(
                          width: 6.5,
                          height: 6.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _isConnected ? _kDiagTeal : Colors.white38,
                          ),
                        ),
                      ),
                    Text(
                      _isWaitingReply
                          ? '等待設備回應 (${_pendingCmdLabel ?? ""})...'
                          : (_isConnected
                              ? '監聽中 $_connectedSn'
                              : (_isConnecting ? '連線中...' : '未連線')),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: _isWaitingReply
                            ? const Color(0xFFFBBF24)
                            : (_isConnected ? _kDiagTeal : _kGlassMutedText),
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '關閉',
                visualDensity: VisualDensity.compact,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(
                  Icons.close_rounded,
                  color: Colors.white54,
                  size: 20,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Autocomplete<String>(
                  optionsBuilder: (TextEditingValue textEditingValue) async {
                    final String q =
                        textEditingValue.text.trim().toLowerCase();
                    if (q.isEmpty) return const Iterable<String>.empty();

                    if (_deviceCatalog.isNotEmpty) {
                      return _deviceCatalog
                          .where((_DiagDeviceMap d) {
                            final String sn =
                                (d['sn'] as String).toLowerCase();
                            final String name =
                                (d['name'] as String).toLowerCase();
                            final String owner =
                                (d['owner_email'] as String).toLowerCase();
                            return sn.contains(q) ||
                                name.contains(q) ||
                                owner.contains(q);
                          })
                          .take(10)
                          .map((_DiagDeviceMap d) => d['sn'] as String);
                    }

                    try {
                      if (widget.isAdmin) {
                        final dynamic res = await Supabase.instance.client
                            .from('devices')
                            .select('sn')
                            .ilike('sn', '%$q%')
                            .limit(10);
                        return (res as List)
                            .map((dynamic e) => e['sn'].toString());
                      } else {
                        final dynamic res = await Supabase.instance.client
                            .rpc('get_accessible_devices');
                        return (res as List)
                            .map((dynamic e) => e['sn'].toString())
                            .where(
                              (String sn) => sn.toLowerCase().contains(q),
                            )
                            .take(10);
                      }
                    } catch (_) {
                      return const Iterable<String>.empty();
                    }
                  },
                  onSelected: (String selection) {
                    _connectToMqtt(selection);
                  },
                  fieldViewBuilder: (
                    BuildContext context,
                    TextEditingController controller,
                    FocusNode focusNode,
                    VoidCallback onFieldSubmitted,
                  ) {
                    _snController = controller;
                    return TextField(
                      controller: controller,
                      focusNode: focusNode,
                      enabled: !_isConnected && !_isConnecting,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                      cursorColor: _kDiagTeal,
                      onChanged: (String val) {
                        if (val.trim().isEmpty && _selectedDeviceInfo != null) {
                          setState(() => _selectedDeviceInfo = null);
                        } else {
                          for (final _DiagDeviceMap item in _deviceCatalog) {
                            if ((item['sn'] as String).toLowerCase() ==
                                val.trim().toLowerCase()) {
                              setState(() => _selectedDeviceInfo = item);
                              break;
                            }
                          }
                        }
                      },
                      decoration: _frostedInputDecoration(
                        hintText: '輸入逆變器序號 (亦可用名稱或擁有者信箱搜尋)...',
                        accentColor: _kDiagTeal,
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          size: 18,
                          color: _kDiagTeal,
                        ),
                        suffixIcon: (!_isConnected &&
                                !_isConnecting &&
                                controller.text.isNotEmpty)
                            ? IconButton(
                                tooltip: '清除序號',
                                icon: const Icon(
                                  Icons.clear_rounded,
                                  size: 15,
                                  color: Colors.white54,
                                ),
                                onPressed: () {
                                  controller.clear();
                                  setState(() => _selectedDeviceInfo = null);
                                },
                              )
                            : null,
                      ),
                      onSubmitted: (String val) => _connectToMqtt(val),
                    );
                  },
                  optionsViewBuilder: (
                    BuildContext context,
                    AutocompleteOnSelected<String> onSelected,
                    Iterable<String> options,
                  ) {
                    return Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 10,
                        color: const Color(0xFF18222F),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxHeight: 240,
                            maxWidth: 530,
                          ),
                          child: ListView.separated(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            itemCount: options.length,
                            separatorBuilder: (_, _) => Divider(
                              height: 1,
                              color: Colors.white.withValues(alpha: 0.08),
                            ),
                            itemBuilder: (BuildContext context, int index) {
                              final String sn = options.elementAt(index);
                              _DiagDeviceMap? meta;
                              for (final _DiagDeviceMap d in _deviceCatalog) {
                                if (d['sn'] == sn) {
                                  meta = d;
                                  break;
                                }
                              }
                              final bool online =
                                  meta != null && meta['is_online'] == true;

                              return InkWell(
                                hoverColor:
                                    Colors.white.withValues(alpha: 0.06),
                                onTap: () => onSelected(sn),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 9,
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 7,
                                        height: 7,
                                        margin: const EdgeInsets.only(right: 8),
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: online
                                              ? _kDiagTeal
                                              : Colors.white30,
                                        ),
                                      ),
                                      Text(
                                        sn,
                                        style: const TextStyle(
                                          fontFamily: 'Courier',
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                          color: Colors.white,
                                        ),
                                      ),
                                      if (meta != null) ...[
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            '${meta['name']}  ·  ${meta['owner_email']}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: _kGlassMutedText,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 38,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isConnected
                        ? Colors.redAccent
                        : Colors.teal.shade600,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    elevation: 0,
                  ),
                  onPressed: _isConnecting
                      ? null
                      : () {
                          if (_isConnected) {
                            _safeDisconnectMqtt(logMessage: true);
                          } else {
                            _connectToMqtt(
                              _snController?.text.trim() ?? '',
                            );
                          }
                        },
                  icon: _isConnecting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : Icon(
                          _isConnected
                              ? Icons.link_off_rounded
                              : Icons.link_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                  label: Text(
                    _isConnected ? '斷開' : '連線',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ),
          _buildDeviceMetaStrip(),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _commandController,
                  enabled: _isConnected && !isBusyWaiting,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(
                    fontSize: 13,
                    fontFamily: 'Courier',
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                  cursorColor: _kDiagTeal,
                  decoration: _frostedInputDecoration(
                    hintText: _selectedFormat == 'Hex'
                        ? '輸入 Hex 指令 (例: 5E 50 30 30 33 47 53 0D)'
                        : '輸入指令 (例: ^P003GS)',
                    accentColor: _kDiagTeal,
                    suffixIcon: _commandController.text.isNotEmpty
                        ? IconButton(
                            tooltip: '清空指令',
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 15,
                              color: Colors.white54,
                            ),
                            onPressed: (!_isConnected || isBusyWaiting)
                                ? null
                                : () {
                                    _commandController.clear();
                                    setState(() {});
                                  },
                          )
                        : null,
                  ),
                  onSubmitted: (_) => _sendCommand(),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 96,
                child: DropdownButtonFormField<String>(
                  key: ValueKey(_selectedFormat),
                  initialValue: _selectedFormat,
                  dropdownColor: const Color(0xFF18222F),
                  style: const TextStyle(color: Colors.white, fontSize: 12.5),
                  iconEnabledColor: Colors.white70,
                  decoration: _frostedInputDecoration(
                    hintText: '',
                    accentColor: _kDiagTeal,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'Plaintext',
                      child: Text(
                        'ASCII',
                        style: TextStyle(fontSize: 12.5, color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'Hex',
                      child: Text(
                        'HEX',
                        style: TextStyle(fontSize: 12.5, color: Colors.white),
                      ),
                    ),
                  ],
                  onChanged: isBusyWaiting
                      ? null
                      : (String? val) {
                          if (val != null) {
                            setState(() => _selectedFormat = val);
                          }
                        },
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 38,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.teal.shade600,
                    disabledBackgroundColor: Colors.white10,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    elevation: 0,
                  ),
                  onPressed:
                      (isBusyWaiting || !_isConnected) ? null : _sendCommand,
                  icon: isBusyWaiting
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : const Icon(
                          Icons.send_rounded,
                          size: 15,
                          color: Colors.white,
                        ),
                  label: Text(
                    _isWaitingReply ? '等待中' : '發送',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _quickCommands.map((_DiagQuickCmd item) {
              final String label = item['label'] as String;
              final String cmd = item['cmd'] as String;
              final bool autoSend = (item['sendImmediately'] as bool?) ?? true;
              final bool active = _isConnected && !isBusyWaiting;

              return Tooltip(
                message: _isConnected ? '點擊發送 $cmd' : '點擊帶入 $cmd',
                child: ActionChip(
                  label: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: active ? _kDiagTeal : Colors.white54,
                    ),
                  ),
                  backgroundColor: active
                      ? _kDiagTeal.withValues(alpha: 0.12)
                      : _kGlassSurfaceBg,
                  side: BorderSide(
                    color: active
                        ? _kDiagTeal.withValues(alpha: 0.40)
                        : Colors.white.withValues(alpha: 0.12),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 0,
                  ),
                  visualDensity:
                      const VisualDensity(horizontal: -2, vertical: -3),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                  onPressed: isBusyWaiting
                      ? null
                      : () => _onTapQuickCommand(
                            cmd,
                            sendImmediately: autoSend,
                          ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text(
                '通訊紀錄',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: _kGlassMutedText,
                ),
              ),
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () => setState(() => _filterRoutine = !_filterRoutine),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 18,
                        width: 18,
                        child: Checkbox(
                          value: _filterRoutine,
                          activeColor: Colors.teal,
                          side: const BorderSide(color: Colors.white38),
                          visualDensity: VisualDensity.compact,
                          onChanged: (bool? val) =>
                              setState(() => _filterRoutine = val ?? true),
                        ),
                      ),
                      const SizedBox(width: 5),
                      const Text(
                        '過濾背景輪詢',
                        style: TextStyle(
                          fontSize: 12,
                          color: _kGlassMutedText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: _kGlassMutedText,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  _cancelReplyTimeout(updateUi: true);
                  setState(() => _terminalLines.clear());
                },
                icon: const Icon(Icons.cleaning_services_rounded, size: 13),
                label: const Text('清空', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            height: 270,
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF090D13),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.10),
              ),
            ),
            child: _terminalLines.isEmpty
                ? const Center(
                    child: Text(
                      '尚無通訊輸出',
                      style: TextStyle(color: Colors.white24, fontSize: 12),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    itemCount: _terminalLines.length,
                    itemBuilder: (BuildContext context, int index) {
                      final String line = _terminalLines[index];
                      Color lineColor = const Color(0xFF4ADE80);
                      if (line.contains('[發送]')) {
                        lineColor = const Color(0xFF38BDF8);
                      } else if (line.contains('[逾時]') ||
                          line.contains('[提示]')) {
                        lineColor = const Color(0xFFFBBF24);
                      } else if (line.contains('❌')) {
                        lineColor = const Color(0xFFF87171);
                      } else if (line.contains('[系統]')) {
                        lineColor = Colors.white70;
                      }
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 3.5),
                        child: SelectableText(
                          line,
                          style: TextStyle(
                            fontFamily: 'Courier',
                            color: lineColor,
                            fontSize: 12.5,
                            height: 1.38,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}