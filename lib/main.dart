import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'core/constants.dart';
import 'services/notification_service.dart';
import 'screens/auth/auth_screens.dart';
import 'screens/device_list_screen.dart';
import 'screens/main_navigation_screen.dart';

import 'screens/web_admin_screen.dart';
import 'package:flutter/foundation.dart';

import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'package:home_widget/home_widget.dart';
import 'widgets/web_session_timeout_listener.dart';
import 'screens/settings_screens.dart';

typedef _RootAuthSub = StreamSubscription<AuthState>;

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  if (message.data['type'] == 'widget_sync') {
    try {
      final int soc = int.tryParse(message.data['soc']?.toString() ?? '0') ?? 0;
      final bool isCharging =
          (message.data['is_charging']?.toString() == 'true');
      final String deviceName =
          message.data['device_name']?.toString() ?? '未知設備';
      final double updateTime =
          double.tryParse(message.data['update_time']?.toString() ?? '') ??
              (DateTime.now().millisecondsSinceEpoch / 1000.0);

      if (defaultTargetPlatform == TargetPlatform.iOS) {
        const String appGroupId = 'group.com.flighttechnic.ftess';
        await HomeWidget.setAppGroupId(appGroupId);
      }

      await HomeWidget.saveWidgetData<int>('battery_soc', soc);
      await HomeWidget.saveWidgetData<bool>('is_charging', isCharging);
      await HomeWidget.saveWidgetData<String>('device_name', deviceName);
      await HomeWidget.saveWidgetData<double>(
        'last_update_timestamp',
        updateTime,
      );

      await HomeWidget.updateWidget(
        iOSName: 'EssBatteryWidget',
        androidName: 'EssBatteryWidgetProvider',
      );

      debugPrint('✅ [靜默推播攔截] Widget 已成功在背景更新: $soc%, 充電中: $isCharging');
    } catch (e) {
      debugPrint('❌ [靜默推播攔截失敗]: $e');
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 1. Firebase 核心為後續套件基底，優先初始化
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

  // 2. 平行執行「螢幕方向直立鎖定」與「Supabase 初始化」，省去串列等待時間
  // 註：一般手機與 iPhone Duo 收折維持直立窄版，展開大螢幕由 iOS 多工視窗自動放行旋轉
  await Future.wait<void>([
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]),
    () async {
      try {
        await Supabase.initialize(
          url: supabaseUrl,
          publishableKey: supabaseAnonKey,
        );
      } catch (e) {
        debugPrint('Supabase 初始化失敗: $e');
      }
    }(),
  ]);

  // 3. 優先啟動 Flutter 首幀渲染，避免在模擬器或無通知回應環境下卡住啟動畫面
  runApp(const MyApp());

  // 4. 首幀啟動後，於背景非阻塞初始化本地通知服務（附 3 秒逾時保護）
  unawaited(
    () async {
      try {
        await NotificationService.init().timeout(const Duration(seconds: 3));
      } catch (e) {
        debugPrint('⚠️ NotificationService 背景初始化略過: $e');
      }
    }(),
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: RootScreen(),
    );
  }
}

class RootScreen extends StatefulWidget {
  const RootScreen({super.key});

  @override
  State<RootScreen> createState() => _RootScreenState();
}

class _RootScreenState extends State<RootScreen> {
  bool _isLoggedIn = false;
  bool _showSplash = true;
  bool _isHandlingSignOut = false;
  _RootAuthSub? _authStateSubscription;
  StreamSubscription<String>? _fcmTokenRefreshSub;

  @override
  void initState() {
    super.initState();
    _setupGlobalAuthListener();
    _initializeAppAndCheckLogin();
    _setupPushNotificationRouting();
  }

  @override
  void dispose() {
    _authStateSubscription?.cancel();
    _fcmTokenRefreshSub?.cancel();
    super.dispose();
  }

  // 🛡️ 全域認證狀態監聽：當已登入狀態下遇到 Token 過期失效或跨分頁登出時，自動收合所有頂層彈窗
  void _setupGlobalAuthListener() {
    _authStateSubscription =
        Supabase.instance.client.auth.onAuthStateChange.listen((AuthState data) {
      if (!_isLoggedIn || _isHandlingSignOut) return;

      if (data.event == AuthChangeEvent.signedOut || data.session == null) {
        _forceClearDialogsAndReturnToLogin(
          noticeMessage: '登入憑證已過期或已登出，請重新登入',
        );
      }
    });
  }

  // 🛡️ 統一收合所有頂層 Dialog / DatePicker / BottomSheet 並退回登入頁
  Future<void> _forceClearDialogsAndReturnToLogin({
    bool callSignOut = false,
    bool localSignOutOnly = false,
    bool deleteFcmToken = false,
    String? noticeMessage,
    Color noticeColor = Colors.orange,
  }) async {
    if (_isHandlingSignOut) return;
    _isHandlingSignOut = true;

    try {
      // 1. 先把 Root Navigator 上所有開啟中的彈窗一口氣退回最底層 RootScreen
      if (mounted) {
        Navigator.of(context, rootNavigator: true)
            .popUntil((route) => route.isFirst);
      }
      GlobalDeviceState.clear();

      // 2. 清除本機自動登入標記並釋放舊的 Token 監聽
      await _fcmTokenRefreshSub?.cancel();
      _fcmTokenRefreshSub = null;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_login', false);

      if (deleteFcmToken && !kIsWeb) {
        try {
          await FirebaseMessaging.instance
              .unsubscribeFromTopic('system_broadcast')
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
        try {
          await FirebaseMessaging.instance
              .deleteToken()
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
      }

      if (callSignOut) {
        try {
          await Supabase.instance.client.auth
              .signOut(
                scope: localSignOutOnly
                    ? SignOutScope.local
                    : SignOutScope.global,
              )
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
      }

      // 3. 切換回 LoginScreen
      if (!mounted) return;
      setState(() {
        _isLoggedIn = false;
      });

      if (noticeMessage != null && noticeMessage.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.maybeOf(context)
            ?..clearSnackBars()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  noticeMessage,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                backgroundColor: noticeColor,
                behavior: SnackBarBehavior.floating,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                duration: const Duration(seconds: 4),
              ),
            );
        });
      }
    } finally {
      _isHandlingSignOut = false;
    }
  }

  void _setupPushNotificationRouting() {
    FirebaseMessaging.instance
        .getInitialMessage()
        .then((RemoteMessage? message) {
      if (message != null) {
        Future.delayed(const Duration(milliseconds: 2500), () {
          _handlePushClick(message);
        });
      }
    });

    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      _handlePushClick(message);
    });
  }

  void _handlePushClick(RemoteMessage message) {
    if (message.data['route'] == 'weather_forecast') {
      final String? deviceDbId = message.data['deviceDbId'];

      if (deviceDbId != null && mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (context) => WeatherForecastScreen(
              deviceDbId: deviceDbId,
              isRootOrOwner: true,
            ),
          ),
        );
      }
    }
  }

  Future<void> _setupAndUploadFcmToken() async {
    try {
      final NotificationSettings settings =
          await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if (settings.authorizationStatus == AuthorizationStatus.authorized) {
        final String? fcmToken = await FirebaseMessaging.instance.getToken();
        final String? userId = Supabase.instance.client.auth.currentUser?.id;

        if (fcmToken != null && userId != null) {
          await Supabase.instance.client
              .from('profiles')
              .update({'fcm_token': fcmToken})
              .eq('id', userId);
        }

        // 先取消舊監聽再綁定，避免同次執行期間登出再登入時重複註冊
        await _fcmTokenRefreshSub?.cancel();
        _fcmTokenRefreshSub =
            FirebaseMessaging.instance.onTokenRefresh.listen((newToken) async {
          final String? currentUserId =
              Supabase.instance.client.auth.currentUser?.id;
          if (currentUserId != null) {
            await Supabase.instance.client
                .from('profiles')
                .update({'fcm_token': newToken})
                .eq('id', currentUserId);
          }
        });
      }
    } catch (e) {
      debugPrint('❌ 設定 FCM Token 發生錯誤: $e');
    }
  }

  Future<void> _initializeAppAndCheckLogin() async {
    // 平行起跑：手機版原生 LaunchScreen 已展示過 Logo，縮短緩衝為 600ms 俐落進場；
    // 網頁版保留 1150ms 配合曜石黑進度條完整推進至 100%
    final Future<void> minSplashDelay = Future.delayed(
      Duration(milliseconds: kIsWeb ? 1150 : 600),
    );
    final Future<SharedPreferences> prefsFuture =
        SharedPreferences.getInstance();

    try {
      final SharedPreferences prefs = await prefsFuture;
      await minSplashDelay;

      final bool autoLogin = prefs.getBool('auto_login') ?? false;
      final session = Supabase.instance.client.auth.currentSession;

      if (autoLogin && session != null) {
        // 🛡️ 冷啟動防呆：確認該 Session 對應的雲端帳號未被 root 刪除
        bool accountStillActive = true;
        try {
          final dynamic activeRes = await Supabase.instance.client
              .rpc('is_active_user')
              .timeout(const Duration(seconds: 3));
          if (activeRes == false) {
            accountStillActive = false;
          }
        } on PostgrestException catch (pgErr) {
          if (pgErr.code == '42501') accountStillActive = false;
        } catch (_) {
          // 網路暫時不通時保持放行，交由後續 Realtime 與前景同步處理
        }

        if (!accountStillActive) {
          await prefs.setBool('auto_login', false);
          if (!kIsWeb) {
            try {
              await FirebaseMessaging.instance
                  .unsubscribeFromTopic('system_broadcast')
                  .timeout(const Duration(seconds: 2));
            } catch (_) {}
            try {
              await FirebaseMessaging.instance
                  .deleteToken()
                  .timeout(const Duration(seconds: 2));
            } catch (_) {}
          }
          try {
            await Supabase.instance.client.auth
                .signOut(scope: SignOutScope.local);
          } catch (_) {}

          if (mounted) {
            setState(() {
              _isLoggedIn = false;
              _showSplash = false;
            });
          }
          return;
        }

        GlobalState.isPushNotificationEnabled =
            prefs.getBool('push_notifications_enabled') ?? true;
        GlobalState.isBackupProtectionEnabled =
            prefs.getBool('backup_protection_enabled') ?? true;

        // 背景非阻塞初始化 FCM：避免 iOS 模擬器無 APNs 憑證時卡住首頁轉場
        if (!kIsWeb) {
          unawaited(
            () async {
              try {
                await _setupAndUploadFcmToken()
                    .timeout(const Duration(seconds: 5));
                await FirebaseMessaging.instance
                    .subscribeToTopic('system_broadcast')
                    .timeout(const Duration(seconds: 5));
              } catch (e) {
                debugPrint('⚠️ FCM 背景初始化略過: $e');
              }
            }(),
          );
        }

        if (mounted) {
          setState(() {
            _isLoggedIn = true;
            _showSplash = false;
          });
        }
      } else {
        if (autoLogin && session == null) {
          if (!kIsWeb) {
            try {
              await FirebaseMessaging.instance
                  .unsubscribeFromTopic('system_broadcast')
                  .timeout(const Duration(seconds: 2));
            } catch (_) {}
            try {
              await FirebaseMessaging.instance
                  .deleteToken()
                  .timeout(const Duration(seconds: 2));
            } catch (_) {}
          }
          await prefs.setBool('auto_login', false);
        } else if (!autoLogin && session != null) {
          try {
            await Supabase.instance.client.auth
                .signOut()
                .timeout(const Duration(seconds: 3));
          } catch (_) {}
          if (!kIsWeb) {
            try {
              await FirebaseMessaging.instance
                  .unsubscribeFromTopic('system_broadcast')
                  .timeout(const Duration(seconds: 2));
            } catch (_) {}
            try {
              await FirebaseMessaging.instance
                  .deleteToken()
                  .timeout(const Duration(seconds: 2));
            } catch (_) {}
          }
        }

        if (mounted) {
          setState(() {
            _isLoggedIn = false;
            _showSplash = false;
          });
        }
      }
    } catch (e) {
      debugPrint('初始化發生嚴重錯誤: $e');
      if (mounted) {
        setState(() {
          _isLoggedIn = false;
          _showSplash = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_showSplash) {
      if (kIsWeb) {
        return Scaffold(
          backgroundColor: const Color(0xFF030406),
          body: SizedBox.expand(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xFF0A0E14),
                    Color(0xFF05070A),
                    Color(0xFF030406),
                  ],
                ),
              ),
              child: Center(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // 1. 中央極柔和青綠環境微光
                    Container(
                      width: 460,
                      height: 460,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            const Color(0xFF2DD4BF).withValues(alpha: 0.07),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),

                    // 2. 品牌白色 Logo ＋ 曜石黑精品載入卡片
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // ─── 頂部懸浮「飛碟UPS」白色 Logo（對齊登入頁 48px 高度） ───
                          Container(
                            decoration: BoxDecoration(
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.45),
                                  blurRadius: 18,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: Image.asset(
                              'assets/ftups_logo_white.png',
                              height: 48,
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.high,
                              errorBuilder: (context, error, stackTrace) =>
                                  const Icon(
                                Icons.bolt_rounded,
                                size: 48,
                                color: Color(0xFF2DD4BF),
                              ),
                            ),
                          ),
                          const SizedBox(height: 25),

                          // ─── 曜石黑半透明卡片外框（對齊登入頁 400px 最大寬度） ───
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 400),
                            child: Container(
                              padding:
                                  const EdgeInsets.fromLTRB(32, 28, 32, 24),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1E2631)
                                    .withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(22),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.14),
                                  width: 1.1,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.50),
                                    blurRadius: 28,
                                    offset: const Offset(0, 12),
                                  ),
                                ],
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text(
                                    'FTESS Home',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 24,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1.6,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    '雲端管理平台載入中',
                                    style: TextStyle(
                                      color:
                                          Colors.white.withValues(alpha: 0.60),
                                      fontSize: 13,
                                      letterSpacing: 1.0,
                                    ),
                                  ),
                                  const SizedBox(height: 26),
                                  TweenAnimationBuilder<double>(
                                    tween: Tween<double>(begin: 0.0, end: 1.0),
                                    duration:
                                        const Duration(milliseconds: 1150),
                                    curve: Curves.easeOutCubic,
                                    builder: (context, value, _) {
                                      final int percent =
                                          (value * 100).clamp(0, 100).toInt();
                                      return Column(
                                        children: [
                                          Container(
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: const Color(0xFF2DD4BF)
                                                      .withValues(alpha: 0.25),
                                                  blurRadius: 10,
                                                ),
                                              ],
                                            ),
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              child: LinearProgressIndicator(
                                                value: value,
                                                backgroundColor: Colors.white
                                                    .withValues(alpha: 0.08),
                                                valueColor:
                                                    const AlwaysStoppedAnimation<
                                                        Color>(
                                                  Color(0xFF2DD4BF),
                                                ),
                                                minHeight: 5.5,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(
                                                'INITIALIZING',
                                                style: TextStyle(
                                                  color: Colors.white
                                                      .withValues(alpha: 0.35),
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                  letterSpacing: 1.5,
                                                ),
                                              ),
                                              Text(
                                                '$percent%',
                                                style: const TextStyle(
                                                  color: Color(0xFF2DD4BF),
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.bold,
                                                  letterSpacing: 0.8,
                                                  fontFamily: 'Courier',
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                          // 底部隱形配重：讓載入頁的白色 Logo 垂直高度貼近切頁後的登入頁 Logo
                          const SizedBox(height: 190),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      } else {
        return Scaffold(
          backgroundColor: Colors.white,
          body: Center(
            child: Image.asset(
              'assets/images/splash_logo.png',
              width: 200,
              errorBuilder: (context, error, stackTrace) => const SizedBox(),
            ),
          ),
        );
      }
    }

    if (_isLoggedIn) {
      return WebSessionTimeoutListener(
        duration: const Duration(minutes: 10),
        onTimeout: () async {
          await _forceClearDialogsAndReturnToLogin(
            callSignOut: true,
            noticeMessage: '您已閒置超過設定時間，系統已自動登出',
          );
        },
        child: kIsWeb
            ? const WebAdminScreen()
            : MainNavigationScreen(
                onLogout: ({String? forceNotice}) async {
                  final bool isForceRemoved =
                      forceNotice != null && forceNotice.isNotEmpty;
                  await _forceClearDialogsAndReturnToLogin(
                    callSignOut: true,
                    localSignOutOnly: isForceRemoved,
                    deleteFcmToken: true,
                    noticeMessage: forceNotice,
                    noticeColor:
                        isForceRemoved ? Colors.redAccent : Colors.orange,
                  );
                },
              ),
      );
    } else {
      return LoginScreen(
        onLoginSuccess: () async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool('auto_login', true);
          GlobalState.isPushNotificationEnabled =
              prefs.getBool('push_notifications_enabled') ?? true;
          GlobalState.isBackupProtectionEnabled =
              prefs.getBool('backup_protection_enabled') ?? true;

          if (!kIsWeb) {
            unawaited(
              () async {
                try {
                  await _setupAndUploadFcmToken()
                      .timeout(const Duration(seconds: 5));
                  await FirebaseMessaging.instance
                      .subscribeToTopic('system_broadcast')
                      .timeout(const Duration(seconds: 5));
                } catch (e) {
                  debugPrint('⚠️ 登入後 FCM 背景初始化略過: $e');
                }
              }(),
            );
          }

          if (mounted) {
            setState(() {
              _isLoggedIn = true;
            });
          }
        },
      );
    }
  }
}