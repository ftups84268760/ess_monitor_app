import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/constants.dart';
import '../widgets/weather_renderer.dart';
import 'device_list_screen.dart';
import 'profile_screen.dart';
import 'settings_screens.dart';

class _SubNavObserver extends NavigatorObserver {
  final void Function(bool isSubPage, bool isSettingsActive) onStateChanged;
  final List<Route<dynamic>> _routes = [];

  _SubNavObserver({required this.onStateChanged});

  void _notify() {
    final bool isSubPage = _routes.length > 1;
    final bool isSettingsActive = _routes.any((r) => r.settings.name == 'device_settings');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      onStateChanged(isSubPage, isSettingsActive);
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
    _notify();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _notify();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _notify();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) {
      final idx = _routes.indexOf(oldRoute);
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
  final Future<void> Function() onLogout;
  const MainNavigationScreen({super.key, required this.onLogout});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> with WidgetsBindingObserver {
  int _currentIndex = 0;
  String _globalNickname = '載入中...';
  String _globalRole = '一般使用者';
  String _globalEmail = '';
  String? _globalAvatarUrl;
  bool _isGlobalProfileLoading = true;

  bool _isInMonitorSubPage = false;
  bool _isInDeviceSettings = false;
  bool _isInProfileSubPage = false;
  late final _SubNavObserver _monitorNavObserver;
  late final _SubNavObserver _profileNavObserver;

  final GlobalKey<NavigatorState> _monitorNavigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<NavigatorState> _profileNavigatorKey = GlobalKey<NavigatorState>();

  static const double _sidebarWidth = 240.0;

  // 🎯 追蹤當前小時，讓手機寬版左側選單底色隨白天 / 傍晚 / 夜晚(>18:00)自動切換
  int _currentHour = DateTime.now().hour;
  Timer? _sidebarTimeTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // 🎯 改為每 1 秒輕量比對一次小時數，手動調整系統時間測試或整點跨越時 1 秒內立即變色！
    _sidebarTimeTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final int nowHour = DateTime.now().hour;
      if (mounted && nowHour != _currentHour) {
        setState(() {
          _currentHour = nowHour;
        });
      }
    });

    _monitorNavObserver = _SubNavObserver(
      onStateChanged: (inSubPage, inSettings) {
        if (mounted && (_isInMonitorSubPage != inSubPage || _isInDeviceSettings != inSettings)) {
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
    _syncUserProfileFromServer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) {
      final int nowHour = DateTime.now().hour;
      if (nowHour != _currentHour) {
        setState(() {
          _currentHour = nowHour;
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sidebarTimeTimer?.cancel();
    super.dispose();
  }

  // 🎯 依「時間區段」與「即時天氣狀態」決定左側選單毛玻璃漸層底色
  List<Color> _getSidebarGradientColors(WeatherCondition? activeCondition) {
    final bool isNight = _currentHour >= 18 || _currentHour < 6;

    // 判斷是否處於陰天、雨天、雷雨、颱風或下雪等深色天氣 (僅在進入逆變器子頁面時生效)
    final bool isDarkWeather = _isInMonitorSubPage &&
        activeCondition != null &&
        (activeCondition == WeatherCondition.cloudy ||
         activeCondition == WeatherCondition.rainy ||
         activeCondition == WeatherCondition.thunderstorm ||
         activeCondition == WeatherCondition.typhoon ||
         activeCondition == WeatherCondition.snow);

    // 1. 晚上時間 (18:00 ~ 05:59)：深邃午夜藍黑毛玻璃
    if (isNight) {
      return [
        const Color(0xFF0F172A).withValues(alpha: 0.62),
        const Color(0xFF090D16).withValues(alpha: 0.72),
      ];
    }

    // 2. 白天遇到陰天 / 下雨 / 雷雨 / 颱風：沉穩烏雲藍灰毛玻璃，與右側暗色天氣無縫融合！
    if (isDarkWeather) {
      final bool isStorm = activeCondition == WeatherCondition.thunderstorm ||
          activeCondition == WeatherCondition.typhoon;
      return isStorm
          ? [
              const Color(0xFF131B2E).withValues(alpha: 0.58),
              const Color(0xFF0B111E).withValues(alpha: 0.66),
            ]
          : [
              const Color(0xFF1E293B).withValues(alpha: 0.48),
              const Color(0xFF0F172A).withValues(alpha: 0.56),
            ];
    }

    // 3. 傍晚黃昏過渡 (17:00 ~ 17:59)：暮色深藍灰毛玻璃
    if (_currentHour == 17) {
      return [
        const Color(0xFF1E3A5F).withValues(alpha: 0.38),
        const Color(0xFF0F2942).withValues(alpha: 0.34),
      ];
    }

    // 4. 白天晴朗 / 多雲時晴 (06:00 ~ 16:59)：維持通透青藍毛玻璃
    return [
      const Color(0xFF146B60).withValues(alpha: 0.28),
      const Color(0xFF0D4740).withValues(alpha: 0.22),
    ];
  }

  Future<void> _syncUserProfileFromServer() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;

      await Future.delayed(const Duration(milliseconds: 300));

      final data = await Supabase.instance.client
          .from('profiles')
          .select()
          .eq('id', user.id)
          .single();
      if (mounted) {
        setState(() {
          _globalNickname = data['nickname'] ?? '未命名用戶';
          _globalRole = data['role'] ?? '一般使用者';
          _globalEmail = user.email ?? '';

          if (data['push_notifications_enabled'] != null) {
            GlobalState.isPushNotificationEnabled = data['push_notifications_enabled'] as bool;
          }
          if (data['backup_protection_enabled'] != null) {
            GlobalState.isBackupProtectionEnabled = data['backup_protection_enabled'] as bool;
          }

          final String? rawUrl = data['avatar_url'];
          if (rawUrl != null) {
            _globalAvatarUrl = "$rawUrl?cache=${DateTime.now().microsecondsSinceEpoch}";
          } else {
            _globalAvatarUrl = null;
          }
          _isGlobalProfileLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isGlobalProfileLoading = false;
          _globalNickname = '儲能工程師';
        });
      }
    }
  }

  void _onTapSidebarDeviceSettings() {
    final String? targetDeviceId = GlobalDeviceState.deviceId;
    final String targetSn = GlobalDeviceState.sn;
    if (targetDeviceId == null || targetDeviceId.isEmpty) return;

    if (_currentIndex != 0) {
      setState(() {
        _currentIndex = 0;
      });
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
        builder: (context) => SettingsSubMenuScreen(
          deviceDbId: targetDeviceId,
          accountType: _globalRole,
          inverterSn: targetSn,
        ),
      ),
    );
  }

  // 🎯 手機寬版專用：隨時間與陰雨天氣自動變換底色的毛玻璃左側導覽列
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
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  const SizedBox(height: 36),

                  _buildSidebarItem(
                    icon: Icons.grid_view_rounded,
                    label: '設備列表',
                    isSelected: _currentIndex == 0 && !_isInDeviceSettings,
                    onTap: () {
                      if (_currentIndex != 0) {
                        setState(() {
                          _currentIndex = 0;
                        });
                      } else {
                        _monitorNavigatorKey.currentState?.popUntil((route) => route.isFirst);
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
                              isSelected: _currentIndex == 0 && _isInDeviceSettings,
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
                    onTap: () {
                      if (_currentIndex != 1) {
                        setState(() {
                          _currentIndex = 1;
                        });
                        _syncUserProfileFromServer();
                      } else {
                        _profileNavigatorKey.currentState?.popUntil((route) => route.isFirst);
                      }
                    },
                  ),

                  const Spacer(),

                  Divider(color: Colors.white.withValues(alpha: 0.15), height: 1),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (_currentIndex != 1) {
                        setState(() => _currentIndex = 1);
                        _syncUserProfileFromServer();
                      } else {
                        _profileNavigatorKey.currentState?.popUntil((route) => route.isFirst);
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 20,
                            backgroundColor: Colors.teal.shade700.withValues(alpha: 0.7),
                            backgroundImage: _globalAvatarUrl != null
                                ? NetworkImage(_globalAvatarUrl!)
                                : null,
                            child: _globalAvatarUrl == null
                                ? const Icon(Icons.person, color: Colors.white, size: 22)
                                : null,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _globalEmail.isNotEmpty ? _globalEmail : _globalNickname,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _globalRole,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 11,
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
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Material(
          color: isSelected
              ? Colors.white.withValues(alpha: 0.18)
              : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: isSelected
                ? BorderSide(color: Colors.white.withValues(alpha: 0.30), width: 1)
                : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                mainAxisSize: MainAxisSize.max,
                children: [
                  Icon(
                    icon,
                    color: isSelected ? Colors.tealAccent : Colors.white70,
                    size: 22,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: isSelected ? Colors.white : Colors.white70,
                        fontSize: 16,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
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

  Widget _buildSidebarSubItem({
    required IconData icon,
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(left: 28, right: 12),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Material(
          color: isSelected
              ? Colors.white.withValues(alpha: 0.18)
              : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: isSelected
                ? BorderSide(color: Colors.white.withValues(alpha: 0.30), width: 1)
                : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.max,
                children: [
                  Icon(
                    icon,
                    color: isSelected ? Colors.tealAccent : Colors.white70,
                    size: 18,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: isSelected ? Colors.white : Colors.white70,
                        fontSize: 14,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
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

  Widget _buildSharedBodyContent() {
    return IndexedStack(
      index: _currentIndex,
      children: [
        Navigator(
          key: _monitorNavigatorKey,
          observers: [_monitorNavObserver],
          onGenerateRoute: (settings) {
            return MaterialPageRoute(
              builder: (context) => DeviceListScreen(
                onSelectedInverterChanged: (deviceDbId, isOnline, customName, sn) {
                  if (mounted) setState(() {});
                },
                accountType: _globalRole,
              ),
            );
          },
        ),
        Navigator(
          key: _profileNavigatorKey,
          observers: [_profileNavObserver],
          onGenerateRoute: (settings) {
            return MaterialPageRoute(
              builder: (context) => ProfileScreen(
                nickname: _globalNickname,
                accountType: _globalRole,
                userEmail: _globalEmail,
                avatarUrl: _globalAvatarUrl,
                onLogout: widget.onLogout,
                onProfileDataChanged: _syncUserProfileFromServer,
              ),
            );
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isMobileWide = context.isMobileWideLayout;

    if (_isGlobalProfileLoading) {
      return const Scaffold(
        backgroundColor: Colors.white,
        body: Center(
          child: CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation<Color>(Colors.tealAccent),
          ),
        ),
      );
    }

    final bool shouldHideBottomNav = isMobileWide ||
        (_currentIndex == 0 && _isInMonitorSubPage) ||
        (_currentIndex == 1 && _isInProfileSubPage);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        if (_currentIndex == 0 && (_monitorNavigatorKey.currentState?.canPop() ?? false)) {
          _monitorNavigatorKey.currentState?.pop();
        } else if (_currentIndex == 1 && (_profileNavigatorKey.currentState?.canPop() ?? false)) {
          _profileNavigatorKey.currentState?.pop();
        } else if (_currentIndex != 0) {
          setState(() => _currentIndex = 0);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        body: MediaQuery.removePadding(
          context: context,
          removeLeft: isMobileWide,
          child: ValueListenableBuilder<WeatherCondition?>(
            valueListenable: GlobalDeviceState.activeWeatherNotifier,
            builder: (context, activeWeather, _) {
              // 在逆變器監控頁內採用該設備即時天氣；退回設備列表或「我的」分頁則採用晴天日夜底圖
              final WeatherCondition effectiveBgCondition =
                  (_currentIndex == 0 && _isInMonitorSubPage && activeWeather != null)
                      ? activeWeather
                      : WeatherCondition.sunny;

              return Stack(
                children: [
                  if (isMobileWide)
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 400),
                          child: RealisticWeatherBg(
                            key: ValueKey('wide_bg_${_currentHour}_$effectiveBgCondition'),
                            condition: effectiveBgCondition,
                            child: const SizedBox.shrink(),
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
        bottomNavigationBar: shouldHideBottomNav
            ? null
            : BottomNavigationBar(
                backgroundColor: Colors.white,
                selectedItemColor: Colors.teal,
                unselectedItemColor: Colors.black38,
                currentIndex: _currentIndex,
                onTap: (index) {
                  setState(() {
                    _currentIndex = index;
                  });
                  if (index == 1) {
                    _syncUserProfileFromServer();
                  }
                },
                items: const [
                  BottomNavigationBarItem(icon: Icon(Icons.grid_view_rounded), label: '監控'),
                  BottomNavigationBarItem(icon: Icon(Icons.person_pin_rounded), label: '我的'),
                ],
              ),
      ),
    );
  }
}