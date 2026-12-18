import 'dart:async';
import 'dart:ui';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/constants.dart';
import '../../utils/audit_logger.dart';

// ==========================================
// 🎨 共用 Tesla 曜石黑高質感色票與輔助工具
// ==========================================
const Color _kBgTop = Color(0xFF0A0E14);
const Color _kBgBottom = Color(0xFF030406);
const Color _kAppBarBg = Color(0xFF0F141C);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kDialogBg = Color(0xFF141B24);
const Color _kInputFillBg = Color(0xFF141A23);
const Color _kAccentTeal = Color(0xFF2DD4BF);
const Color _kPrimaryBtnTeal = Color(0xFF0D9488);
const Color _kAccentGreen = Color(0xFF4ADE80);
const Color _kAccentRed = Color(0xFFF87171);
const double _kCardOpacity = 0.78;
const double _kCardBorderOpacity = 0.16;

String _getFriendlyAuthError(dynamic error) {
  final String raw = error.toString();
  debugPrint('🔒 [Auth Error]: $raw');

  final String lower = raw.toLowerCase();
  if (lower.contains('invalid login credentials')) {
    return '電子郵件或密碼不正確，請重新確認。';
  }
  if (lower.contains('email not confirmed')) {
    return '此帳號尚未完成信箱驗證，請先前往信箱點擊驗證連結。';
  }
  if (lower.contains('user already registered')) {
    return '此電子郵件已被註冊，請直接登入或使用忘記密碼功能。';
  }
  if (lower.contains('token has expired') || lower.contains('otp_expired') || lower.contains('invalid')) {
    if (lower.contains('token') || lower.contains('otp')) {
      return '驗證碼無效或已過期，請重新申請發送。';
    }
  }
  if (lower.contains('rate_limit') || lower.contains('too many requests') || lower.contains('security purposes')) {
    return '請求過於頻繁，請稍候片刻再試。';
  }
  if (lower.contains('same_password') || lower.contains('different from the old password')) {
    return '新密碼不可與先前使用的舊密碼相同。';
  }
  if (lower.contains('socketexception') ||
      lower.contains('clientexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('network')) {
    return '無法連線至雲端伺服器，請檢查您的網路連線狀態。';
  }
  return '認證處理發生異常，請稍後再試。';
}

void _showAuthSnackBar(
  BuildContext context,
  String message, {
  Color bgColor = _kPrimaryBtnTeal,
}) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
        backgroundColor: bgColor,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: const Duration(milliseconds: 1200),
      ),
    );
}

InputDecoration _obsidianInputDecoration({
  required String label,
  required IconData prefixIcon,
  Widget? suffixIcon,
}) {
  return InputDecoration(
    labelText: label,
    labelStyle: const TextStyle(color: Colors.white60, fontSize: 13),
    floatingLabelStyle: const TextStyle(color: _kAccentTeal, fontSize: 13, fontWeight: FontWeight.w600),
    prefixIcon: Icon(prefixIcon, size: 19, color: _kAccentTeal),
    suffixIcon: suffixIcon,
    filled: true,
    fillColor: _kInputFillBg.withValues(alpha: 0.88),
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: _kAccentTeal, width: 1.4),
    ),
  );
}

PreferredSizeWidget _buildAuthAppBar(BuildContext context, String title) {
  return AppBar(
    systemOverlayStyle: SystemUiOverlayStyle.light,
    title: Text(
      title,
      style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
    ),
    backgroundColor: _kAppBarBg.withValues(alpha: 0.92),
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    leading: IconButton(
      icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 17, color: Colors.white),
      onPressed: () => Navigator.pop(context),
    ),
  );
}

// ==========================================
// 🔐 1. 登入畫面 (LoginScreen)
// ==========================================
class LoginScreen extends StatefulWidget {
  final VoidCallback onLoginSuccess;
  const LoginScreen({super.key, required this.onLoginSuccess});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with WidgetsBindingObserver {
  // 🎯 可在此自由微調公司 Logo 尺寸與距離卡片的高度
  static const String _kCompanyLogoAsset = 'assets/ftups_logo_white.png';
  static const double _kCompanyLogoHeight = 48.0;
  static const double _kLogoBottomSpacing = 25.0;

  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  bool rememberPassword = false;
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _isServerConnected = false;
  bool _isCheckingConnection = false;
  Timer? _heartbeatTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSavedCredentials();
    _initConnectivityWatch();
    _startHeartbeatCheck();
  }

  void _initConnectivityWatch() {
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen(
      (List<ConnectivityResult> results) {
        final bool hasInterface =
            results.any((r) => r != ConnectivityResult.none);
        if (!hasInterface) {
          // 開啟飛航或關閉所有網路介面時，立即切為紅燈斷線狀態
          if (_isServerConnected && mounted) {
            setState(() => _isServerConnected = false);
          }
        } else {
          // 網路介面恢復時，立即觸發一次真實雲端連線檢查
          _checkConnection();
        }
      },
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkConnection();
      Future.delayed(const Duration(seconds: 1), () {
        if (mounted) _startHeartbeatCheck();
      });
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _heartbeatTimer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySubscription?.cancel();
    _heartbeatTimer?.cancel();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _startHeartbeatCheck() {
    _heartbeatTimer?.cancel();
    _checkConnection();
    _heartbeatTimer =
        Timer.periodic(const Duration(seconds: 5), (_) => _checkConnection());
  }

  Future<void> _checkConnection() async {
    if (_isCheckingConnection) return;
    _isCheckingConnection = true;

    try {
      // 1. 先檢查作業系統網卡狀態（飛航模式 / Wi-Fi 與行動數據皆關閉時直接判定離線）
      final List<ConnectivityResult> netResults =
          await Connectivity().checkConnectivity();
      final bool hasInterface =
          netResults.any((r) => r != ConnectivityResult.none);

      if (!hasInterface) {
        if (_isServerConnected && mounted) {
          setState(() => _isServerConnected = false);
        }
        return;
      }

      // 2. 向 Supabase Auth 健康端點發送真實輕量請求，繞過本機 DNS 快取造成的假綠燈
      final Uri healthUri = Uri.parse('$supabaseUrl/auth/v1/health');
      final http.Response response = await http.get(
        healthUri,
        headers: {'apikey': supabaseAnonKey},
      ).timeout(const Duration(seconds: 3));

      final bool isReachable =
          response.statusCode >= 200 && response.statusCode < 500;
      if (_isServerConnected != isReachable && mounted) {
        setState(() => _isServerConnected = isReachable);
      }
    } catch (_) {
      if (_isServerConnected && mounted) {
        setState(() => _isServerConnected = false);
      }
    } finally {
      _isCheckingConnection = false;
    }
  }

  Future<void> _loadSavedCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      rememberPassword = prefs.getBool('remember_password') ?? false;
      if (rememberPassword) {
        _emailController.text = prefs.getString('saved_email') ?? '';
        _passwordController.text = prefs.getString('saved_password') ?? '';
      }
    });
  }

  Future<void> _handleLogin() async {
    // 若燈號目前為斷線，按下登入瞬間再即時重測一次，避免剛開回網路時誤擋
    if (!_isServerConnected) {
      await _checkConnection();
    }
    if (!_isServerConnected) {
      _showErrorDialog('目前無網路連線，請檢查您的 Wi-Fi 或行動網路設定。');
      return;
    }

    final String email = _emailController.text.trim();
    final String password = _passwordController.text.trim();
    if (email.isEmpty || password.isEmpty) {
      _showErrorDialog('請輸入電子郵件與密碼。');
      return;
    }

    setState(() => _isLoading = true);
    try {
      final AuthResponse res = await _supabase.auth.signInWithPassword(
        email: email,
        password: password,
      );

      if (res.session != null) {
        final String platform = kIsWeb ? '網頁版管理平台' : '手機APP';
        await logUserAction('登入', details: '使用者透過 $platform 成功登入');

        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('remember_password', rememberPassword);

        if (rememberPassword) {
          await prefs.setString('saved_email', email);
          await prefs.setString('saved_password', password);
        } else {
          await prefs.remove('saved_email');
          await prefs.remove('saved_password');
        }

        widget.onLoginSuccess();
      }
    } catch (error) {
      if (mounted) _showErrorDialog(_getFriendlyAuthError(error));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleForgotPassword() async {
    final TextEditingController resetEmailController =
        TextEditingController(text: _emailController.text.trim());

    final String? targetEmail = await showDialog<String>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (dialogCtx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: _kDialogBg.withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.lock_reset_rounded, color: _kAccentTeal, size: 22),
              SizedBox(width: 8),
              Text('重設密碼', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: TextField(
            controller: resetEmailController,
            style: const TextStyle(color: Colors.white, fontSize: 14),
            cursorColor: _kAccentTeal,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: '請輸入您註冊的電子郵件',
              labelStyle: TextStyle(color: Colors.white54, fontSize: 13),
              enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
              focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: _kAccentTeal)),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () {
                final String emailText = resetEmailController.text.trim();
                if (emailText.isEmpty) return;
                Navigator.pop(dialogCtx, emailText);
              },
              child: const Text('發送驗證碼', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    Future.delayed(const Duration(milliseconds: 350), resetEmailController.dispose);

    if (targetEmail != null && targetEmail.isNotEmpty && mounted) {
      _sendOtpAndShowVerificationDialog(targetEmail);
    }
  }

  Future<void> _sendOtpAndShowVerificationDialog(String email) async {
    try {
      await _supabase.auth.resetPasswordForEmail(email);
      if (!mounted) return;
      _showAuthSnackBar(context, '驗證碼已發送至您的信箱！');
    } catch (e) {
      if (!mounted) return;
      _showAuthSnackBar(context, '發送失敗，請確認信箱格式或稍後再試。', bgColor: Colors.redAccent);
      return;
    }

    final TextEditingController otpController = TextEditingController();
    bool isVerifying = false;

    final bool? verified = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (dialogCtx) => StatefulBuilder(
        builder: (stateCtx, setStateDialog) {
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: AlertDialog(
              backgroundColor: _kDialogBg.withValues(alpha: 0.94),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 1.2),
              ),
              title: const Text('輸入驗證碼', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '我們已寄送 8 位數驗證碼至\n$email',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: otpController,
                    style: const TextStyle(color: _kAccentTeal, letterSpacing: 8.0, fontSize: 22, fontWeight: FontWeight.bold),
                    cursorColor: _kAccentTeal,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    maxLength: 8,
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: '00000000',
                      hintStyle: TextStyle(color: Colors.white24, letterSpacing: 8.0),
                      enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                      focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: _kAccentTeal)),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isVerifying ? null : () => Navigator.pop(dialogCtx, false),
                  child: const Text('取消', style: TextStyle(color: Colors.white54)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _kPrimaryBtnTeal,
                    disabledBackgroundColor: Colors.white12,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    elevation: 0,
                  ),
                  onPressed: isVerifying
                      ? null
                      : () async {
                          final String token = otpController.text.trim();
                          if (token.length != 8) {
                            _showAuthSnackBar(context, '請輸入完整的 8 位數驗證碼', bgColor: Colors.orange.shade800);
                            return;
                          }

                          setStateDialog(() => isVerifying = true);

                          try {
                            await _supabase.auth.verifyOTP(
                              email: email,
                              token: token,
                              type: OtpType.recovery,
                            );
                            if (dialogCtx.mounted) Navigator.pop(dialogCtx, true);
                          } catch (e) {
                            if (mounted) {
                              _showAuthSnackBar(context, _getFriendlyAuthError(e), bgColor: Colors.redAccent);
                            }
                            if (stateCtx.mounted) setStateDialog(() => isVerifying = false);
                          }
                        },
                  child: isVerifying
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Text('驗證', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 350), otpController.dispose);

    if (verified == true && mounted) {
      _showUpdatePasswordDialog();
    }
  }

  Future<void> _showUpdatePasswordDialog() async {
    final TextEditingController newPasswordController = TextEditingController();
    final TextEditingController confirmPasswordController = TextEditingController();
    bool isUpdating = false;
    bool obscureNew = true;
    bool obscureConfirm = true;

    await showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (dialogCtx) => StatefulBuilder(
        builder: (stateCtx, setStateDialog) {
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: AlertDialog(
              backgroundColor: _kDialogBg.withValues(alpha: 0.94),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 1.2),
              ),
              title: const Text('設定全新密碼', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('驗證成功，請輸入您的新密碼', style: TextStyle(color: _kAccentTeal, fontSize: 13)),
                  const SizedBox(height: 18),
                  TextField(
                    controller: newPasswordController,
                    obscureText: obscureNew,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: _kAccentTeal,
                    decoration: InputDecoration(
                      labelText: '新密碼 (最少 6 個字元)',
                      labelStyle: const TextStyle(color: Colors.white54, fontSize: 13),
                      enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                      focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _kAccentTeal)),
                      suffixIcon: IconButton(
                        icon: Icon(obscureNew ? Icons.visibility_off_rounded : Icons.visibility_rounded, color: Colors.white54, size: 19),
                        onPressed: () => setStateDialog(() => obscureNew = !obscureNew),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: confirmPasswordController,
                    obscureText: obscureConfirm,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: _kAccentTeal,
                    decoration: InputDecoration(
                      labelText: '再次確認新密碼',
                      labelStyle: const TextStyle(color: Colors.white54, fontSize: 13),
                      enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                      focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _kAccentTeal)),
                      suffixIcon: IconButton(
                        icon: Icon(obscureConfirm ? Icons.visibility_off_rounded : Icons.visibility_rounded, color: Colors.white54, size: 19),
                        onPressed: () => setStateDialog(() => obscureConfirm = !obscureConfirm),
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isUpdating ? null : () => Navigator.pop(dialogCtx),
                  child: const Text('取消', style: TextStyle(color: Colors.white54)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _kPrimaryBtnTeal,
                    disabledBackgroundColor: Colors.white12,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    elevation: 0,
                  ),
                  onPressed: isUpdating
                      ? null
                      : () async {
                          final String p1 = newPasswordController.text.trim();
                          final String p2 = confirmPasswordController.text.trim();

                          if (p1.isEmpty || p2.isEmpty) {
                            _showAuthSnackBar(context, '密碼欄位不可為空', bgColor: Colors.orange.shade800);
                            return;
                          }
                          if (p1 != p2) {
                            _showAuthSnackBar(context, '兩次輸入的密碼不一致', bgColor: Colors.orange.shade800);
                            return;
                          }
                          if (p1.length < 6) {
                            _showAuthSnackBar(context, '密碼長度至少需要 6 個字元', bgColor: Colors.orange.shade800);
                            return;
                          }

                          setStateDialog(() => isUpdating = true);

                          try {
                            await _supabase.auth.updateUser(UserAttributes(password: p1));
                            if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                            if (mounted) {
                              _showAuthSnackBar(context, '密碼修改成功，請使用新密碼重新登入');
                            }
                            await _supabase.auth.signOut();
                          } catch (e) {
                            if (mounted) {
                              _showAuthSnackBar(context, _getFriendlyAuthError(e), bgColor: Colors.redAccent);
                            }
                            if (stateCtx.mounted) setStateDialog(() => isUpdating = false);
                          }
                        },
                  child: isUpdating
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Text('確認修改', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 350), () {
      newPasswordController.dispose();
      confirmPasswordController.dispose();
    });
  }

  void _showErrorDialog(String message) {
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (dialogCtx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: _kDialogBg.withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: _kAccentRed.withValues(alpha: 0.4), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.error_outline_rounded, color: _kAccentRed, size: 22),
              SizedBox(width: 8),
              Text('登入提示', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white)),
            ],
          ),
          content: Text(message, style: const TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('確定', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConnectionStatusLight() {
    final Color dotColor = _isServerConnected ? _kAccentGreen : _kAccentRed;
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 8.5,
          height: 8.5,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: dotColor,
            boxShadow: [
              BoxShadow(
                color: dotColor.withValues(alpha: 0.65),
                blurRadius: 6,
                spreadRadius: 1.5,
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          _isServerConnected ? '已連線' : '無法連線，請確認網路狀態',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: _isServerConnected ? Colors.white70 : _kAccentRed,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isWideScreen = context.useWideLayout;
    final Size screenSize = MediaQuery.sizeOf(context);
    // 🎯 移除原本往右偏移 24px 的補償，讓登入頁與載入頁統一對齊螢幕正中央
    const Offset centerCompensation = Offset.zero;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: MediaQuery.removePadding(
          context: context,
          removeLeft: true,
          removeRight: true,
          child: MediaQuery.removeViewPadding(
            context: context,
            removeLeft: true,
            removeRight: true,
            child: SizedBox(
              width: screenSize.width,
              height: screenSize.height,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // 1. 響應式儲能情境底圖
                  Positioned.fill(
                    child: Image.asset(
                      isWideScreen ? 'assets/web_login_bg.jpg' : 'assets/login_full_bg.png',
                      fit: BoxFit.cover,
                    ),
                  ),

                  // 2. 曜石黑暗角漸層遮罩，讓底圖與白色 Logo 及深色毛玻璃卡片完美融合
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            _kBgTop.withValues(alpha: 0.52),
                            _kBgBottom.withValues(alpha: 0.86),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // 3. 置中品牌 Logo ＋ 曜石黑毛玻璃登入主卡片 ＋ 底部連線狀態列
                  Positioned.fill(
                    child: SingleChildScrollView(
                      physics: const ClampingScrollPhysics(),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: screenSize.height,
                          minWidth: screenSize.width,
                        ),
                        child: IntrinsicHeight(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Spacer(),

                              // 🎯 Logo 與毛玻璃卡片共用同一組置中與偏移補償，確保中軸線 100% 對齊
                              Transform.translate(
                                offset: centerCompensation,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    // ─── 卡片上方懸浮「飛碟UPS」白色 Logo ───
                                    Container(
                                      decoration: BoxDecoration(
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black.withValues(alpha: 0.35),
                                            blurRadius: 16,
                                            offset: const Offset(0, 4),
                                          ),
                                        ],
                                      ),
                                      child: Image.asset(
                                        _kCompanyLogoAsset,
                                        height: _kCompanyLogoHeight,
                                        fit: BoxFit.contain,
                                        filterQuality: FilterQuality.high,
                                      ),
                                    ),

                                    const SizedBox(height: _kLogoBottomSpacing),

                                    // ─── 曜石黑毛玻璃登入卡片 ───
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 24.0),
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 400),
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(22),
                                          child: BackdropFilter(
                                            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 28.0),
                                              decoration: BoxDecoration(
                                                color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
                                                borderRadius: BorderRadius.circular(22),
                                                border: Border.all(
                                                  color: Colors.white.withValues(alpha: _kCardBorderOpacity),
                                                  width: 1.2,
                                                ),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: Colors.black.withValues(alpha: 0.45),
                                                    blurRadius: 24,
                                                    offset: const Offset(0, 8),
                                                  ),
                                                ],
                                              ),
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                                children: [
                                                  const Text(
                                                    'FTESS Home',
                                                    textAlign: TextAlign.center,
                                                    style: TextStyle(
                                                      fontSize: 27,
                                                      fontWeight: FontWeight.bold,
                                                      color: Colors.white,
                                                      letterSpacing: 1.2,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 24),
                                                  TextField(
                                                    controller: _emailController,
                                                    keyboardType: TextInputType.emailAddress,
                                                    textInputAction: TextInputAction.next,
                                                    style: const TextStyle(fontSize: 14, color: Colors.white),
                                                    cursorColor: _kAccentTeal,
                                                    decoration: _obsidianInputDecoration(
                                                      label: '電子郵件 (Email)',
                                                      prefixIcon: Icons.email_outlined,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 16),
                                                  TextField(
                                                    controller: _passwordController,
                                                    obscureText: _obscurePassword,
                                                    textInputAction: TextInputAction.done,
                                                    onSubmitted: (_) {
                                                      if (!_isLoading) _handleLogin();
                                                    },
                                                    style: const TextStyle(fontSize: 14, color: Colors.white),
                                                    cursorColor: _kAccentTeal,
                                                    decoration: _obsidianInputDecoration(
                                                      label: '密碼',
                                                      prefixIcon: Icons.lock_outline_rounded,
                                                      suffixIcon: IconButton(
                                                        icon: Icon(
                                                          _obscurePassword
                                                              ? Icons.visibility_off_rounded
                                                              : Icons.visibility_rounded,
                                                          size: 19,
                                                          color: Colors.white54,
                                                        ),
                                                        onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(height: 10),
                                                  Row(
                                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                                    children: [
                                                      GestureDetector(
                                                        behavior: HitTestBehavior.opaque,
                                                        onTap: () => setState(() => rememberPassword = !rememberPassword),
                                                        child: Row(
                                                          mainAxisSize: MainAxisSize.min,
                                                          children: [
                                                            SizedBox(
                                                              width: 22,
                                                              height: 22,
                                                              child: Checkbox(
                                                                value: rememberPassword,
                                                                activeColor: _kAccentTeal,
                                                                checkColor: Colors.black,
                                                                side: const BorderSide(color: Colors.white54, width: 1.4),
                                                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                                                onChanged: (value) => setState(() => rememberPassword = value ?? false),
                                                              ),
                                                            ),
                                                            const SizedBox(width: 8),
                                                            const Text('記住密碼', style: TextStyle(color: Colors.white70, fontSize: 12.5)),
                                                          ],
                                                        ),
                                                      ),
                                                      TextButton(
                                                        style: TextButton.styleFrom(
                                                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                                                          minimumSize: Size.zero,
                                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                                        ),
                                                        onPressed: _handleForgotPassword,
                                                        child: const Text(
                                                          '忘記密碼？',
                                                          style: TextStyle(
                                                            color: _kAccentTeal,
                                                            fontSize: 12.5,
                                                            fontWeight: FontWeight.w600,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 22),
                                                  ElevatedButton(
                                                    style: ElevatedButton.styleFrom(
                                                      backgroundColor: _kPrimaryBtnTeal,
                                                      disabledBackgroundColor: Colors.white12,
                                                      foregroundColor: Colors.white,
                                                      padding: const EdgeInsets.symmetric(vertical: 14),
                                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                                      elevation: 0,
                                                    ),
                                                    onPressed: _isLoading ? null : _handleLogin,
                                                    child: _isLoading
                                                        ? const SizedBox(
                                                            height: 18,
                                                            width: 18,
                                                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                                          )
                                                        : const Text('登入', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                                                  ),
                                                  const SizedBox(height: 12),
                                                  OutlinedButton(
                                                    style: OutlinedButton.styleFrom(
                                                      padding: const EdgeInsets.symmetric(vertical: 14),
                                                      foregroundColor: _kAccentTeal,
                                                      side: BorderSide(color: _kAccentTeal.withValues(alpha: 0.55), width: 1.2),
                                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                                    ),
                                                    onPressed: () {
                                                      Navigator.push(
                                                        context,
                                                        MaterialPageRoute(builder: (_) => const RegisterScreen()),
                                                      );
                                                    },
                                                    child: const Text('註冊新帳號', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold)),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              const Spacer(),

                              Transform.translate(
                                offset: centerCompensation,
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 24.0),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(20),
                                    child: BackdropFilter(
                                      filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: _kDarkCardBg.withValues(alpha: _kCardOpacity * 0.92),
                                          borderRadius: BorderRadius.circular(20),
                                          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                                        ),
                                        child: _buildConnectionStatusLight(),
                                      ),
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ==========================================
// 📝 2. 註冊帳號畫面 (RegisterScreen)
// ==========================================
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController = TextEditingController();

  bool _agreeTerms = false;
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _handleRegister() async {
    final String email = _emailController.text.trim();
    final String password = _passwordController.text.trim();
    final String confirmPassword = _confirmPasswordController.text.trim();

    if (email.isEmpty || password.isEmpty || confirmPassword.isEmpty) {
      _showAuthSnackBar(context, '請填寫所有欄位', bgColor: Colors.orange.shade800);
      return;
    }
    if (password != confirmPassword) {
      _showAuthSnackBar(context, '兩次輸入的密碼不一致', bgColor: Colors.orange.shade800);
      return;
    }
    if (password.length < 6) {
      _showAuthSnackBar(context, '密碼長度至少需要 6 個字元', bgColor: Colors.orange.shade800);
      return;
    }
    if (!_agreeTerms) {
      _showAuthSnackBar(context, '請先閱讀並勾選同意使用者服務條款', bgColor: Colors.orange.shade800);
      return;
    }

    setState(() => _isLoading = true);
    try {
      await Supabase.instance.client.auth.signUp(email: email, password: password);
      if (!mounted) return;

      showDialog(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: 0.6),
        builder: (dialogCtx) => BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: AlertDialog(
            backgroundColor: _kDialogBg.withValues(alpha: 0.94),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 1.2),
            ),
            title: const Row(
              children: [
                Icon(Icons.mark_email_read_rounded, color: _kAccentTeal, size: 22),
                SizedBox(width: 8),
                Text('註冊成功', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: _kAccentTeal)),
              ],
            ),
            content: Text(
              '驗證郵件已發送至 $email。\n請前往信箱點擊驗證連結以啟用您的帳號。',
              style: const TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.55),
            ),
            actions: [
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kPrimaryBtnTeal,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  elevation: 0,
                ),
                onPressed: () {
                  Navigator.pop(dialogCtx);
                  Navigator.pop(context);
                },
                child: const Text('回到登入頁面', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        _showAuthSnackBar(context, _getFriendlyAuthError(error), bgColor: Colors.redAccent);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _buildAuthAppBar(context, '註冊新帳號'),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20.0),
                  child: Container(
                    padding: const EdgeInsets.all(24.0),
                    decoration: BoxDecoration(
                      color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white.withValues(alpha: _kCardBorderOpacity)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.35),
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          '建立您的 FTESS Home 帳戶',
                          style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          '請填寫下方資訊，完成後系統將寄送啟用信至您的電子信箱。',
                          style: TextStyle(color: Colors.white54, fontSize: 12.5, height: 1.4),
                        ),
                        const SizedBox(height: 24),
                        TextField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          textInputAction: TextInputAction.next,
                          style: const TextStyle(color: Colors.white, fontSize: 14),
                          cursorColor: _kAccentTeal,
                          decoration: _obsidianInputDecoration(
                            label: '電子郵件 (Email)',
                            prefixIcon: Icons.email_outlined,
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          textInputAction: TextInputAction.next,
                          style: const TextStyle(color: Colors.white, fontSize: 14),
                          cursorColor: _kAccentTeal,
                          decoration: _obsidianInputDecoration(
                            label: '設定密碼 (最少 6 個字元)',
                            prefixIcon: Icons.lock_outline_rounded,
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscurePassword ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                                size: 19,
                                color: Colors.white54,
                              ),
                              onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _confirmPasswordController,
                          obscureText: _obscureConfirmPassword,
                          textInputAction: TextInputAction.done,
                          style: const TextStyle(color: Colors.white, fontSize: 14),
                          cursorColor: _kAccentTeal,
                          decoration: _obsidianInputDecoration(
                            label: '再次確認密碼',
                            prefixIcon: Icons.verified_user_outlined,
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureConfirmPassword ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                                size: 19,
                                color: Colors.white54,
                              ),
                              onPressed: () => setState(() => _obscureConfirmPassword = !_obscureConfirmPassword),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            SizedBox(
                              width: 22,
                              height: 22,
                              child: Checkbox(
                                value: _agreeTerms,
                                activeColor: _kAccentTeal,
                                checkColor: Colors.black,
                                side: const BorderSide(color: Colors.white54, width: 1.4),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                onChanged: (value) => setState(() => _agreeTerms = value ?? false),
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () => setState(() => _agreeTerms = !_agreeTerms),
                              child: const Text('我已閱讀並同意 ', style: TextStyle(fontSize: 13, color: Colors.white70)),
                            ),
                            GestureDetector(
                              onTap: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => const TermsScreen()),
                                );
                              },
                              child: const Text(
                                '使用者服務條款',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _kAccentTeal,
                                  fontWeight: FontWeight.bold,
                                  decoration: TextDecoration.underline,
                                  decorationColor: _kAccentTeal,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _kPrimaryBtnTeal,
                            disabledBackgroundColor: Colors.white12,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            elevation: 0,
                          ),
                          onPressed: _isLoading ? null : _handleRegister,
                          child: _isLoading
                              ? const SizedBox(
                                  height: 18,
                                  width: 18,
                                  child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                )
                              : const Text('註冊帳號', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ==========================================
// 📜 3. 服務條款畫面 (TermsScreen)
// ==========================================
class TermsScreen extends StatefulWidget {
  const TermsScreen({super.key});

  @override
  State<TermsScreen> createState() => _TermsScreenState();
}

class _TermsScreenState extends State<TermsScreen> {
  late final Future<String> _termsFuture;

  @override
  void initState() {
    super.initState();
    _termsFuture = _loadTermsText();
  }

  Future<String> _loadTermsText() async {
    try {
      return await rootBundle.loadString('assets/terms.txt');
    } catch (_) {
      return '無法載入條款檔案，請確認 assets/terms.txt 是否正確放置。';
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _buildAuthAppBar(context, '使用者服務與隱私權條款'),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: FutureBuilder<String>(
              future: _termsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator(color: _kAccentTeal));
                }
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20.0),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20.0),
                        decoration: BoxDecoration(
                          color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white.withValues(alpha: _kCardBorderOpacity)),
                        ),
                        child: Text(
                          snapshot.data ?? '',
                          style: const TextStyle(fontSize: 13.5, color: Colors.white70, height: 1.65),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}