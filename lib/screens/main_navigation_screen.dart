import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/constants.dart';
import '../widgets/weather_renderer.dart';
import 'device_list_screen.dart';
import 'profile_screen.dart';
import 'settings_screens.dart';

typedef NavRoute = Route<dynamic>;
typedef NavRouteList = List<NavRoute>;

// ==========================================
// 🎨 全站共用 Tesla 曜石黑外殼色票
// ==========================================
const Color _kObsidianBg = Color(0xFF0A0E14);
const Color _kNavBarDarkBg = Color(0xFF080B10);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kAccentTeal = Color(0xFF2DD4BF);

class _SubNavObserver extends NavigatorObserver {
  final void Function(bool isSubPage, bool isSettingsActive) onStateChanged;
  final NavRouteList _routes = [];

  _SubNavObserver({required this.onStateChanged});

  void _notify() {
    final bool isSubPage = _routes.length > 1;
    final bool isSettingsActive =
        _routes.any((r) => r.settings.name == 'device_settings');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      onStateChanged(isSubPage, isSettingsActive);
    });
  }

  @override
  void didPush(NavRoute route, NavRoute? previousRoute) {
    _routes.add(route);
    _notify();
  }

  @override
  void didPop(NavRoute route, NavRoute? previousRoute) {
    _routes.remove(route);
    _notify();
  }

  @override
  void didRemove(NavRoute route, NavRoute? previousRoute) {
    _routes.remove(route);
    _notify();
  }

  @override
  void didReplace({NavRoute? newRoute, NavRoute? oldRoute}) {
    if (oldRoute != null) {
      final int idx = _routes.indexOf(oldRoute);
      if (idx != -1 && newRoute != null) {
        _routes[idx] = newRoute;
      } else {
        _routes.remove(oldRoute);
        if (newRoute != null) _routes.add(newRoute);
      }
    }
    _notify();
  }
}

class MainNavigationScreen extends StatefulWidget {
  final Future<void> Function({String? forceNotice}) onLogout;
  const MainNavigationScreen({super.key, required this.onLogout});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen>
    with WidgetsBindingObserver {
  static const double _sidebarWidth = 240.0;

  int _currentIndex = 0;
  String _globalNickname = '載入中...';
  String _globalRole = '一般使用者';
  String _globalEmail = '';
  String? _rawAvatarUrl;
  String? _globalAvatarUrl;
  bool _isGlobalProfileLoading = true;

  bool _isInMonitorSubPage = false;
  bool _isInDeviceSettings = false;
  bool _isInProfileSubPage = false;
  late final _SubNavObserver _monitorNavObserver;
  late final _SubNavObserver _profileNavObserver;

  final GlobalKey<NavigatorState> _monitorNavigatorKey =
      GlobalKey<NavigatorState>();
  final GlobalKey<NavigatorState> _profileNavigatorKey =
      GlobalKey<NavigatorState>();

  int _currentHour = DateTime.now().hour;
  Timer? _sidebarTimeTimer;
  RealtimeChannel? _profileChannel;
  bool _isForceTerminating = false;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startHourCheckTimer();

    _monitorNavObserver = _SubNavObserver(
      onStateChanged: (inSubPage, inSettings) {
        if (mounted &&
            (_isInMonitorSubPage != inSubPage ||
                _isInDeviceSettings != inSettings)) {
          setState(() {
            _isInMonitorSubPage = inSubPage;
            _isInDeviceSettings = inSettings;
            if (!inSubPage) {
              GlobalDeviceState.clear();
            }
          });
        }
      },
    );

    _profileNavObserver = _SubNavObserver(
      onStateChanged: (inSubPage, _) {
        if (mounted && _isInProfileSubPage != inSubPage) {
          setState(() => _isInProfileSubPage = inSubPage);
        }
      },
    );

    _setupProfileSubscription();
    _syncUserProfileFromServer();
  }

  void _startHourCheckTimer() {
    _sidebarTimeTimer?.cancel();
    // 🎯 每秒僅做一次純整數比對（耗時 < 0.001ms），不跨小時絕不觸發 setState；
    //    確保實機跨整點或模擬器手動切換時間時，左側毛玻璃 1 秒內立即同步換色！
    _sidebarTimeTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final int nowHour = DateTime.now().hour;
      if (mounted && nowHour != _currentHour) {
        setState(() => _currentHour = nowHour);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (mounted) {
        final int nowHour = DateTime.now().hour;
        if (nowHour != _currentHour) {
          setState(() => _currentHour = nowHour);
        }
        _startHourCheckTimer();
        // 🎯 手機從背景喚醒回前景時，立即複查一次個人檔案與帳號存活狀態
        _syncUserProfileFromServer();
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _sidebarTimeTimer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sidebarTimeTimer?.cancel();
    _profileChannel?.unsubscribe();
    super.dispose();
  }

  // 🎯 智慧判斷左側毛玻璃導覽列漸層色：
  // 1. 在「設備列表」或「我的」等曜石黑頁籤時，採用純粹黑曜石深藍灰底色，與右側無縫銜接；
  // 2. 進入「逆變器總覽」時，隨白天藍天、黃昏、夜晚與陰雨天氣動態過渡！
  List<Color> _getSidebarGradientColors(WeatherCondition? activeCondition) {
    final bool isViewingInverterDashboard =
        _currentIndex == 0 && _isInMonitorSubPage;

    if (!isViewingInverterDashboard) {
      return [
        const Color(0xFF0F151F).withValues(alpha: 0.90),
        const Color(0xFF080B11).withValues(alpha: 0.96),
      ];
    }

    final bool isNight = _currentHour >= 18 || _currentHour < 6;
    final bool isDarkWeather = activeCondition != null &&
        (activeCondition == WeatherCondition.cloudy ||
            activeCondition == WeatherCondition.rainy ||
            activeCondition == WeatherCondition.thunderstorm ||
            activeCondition == WeatherCondition.typhoon ||
            activeCondition == WeatherCondition.snow);

    if (isNight) {
      return [
        const Color(0xFF0F172A).withValues(alpha: 0.68),
        const Color(0xFF080B12).withValues(alpha: 0.82),
      ];
    }

    if (isDarkWeather) {
      final bool isStorm = activeCondition == WeatherCondition.thunderstorm ||
          activeCondition == WeatherCondition.typhoon;
      return isStorm
          ? [
              const Color(0xFF131B2E).withValues(alpha: 0.64),
              const Color(0xFF090D16).withValues(alpha: 0.78),
            ]
          : [
              const Color(0xFF1E293B).withValues(alpha: 0.54),
              const Color(0xFF0F172A).withValues(alpha: 0.68),
            ];
    }

    if (_currentHour == 17) {
      return [
        const Color(0xFF1E3A5F).withValues(alpha: 0.44),
        const Color(0xFF0C1929).withValues(alpha: 0.62),
      ];
    }

    return [
      const Color(0xFF115E59).withValues(alpha: 0.34),
      const Color(0xFF091E26).withValues(alpha: 0.56),
    ];
  }

  // 🎯 與 WeatherPainter 對齊的靜態天空色溫底板（供左側毛玻璃透色，0% 每幀粒子重繪消耗）
  List<Color> _getSkyBackdropColors(WeatherCondition condition) {
    final bool isNight = _currentHour >= 18 || _currentHour < 6;
    switch (condition) {
      case WeatherCondition.typhoon:
        return const [Color(0xFF141E27), Color(0xFF2C3E50)];
      case WeatherCondition.thunderstorm:
      case WeatherCondition.rainy:
      case WeatherCondition.cloudy:
        return isNight
            ? const [Color(0xFF0E1726), Color(0xFF1E2D42)]
            : const [Color(0xFF8A95A5), Color(0xFF5D6D7E)];
      case WeatherCondition.snow:
        return isNight
            ? const [Color(0xFF1E293B), Color(0xFF475569)]
            : const [Color(0xFF9EACB9), Color(0xFFD3DDE6)];
      case WeatherCondition.sunny:
      case WeatherCondition.partlyCloudy:
        if (_currentHour >= 6 && _currentHour < 9) {
          return const [Color(0xFF56CCF2), Color(0xFF2F80ED)];
        }
        if (_currentHour >= 9 && _currentHour < 17) {
          return const [Color(0xFF2E79BA), Color(0xFF66A6FF)];
        }
        if (_currentHour >= 17 && _currentHour < 18) {
          return const [Color(0xFF203A43), Color(0xFFFDBB2D)];
        }
        return const [
          Color(0xFF020611),
          Color(0xFF071936),
          Color(0xFF0C274E),
        ];
    }
  }

  Future<void> _handleForceTerminated() async {
    if (_isForceTerminating || !mounted) return;
    _isForceTerminating = true;

    await _profileChannel?.unsubscribe();
    _profileChannel = null;

    await widget.onLogout(
      forceNotice: '此帳號已被系統移除或不存在，系統已自動登出。',
    );
  }

  void _setupProfileSubscription() {
    final User? user = _supabase.auth.currentUser;
    if (user == null) return;

    _profileChannel = _supabase
        .channel('mobile:public:profiles:id=eq.${user.id}')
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
            if (!mounted || _isForceTerminating) return;
            final Map<String, dynamic> rec = payload.newRecord;
            setState(() {
              _globalNickname = (rec['nickname'] ?? '未命名用戶').toString();
              _globalRole = (rec['role'] ?? '一般使用者').toString();

              if (rec['push_notifications_enabled'] != null) {
                GlobalState.isPushNotificationEnabled =
                    rec['push_notifications_enabled'] as bool;
              }
              if (rec['backup_protection_enabled'] != null) {
                GlobalState.isBackupProtectionEnabled =
                    rec['backup_protection_enabled'] as bool;
              }

              final String? incomingUrl = rec['avatar_url']?.toString();
              if (incomingUrl == null || incomingUrl.isEmpty) {
                _rawAvatarUrl = null;
                _globalAvatarUrl = null;
              } else if (incomingUrl != _rawAvatarUrl) {
                _rawAvatarUrl = incomingUrl;
                _globalAvatarUrl =
                    '$incomingUrl?cache=${DateTime.now().millisecondsSinceEpoch}';
              }
            });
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
            // 🎯 當 root 從後台刪除此帳號時，手機端立即收到 DELETE 並退回登入頁
            _handleForceTerminated();
          },
        )
        .subscribe();
  }

  Future<void> _syncUserProfileFromServer({
    bool forceBustAvatar = false,
  }) async {
    if (_isForceTerminating) return;
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) {
        if (mounted) setState(() => _isGlobalProfileLoading = false);
        return;
      }

      final data = await _supabase
          .from('profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();

      // 🎯 若已登入但資料庫查無該帳號的 profile（代表已遭 root 刪除），立即強制登出
      if (data == null) {
        await _handleForceTerminated();
        return;
      }

      if (mounted) {
        setState(() {
          _globalNickname = (data['nickname'] ?? '未命名用戶').toString();
          _globalRole = (data['role'] ?? '一般使用者').toString();
          _globalEmail = user.email ?? '';

          if (data['push_notifications_enabled'] != null) {
            GlobalState.isPushNotificationEnabled =
                data['push_notifications_enabled'] as bool;
          }
          if (data['backup_protection_enabled'] != null) {
            GlobalState.isBackupProtectionEnabled =
                data['backup_protection_enabled'] as bool;
          }

          final String? incomingUrl = data['avatar_url']?.toString();
          if (incomingUrl == null || incomingUrl.isEmpty) {
            _rawAvatarUrl = null;
            _globalAvatarUrl = null;
          } else if (forceBustAvatar || incomingUrl != _rawAvatarUrl) {
            _rawAvatarUrl = incomingUrl;
            _globalAvatarUrl =
                '$incomingUrl?cache=${DateTime.now().millisecondsSinceEpoch}';
          }
          _isGlobalProfileLoading = false;
        });
      }
    } on PostgrestException catch (pgErr) {
      debugPrint('同步個人檔案權限異常: $pgErr');
      if (pgErr.code == '42501') {
        await _handleForceTerminated();
        return;
      }
      if (mounted) {
        setState(() {
          _isGlobalProfileLoading = false;
          if (_globalNickname == '載入中...') _globalNickname = '儲能工程師';
        });
      }
    } catch (e) {
      debugPrint('同步個人檔案失敗: $e');
      if (mounted) {
        setState(() {
          _isGlobalProfileLoading = false;
          if (_globalNickname == '載入中...') _globalNickname = '儲能工程師';
        });
      }
    }
  }

  void _onTapSidebarDeviceSettings() {
    final String? targetDeviceId = GlobalDeviceState.deviceId;
    final String targetSn = GlobalDeviceState.sn;
    if (targetDeviceId == null || targetDeviceId.isEmpty) return;

    if (_currentIndex != 0) {
      setState(() => _currentIndex = 0);
    }

    if (_isInDeviceSettings) {
      _monitorNavigatorKey.currentState?.popUntil(
        (route) => route.settings.name == 'device_settings' || route.isFirst,
      );
      return;
    }

    _monitorNavigatorKey.currentState?.push(
      MaterialPageRoute(
        settings: const RouteSettings(name: 'device_settings'),
        builder: (_) => SettingsSubMenuScreen(
          deviceDbId: targetDeviceId,
          accountType: _globalRole,
          inverterSn: targetSn,
        ),
      ),
    );
  }

  void _switchToProfileTab() {
    if (_currentIndex != 1) {
      setState(() => _currentIndex = 1);
      _syncUserProfileFromServer();
    } else {
      _profileNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
  }

  // ==========================================
  // 🧭 手機寬版／展開模式專屬曜石毛玻璃側邊欄
  // ==========================================
  Widget _buildMobileWideSidebar(WeatherCondition? activeCondition) {
    final bool showDeviceSettingsButton =
        _isInMonitorSubPage && (GlobalDeviceState.deviceId != null);

    return SizedBox(
      width: _sidebarWidth,
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOut,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: _getSidebarGradientColors(activeCondition),
              ),
              border: Border(
                right: BorderSide(
                  color: Colors.white.withValues(alpha: 0.10),
                  width: 1.0,
                ),
              ),
            ),
            child: SafeArea(
              left: false,
              right: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 28),
                  const Center(
                    child: Text(
                      'FTESS Home',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.normal,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  const SizedBox(height: 34),
                  _buildSidebarItem(
                    icon: Icons.grid_view_rounded,
                    label: '設備列表',
                    isSelected: _currentIndex == 0 && !_isInDeviceSettings,
                    onTap: () {
                      if (_currentIndex != 0) {
                        setState(() => _currentIndex = 0);
                        _syncUserProfileFromServer();
                      } else {
                        _monitorNavigatorKey.currentState
                            ?.popUntil((route) => route.isFirst);
                        GlobalDeviceState.clear();
                      }
                    },
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeInOut,
                    alignment: Alignment.topCenter,
                    child: showDeviceSettingsButton
                        ? Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: _buildSidebarSubItem(
                              icon: Icons.settings_suggest_rounded,
                              label: '設定',
                              isSelected:
                                  _currentIndex == 0 && _isInDeviceSettings,
                              onTap: _onTapSidebarDeviceSettings,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  const SizedBox(height: 8),
                  _buildSidebarItem(
                    icon: Icons.person_pin_rounded,
                    label: '我的',
                    isSelected: _currentIndex == 1,
                    onTap: _switchToProfileTab,
                  ),
                  const Spacer(),
                  Divider(
                    color: Colors.white.withValues(alpha: 0.10),
                    height: 1,
                  ),
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: _switchToProfileTab,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(1.5),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: _kAccentTeal.withValues(alpha: 0.45),
                                  width: 1.2,
                                ),
                              ),
                              child: CircleAvatar(
                                radius: 19,
                                backgroundColor: _kDarkCardBg,
                                backgroundImage: _globalAvatarUrl != null
                                    ? NetworkImage(_globalAvatarUrl!)
                                    : null,
                                child: _globalAvatarUrl == null
                                    ? const Icon(
                                        Icons.person_rounded,
                                        color: _kAccentTeal,
                                        size: 20,
                                      )
                                    : null,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _globalEmail.isNotEmpty
                                        ? _globalEmail
                                        : _globalNickname,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    _globalRole,
                                    style: const TextStyle(
                                      color: _kAccentTeal,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarItem({
    required IconData icon,
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Material(
        color: isSelected
            ? _kAccentTeal.withValues(alpha: 0.15)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: isSelected
              ? BorderSide(
                  color: _kAccentTeal.withValues(alpha: 0.45),
                  width: 1.0,
                )
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(
              children: [
                Icon(
                  icon,
                  color: isSelected ? _kAccentTeal : Colors.white70,
                  size: 21,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: isSelected ? Colors.white : Colors.white70,
                      fontSize: 15,
                      fontWeight:
                          isSelected ? FontWeight.bold : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarSubItem({
    required IconData icon,
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(left: 28, right: 12),
      child: Material(
        color: isSelected
            ? _kAccentTeal.withValues(alpha: 0.14)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: isSelected
              ? BorderSide(
                  color: _kAccentTeal.withValues(alpha: 0.40),
                  width: 1.0,
                )
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(
                  icon,
                  color: isSelected ? _kAccentTeal : Colors.white60,
                  size: 18,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: isSelected ? Colors.white : Colors.white70,
                      fontSize: 13.5,
                      fontWeight:
                          isSelected ? FontWeight.bold : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSharedBodyContent() {
    return IndexedStack(
      index: _currentIndex,
      children: [
        TickerMode(
          enabled: _currentIndex == 0,
          child: Navigator(
            key: _monitorNavigatorKey,
            observers: [_monitorNavObserver],
            onGenerateRoute: (_) {
              return MaterialPageRoute(
                builder: (_) => DeviceListScreen(
                  onSelectedInverterChanged:
                      (deviceDbId, isOnline, customName, sn) {
                    if (mounted) setState(() {});
                  },
                  accountType: _globalRole,
                ),
              );
            },
          ),
        ),
        TickerMode(
          enabled: _currentIndex == 1,
          child: Navigator(
            key: _profileNavigatorKey,
            observers: [_profileNavObserver],
            onGenerateRoute: (_) {
              return MaterialPageRoute(
                builder: (_) => ProfileScreen(
                  nickname: _globalNickname,
                  accountType: _globalRole,
                  userEmail: _globalEmail,
                  avatarUrl: _globalAvatarUrl,
                  onLogout: () => widget.onLogout(),
                  onProfileDataChanged: () =>
                      _syncUserProfileFromServer(forceBustAvatar: true),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isMobileWide = context.isMobileWideLayout;

    if (_isGlobalProfileLoading) {
      return const AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: _kObsidianBg,
          body: Center(
            child: CircularProgressIndicator(color: _kAccentTeal),
          ),
        ),
      );
    }

    final bool shouldHideBottomNav = isMobileWide ||
        (_currentIndex == 0 && _isInMonitorSubPage) ||
        (_currentIndex == 1 && _isInProfileSubPage);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (didPop) return;
          if (_currentIndex == 0 &&
              (_monitorNavigatorKey.currentState?.canPop() ?? false)) {
            _monitorNavigatorKey.currentState?.pop();
          } else if (_currentIndex == 1 &&
              (_profileNavigatorKey.currentState?.canPop() ?? false)) {
            _profileNavigatorKey.currentState?.pop();
          } else if (_currentIndex != 0) {
            setState(() => _currentIndex = 0);
          }
        },
        child: Scaffold(
          backgroundColor: _kObsidianBg,
          body: MediaQuery.removePadding(
            context: context,
            removeLeft: isMobileWide,
            child: ValueListenableBuilder<WeatherCondition?>(
              valueListenable: GlobalDeviceState.activeWeatherNotifier,
              builder: (context, activeWeather, _) {
                final bool showLiveWeatherBackdrop =
                    isMobileWide && _currentIndex == 0 && _isInMonitorSubPage;
                final WeatherCondition effectiveBgCondition =
                    activeWeather ?? WeatherCondition.sunny;

                return Stack(
                  children: [
                    // 僅在手機寬版進入逆變器監控頁時渲染底層天氣，讓左側毛玻璃透出真實天空色調
                    if (showLiveWeatherBackdrop)
                      Positioned(
                        top: 0,
                        bottom: 0,
                        left: 0,
                        width: _sidebarWidth,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 500),
                          curve: Curves.easeInOut,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors:
                                  _getSkyBackdropColors(effectiveBgCondition),
                            ),
                          ),
                        ),
                      ),
                    Positioned.fill(
                      left: isMobileWide ? _sidebarWidth : 0.0,
                      child: _buildSharedBodyContent(),
                    ),

                    if (isMobileWide)
                      Positioned(
                        top: 0,
                        bottom: 0,
                        left: 0,
                        child: _buildMobileWideSidebar(
                          _currentIndex == 0 ? activeWeather : null,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          // 🎯 對齊 InnerDashboardNavigation 的曜石黑跨平台智慧底部導覽列
          bottomNavigationBar: shouldHideBottomNav
              ? null
              : Builder(
                  builder: (context) {
                    final double sysBottomInset =
                        MediaQuery.viewPaddingOf(context).bottom;
                    return Container(
                      padding: EdgeInsets.only(bottom: sysBottomInset),
                      decoration: BoxDecoration(
                        color: _kNavBarDarkBg,
                        border: Border(
                          top: BorderSide(
                            color: Colors.white.withValues(alpha: 0.08),
                            width: 0.8,
                          ),
                        ),
                      ),
                      child: MediaQuery.removePadding(
                        context: context,
                        removeBottom: true,
                        child: SizedBox(
                          height: 58.0,
                          child: BottomNavigationBar(
                            type: BottomNavigationBarType.fixed,
                            backgroundColor: Colors.transparent,
                            elevation: 0,
                            selectedItemColor: _kAccentTeal,
                            unselectedItemColor: Colors.white54,
                            selectedLabelStyle: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                            unselectedLabelStyle: const TextStyle(
                              fontWeight: FontWeight.w500,
                              fontSize: 12,
                            ),
                            iconSize: 21,
                            currentIndex: _currentIndex,
                            onTap: (index) {
                              setState(() => _currentIndex = index);
                              _syncUserProfileFromServer();
                            },
                            items: const [
                              BottomNavigationBarItem(
                                icon: Icon(Icons.grid_view_outlined),
                                activeIcon: Icon(Icons.grid_view_rounded),
                                label: '監控',
                              ),
                              BottomNavigationBarItem(
                                icon: Icon(Icons.person_outline_rounded),
                                activeIcon: Icon(Icons.person_rounded),
                                label: '我的',
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}