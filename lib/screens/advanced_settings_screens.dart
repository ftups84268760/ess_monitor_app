import 'dart:async';
import 'dart:ui';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/audit_logger.dart';
import 'dashboard/dtu_replacement_screen.dart';
import 'dtu_connection_status_dialog.dart';

// 🎯 單層 typedef 別名，徹底避免瀏覽器複製貼上時雙層角括號被吞掉
typedef ConnectivityList = List<ConnectivityResult>;
typedef NullableMqttMsg = MqttMessage?;
typedef ReceivedMqttItem = MqttReceivedMessage<NullableMqttMsg>;
typedef MqttMsgBatch = List<ReceivedMqttItem>;
typedef _AdminMap = Map<String, dynamic>;
typedef _AdminMapList = List<_AdminMap>;
typedef _AdminAuthSub = StreamSubscription<AuthState>;

const Color _kBgTop = Color(0xFF0A0E14);
const Color _kBgBottom = Color(0xFF030406);
const Color _kAppBarBg = Color(0xFF0F141C);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kInputFillBg = Color(0xFF141A23);
const Color _kAccentTeal = Color(0xFF2DD4BF);
const Color _kPrimaryBtnTeal = Color(0xFF0D9488);
const Color _kAccentAmber = Color(0xFFFBBF24);
const Color _kAccentBlue = Color(0xFF60A5FA);
const Color _kAccentRed = Color(0xFFF87171);
const double _kCardOpacity = 0.78;
const double _kCardBorderOpacity = 0.14;

String _getFriendlyErrorMsg(dynamic e) {
  final String errorMsg = e.toString();
  debugPrint('🔒 [AdvancedSettings Error]: $errorMsg');

  if (errorMsg.contains('SocketException') ||
      errorMsg.contains('Failed host lookup') ||
      errorMsg.contains('ClientException') ||
      errorMsg.contains('TimeoutException')) {
    return '無法連線至雲端伺服器，請檢查您的網路狀態。';
  }
  if (errorMsg.contains('RLS_BLOCKED') ||
      errorMsg.contains('PGRST116') ||
      errorMsg.contains('42501') ||
      errorMsg.contains('permission denied')) {
    return '資料庫儲存受限：請確認帳號擁有該設備之寫入授權。';
  }
  if (errorMsg.contains('DEVICE_CMD_FAILED')) {
    return '雲端派發指令至逆變器失敗，請確認設備連線狀態。';
  }
  return '發生系統連線異常，請稍後再試。';
}

void _showAdvSnackBar(
  BuildContext context,
  String msg, {
  Color bgColor = _kPrimaryBtnTeal,
  int durationMs = 1500,
}) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(
          msg,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        backgroundColor: bgColor,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: Duration(milliseconds: durationMs),
      ),
    );
}

BoxDecoration _obsidianCardDecoration({
  double radius = 16,
  double opacity = _kCardOpacity,
}) {
  return BoxDecoration(
    color: _kDarkCardBg.withValues(alpha: opacity),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: Colors.white.withValues(alpha: _kCardBorderOpacity),
    ),
    boxShadow: [
      BoxShadow(
        color: Colors.black.withValues(alpha: 0.35),
        blurRadius: 14,
        offset: const Offset(0, 4),
      ),
    ],
  );
}

PreferredSizeWidget _buildAdvAppBar(
  BuildContext context,
  String title, {
  bool transparent = false,
  bool centerTitle = false,
}) {
  return AppBar(
    systemOverlayStyle: SystemUiOverlayStyle.light,
    centerTitle: centerTitle,
    title: Text(
      title,
      style: const TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.bold,
        color: Colors.white,
      ),
    ),
    backgroundColor:
        transparent ? Colors.transparent : _kAppBarBg.withValues(alpha: 0.92),
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    leading: IconButton(
      icon: const Icon(
        Icons.arrow_back_ios_new_rounded,
        size: 17,
        color: Colors.white,
      ),
      onPressed: () => Navigator.pop(context),
    ),
  );
}

// ==========================================
// 1. 管理員權限設定 (AdminPromotionScreen) — 嚴格限定 root 存取
// ==========================================
class AdminPromotionScreen extends StatefulWidget {
  const AdminPromotionScreen({super.key});

  @override
  State<AdminPromotionScreen> createState() => _AdminPromotionScreenState();
}

class _AdminPromotionScreenState extends State<AdminPromotionScreen> {
  final TextEditingController _emailController = TextEditingController();

  bool _isCheckingRole = true;
  bool _isVerifiedRoot = false;
  bool _isLoadingList = true;
  bool _isProcessing = false;
  bool _isClosingOnSignOut = false;

  _AdminMapList _adminList = [];
  _AdminAuthSub? _authSubscription;

  SupabaseClient get _supabase => Supabase.instance.client;

  String get _currentLoginEmail =>
      (_supabase.auth.currentUser?.email ?? '').trim().toLowerCase();

  String get _currentLoginUid => _supabase.auth.currentUser?.id ?? '';

  @override
  void initState() {
    super.initState();
    _authSubscription = _supabase.auth.onAuthStateChange.listen((AuthState data) {
      if (data.event == AuthChangeEvent.signedOut || data.session == null) {
        if (_isClosingOnSignOut || !mounted) return;
        _isClosingOnSignOut = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        });
      }
    });
    _verifyRootAndLoadList();
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _verifyRootAndLoadList() async {
    try {
      final User? user = _supabase.auth.currentUser;
      if (user == null) {
        if (mounted) {
          setState(() {
            _isCheckingRole = false;
            _isVerifiedRoot = false;
            _isLoadingList = false;
          });
        }
        return;
      }

      final _AdminMap? profile = await _supabase
          .from('profiles')
          .select('role')
          .eq('id', user.id)
          .maybeSingle();

      final bool isRoot =
          (profile?['role'] ?? '').toString() == '系統管理員(root)';

      if (!mounted) return;
      setState(() {
        _isCheckingRole = false;
        _isVerifiedRoot = isRoot;
      });

      if (isRoot) {
        await _loadAdmins();
      } else {
        setState(() => _isLoadingList = false);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isCheckingRole = false;
          _isVerifiedRoot = false;
          _isLoadingList = false;
        });
        _showAdvSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
      }
    }
  }

  Future<void> _loadAdmins({bool silent = false}) async {
    if (!_isVerifiedRoot) return;
    if (!silent && mounted) {
      setState(() => _isLoadingList = true);
    }

    try {
      final dynamic res = await _supabase.rpc('get_admin_users');
      if (!mounted) return;
      if (res is List) {
        setState(() {
          _adminList = res
              .map((dynamic e) => _AdminMap.from(e as Map))
              .toList();
          _isLoadingList = false;
        });
      } else {
        setState(() => _isLoadingList = false);
      }
    } catch (e) {
      debugPrint('手機版讀取管理員清單失敗: $e');
      if (mounted) {
        setState(() => _isLoadingList = false);
        _showAdvSnackBar(
          context,
          '讀取管理員列表失敗：${_getFriendlyErrorMsg(e)}',
          bgColor: Colors.redAccent,
        );
      }
    }
  }

  Future<bool> _showDarkConfirmDialog({
    required IconData icon,
    required Color accentColor,
    required String title,
    required String content,
    required String confirmText,
  }) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogCtx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: accentColor.withValues(alpha: 0.45),
              width: 1.2,
            ),
          ),
          title: Row(
            children: [
              Icon(icon, color: accentColor, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15.5,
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
              color: Colors.white70,
              fontSize: 13.5,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text(
                '取消',
                style: TextStyle(color: Colors.white54),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: accentColor,
                foregroundColor:
                    accentColor == _kAccentAmber ? Colors.black87 : Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: Text(
                confirmText,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
    return confirmed == true;
  }

  // 動作 A：新增一般系統管理員 / 撤銷管理員降回一般使用者
  Future<void> _changeAdminRole(bool makeAdmin, {String? targetEmail}) async {
    if (!_isVerifiedRoot || _isProcessing) return;

    final String email = (targetEmail ?? _emailController.text).trim();
    if (email.isEmpty) {
      _showAdvSnackBar(context, '請輸入欲設定的帳號信箱', bgColor: Colors.orange.shade800);
      return;
    }

    if (!makeAdmin && email.toLowerCase() == _currentLoginEmail) {
      _showAdvSnackBar(
        context,
        '安全限制：無法撤銷或降級自己的帳號權限',
        bgColor: Colors.redAccent,
      );
      return;
    }

    if (!makeAdmin) {
      final bool ok = await _showDarkConfirmDialog(
        icon: Icons.warning_amber_rounded,
        accentColor: Colors.redAccent,
        title: '撤銷管理員權限確認',
        content: '確定要將 $email 降級為「一般使用者」嗎？\n對方將立即失去全系統設備的檢視與操作權限。',
        confirmText: '確定撤銷',
      );
      if (!ok) return;
    }

    setState(() => _isProcessing = true);

    try {
      final String rpcName = makeAdmin
          ? 'promote_to_admin_by_email'
          : 'demote_from_admin_by_email';
      final dynamic response = await _supabase.rpc(
        rpcName,
        params: {'target_email': email},
      );

      if (!mounted) return;

      if (response['success'] == true) {
        await logUserAction(
          '權限變動',
          details: '將帳號 $email ${makeAdmin ? '升級為系統管理員' : '降級為一般使用者'}',
        );
        if (!mounted) return; // 🎯 補上這行檢查，或下方改用 FocusManager，Linter 警示立即消失
        if (targetEmail == null) {
          _emailController.clear();
          FocusManager.instance.primaryFocus?.unfocus();
        }
        await _loadAdmins(silent: true);
        if (mounted) {
          _showAdvSnackBar(context, response['message'].toString());
        }
      } else {
        _showAdvSnackBar(
          context,
          response['message'].toString(),
          bgColor: Colors.redAccent,
        );
      }
    } catch (e) {
      if (mounted) {
        _showAdvSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // 🎯 動作 B：系統管理員 ⇄ 系統管理員(root) 雙向升降級（嚴格禁止自我降級）
  Future<void> _changeRootRole({
    required String targetEmail,
    required bool makeRoot,
  }) async {
    if (!_isVerifiedRoot || _isProcessing) return;

    final String cleanEmail = targetEmail.trim();
    if (cleanEmail.isEmpty) return;

    if (!makeRoot && cleanEmail.toLowerCase() == _currentLoginEmail) {
      _showAdvSnackBar(
        context,
        '安全限制：您無法將自己的帳號降級！',
        bgColor: Colors.redAccent,
      );
      return;
    }

    final bool ok = await _showDarkConfirmDialog(
      icon: makeRoot
          ? Icons.security_rounded
          : Icons.person_remove_alt_1_rounded,
      accentColor: makeRoot ? Colors.deepOrangeAccent : _kAccentAmber,
      title: makeRoot ? '升級為 root 最高權限' : '撤銷 root 權限確認',
      content: makeRoot
          ? '確定要將「$cleanEmail」由系統管理員升級為「系統管理員(root)」嗎？\n\n升級後，該帳號將擁有指派管理員、強制移轉設備與跨設備修改參數等最高權限。'
          : '確定要撤銷「$cleanEmail」的 root 身分，並降級為一般「系統管理員」嗎？\n\n降級後，對方仍可檢視全站設備與連線狀況，但無法再管理權限或強制移轉設備。',
      confirmText: makeRoot ? '確定升級' : '確定降級',
    );

    if (!ok) return;

    setState(() => _isProcessing = true);

    try {
      final dynamic response = await _supabase.rpc(
        'change_root_role_by_email',
        params: {
          'target_email': cleanEmail,
          'make_root': makeRoot,
        },
      );

      if (!mounted) return;

      if (response['success'] == true) {
        await logUserAction(
          '權限變動',
          details: makeRoot
              ? '將系統管理員 $cleanEmail 升級為「系統管理員(root)」'
              : '撤銷 $cleanEmail 的 root 權限，降級為「系統管理員」',
        );
        await _loadAdmins(silent: true);
        if (mounted) {
          _showAdvSnackBar(context, response['message'].toString());
        }
      } else {
        _showAdvSnackBar(
          context,
          response['message'].toString(),
          bgColor: Colors.redAccent,
        );
      }
    } catch (e) {
      if (mounted) {
        _showAdvSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Widget _buildAdminItemCard(_AdminMap admin) {
    final String email = (admin['email'] ?? '').toString();
    final String uid = (admin['id'] ?? '').toString();
    final String role = (admin['role'] ?? '系統管理員').toString();
    final bool isTargetRoot = role == '系統管理員(root)';
    final bool isSelf =
        (email.toLowerCase() == _currentLoginEmail &&
            _currentLoginEmail.isNotEmpty) ||
        (uid == _currentLoginUid && _currentLoginUid.isNotEmpty);

    final Color roleColor = isTargetRoot ? _kAccentRed : _kAccentBlue;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isTargetRoot
              ? _kAccentRed.withValues(alpha: 0.32)
              : Colors.white.withValues(alpha: _kCardBorderOpacity),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: roleColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  isTargetRoot
                      ? Icons.shield_rounded
                      : Icons.admin_panel_settings_rounded,
                  color: roleColor,
                  size: 19,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            email,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 13.5,
                            ),
                          ),
                        ),
                        if (isTargetRoot) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: _kAccentRed.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: _kAccentRed.withValues(alpha: 0.45),
                              ),
                            ),
                            child: const Text(
                              'ROOT',
                              style: TextStyle(
                                color: _kAccentRed,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      role,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: isTargetRoot
                            ? const Color(0xFFFCA5A5)
                            : Colors.white54,
                        fontWeight:
                            isTargetRoot ? FontWeight.w600 : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
              if (isSelf)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 12,
                        color: Colors.white54,
                      ),
                      SizedBox(width: 4),
                      Text(
                        '目前帳號 (本人)',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),

          // 非本人帳號才顯示底部操作按鈕列（支援窄螢幕不擠壓折行）
          if (!isSelf) ...[
            const SizedBox(height: 10),
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
            const SizedBox(height: 9),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: isTargetRoot
                  ? [
                      OutlinedButton.icon(
                        icon: const Icon(
                          Icons.arrow_downward_rounded,
                          size: 14,
                        ),
                        label: const Text(
                          '降級為管理員',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _kAccentAmber,
                          side: BorderSide(
                            color: _kAccentAmber.withValues(alpha: 0.55),
                          ),
                          backgroundColor:
                              _kAccentAmber.withValues(alpha: 0.08),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(7),
                          ),
                        ),
                        onPressed: _isProcessing
                            ? null
                            : () => _changeRootRole(
                                  targetEmail: email,
                                  makeRoot: false,
                                ),
                      ),
                    ]
                  : [
                      OutlinedButton.icon(
                        icon: const Icon(
                          Icons.arrow_upward_rounded,
                          size: 14,
                        ),
                        label: const Text(
                          '升級為 root',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFFB923C),
                          side: BorderSide(
                            color: const Color(0xFFFB923C)
                                .withValues(alpha: 0.55),
                          ),
                          backgroundColor:
                              const Color(0xFFFB923C).withValues(alpha: 0.08),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(7),
                          ),
                        ),
                        onPressed: _isProcessing
                            ? null
                            : () => _changeRootRole(
                                  targetEmail: email,
                                  makeRoot: true,
                                ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        icon: const Icon(
                          Icons.remove_moderator_rounded,
                          size: 14,
                        ),
                        label: const Text(
                          '撤銷權限',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _kAccentRed,
                          side: BorderSide(
                            color: _kAccentRed.withValues(alpha: 0.50),
                          ),
                          backgroundColor:
                              _kAccentRed.withValues(alpha: 0.08),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(7),
                          ),
                        ),
                        onPressed: _isProcessing
                            ? null
                            : () => _changeAdminRole(
                                  false,
                                  targetEmail: email,
                                ),
                      ),
                    ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.light,
          title: const Text(
            '管理員權限管理',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          backgroundColor: _kAppBarBg.withValues(alpha: 0.92),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 17,
              color: Colors.white,
            ),
            onPressed: () => Navigator.pop(context),
          ),
          actions: [
            if (_isVerifiedRoot)
              IconButton(
                tooltip: '重新整理',
                icon: _isLoadingList
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          color: _kAccentTeal,
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(
                        Icons.refresh_rounded,
                        color: _kAccentTeal,
                        size: 20,
                      ),
                onPressed: _isLoadingList ? null : () => _loadAdmins(),
              ),
            const SizedBox(width: 4),
          ],
        ),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: SafeArea(
            child: _isCheckingRole
                ? const Center(
                    child: CircularProgressIndicator(color: _kAccentTeal),
                  )
                : !_isVerifiedRoot
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: Container(
                            padding: const EdgeInsets.all(22),
                            decoration: _obsidianCardDecoration(radius: 16),
                            child: const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.gpp_bad_rounded,
                                  color: _kAccentRed,
                                  size: 42,
                                ),
                                SizedBox(height: 10),
                                Text(
                                  '僅限系統管理員(root)存取',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: RefreshIndicator(
                            color: _kAccentTeal,
                            backgroundColor: _kDarkCardBg,
                            onRefresh: () => _loadAdmins(silent: true),
                            child: ListView(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 14, 16, 28),
                              children: [
                                // 1. 權限說明提示卡
                                Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: _kAccentRed.withValues(alpha: 0.10),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color:
                                          _kAccentRed.withValues(alpha: 0.30),
                                    ),
                                  ),
                                  child: const Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        Icons.shield_outlined,
                                        color: _kAccentRed,
                                        size: 20,
                                      ),
                                      SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          '• 輸入一般使用者信箱可設為「系統管理員」。\n'
                                          '• 下方列表可將管理員升級為「系統管理員(root)」或降級（本人帳號無法自我降級）。',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFFFCA5A5),
                                            height: 1.48,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 16),

                                // 2. 新增一般系統管理員卡片
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration:
                                      _obsidianCardDecoration(radius: 16),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      const Text(
                                        '新增系統管理員',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: TextField(
                                              controller: _emailController,
                                              keyboardType:
                                                  TextInputType.emailAddress,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 13.5,
                                              ),
                                              cursorColor: _kAccentTeal,
                                              onSubmitted: (_) =>
                                                  _changeAdminRole(true),
                                              decoration: InputDecoration(
                                                hintText: '輸入註冊信箱...',
                                                hintStyle: const TextStyle(
                                                  color: Colors.white38,
                                                  fontSize: 13,
                                                ),
                                                prefixIcon: const Icon(
                                                  Icons.email_outlined,
                                                  color: _kAccentTeal,
                                                  size: 18,
                                                ),
                                                isDense: true,
                                                contentPadding:
                                                    const EdgeInsets.symmetric(
                                                  vertical: 12,
                                                  horizontal: 12,
                                                ),
                                                filled: true,
                                                fillColor: _kInputFillBg,
                                                enabledBorder:
                                                    OutlineInputBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(11),
                                                  borderSide: BorderSide(
                                                    color: Colors.white
                                                        .withValues(
                                                          alpha: 0.14,
                                                        ),
                                                  ),
                                                ),
                                                focusedBorder:
                                                    OutlineInputBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(11),
                                                  borderSide: const BorderSide(
                                                    color: _kAccentTeal,
                                                    width: 1.4,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          SizedBox(
                                            height: 43,
                                            child: ElevatedButton(
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor:
                                                    _kPrimaryBtnTeal,
                                                disabledBackgroundColor:
                                                    Colors.white12,
                                                foregroundColor: Colors.white,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 16,
                                                ),
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(11),
                                                ),
                                                elevation: 0,
                                              ),
                                              onPressed: _isProcessing
                                                  ? null
                                                  : () =>
                                                      _changeAdminRole(true),
                                              child: _isProcessing
                                                  ? const SizedBox(
                                                      width: 16,
                                                      height: 16,
                                                      child:
                                                          CircularProgressIndicator(
                                                        color: Colors.white,
                                                        strokeWidth: 2,
                                                      ),
                                                    )
                                                  : const Text(
                                                      '設為管理員',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 13,
                                                      ),
                                                    ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 20),

                                // 3. 目前管理員列表標題
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 4,
                                    bottom: 10,
                                  ),
                                  child: Row(
                                    children: [
                                      const Text(
                                        '目前管理員列表',
                                        style: TextStyle(
                                          color: Colors.white70,
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '(${_adminList.length})',
                                        style: const TextStyle(
                                          color: _kAccentTeal,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                // 4. 管理員卡片清單
                                if (_isLoadingList)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 40),
                                    child: Center(
                                      child: CircularProgressIndicator(
                                        color: _kAccentTeal,
                                      ),
                                    ),
                                  )
                                else if (_adminList.isEmpty)
                                  Container(
                                    padding: const EdgeInsets.all(24),
                                    decoration:
                                        _obsidianCardDecoration(radius: 14),
                                    child: const Center(
                                      child: Text(
                                        '目前無任何系統管理員紀錄',
                                        style: TextStyle(
                                          color: Colors.white38,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  ..._adminList.map(_buildAdminItemCard),
                              ],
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
// 2. 設備進階設定選單 (DeviceAdvancedSettingsScreen)
// ==========================================
class DeviceAdvancedSettingsScreen extends StatelessWidget {
  final String deviceDbId;
  final String inverterSn;
  final bool isRootOrOwner;
  final bool isRoot;
  final bool isAdmin;

  const DeviceAdvancedSettingsScreen({
    super.key,
    required this.deviceDbId,
    required this.inverterSn,
    required this.isRootOrOwner,
    this.isRoot = false,
    this.isAdmin = false,
  });

  Future<void> _promptDtuPassword(BuildContext parentContext) async {
    final TextEditingController pwdController = TextEditingController();
    bool isPasswordVisible = false;

    final String? submittedPwd = await showDialog<String>(
      context: parentContext,
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext stateContext, StateSetter setState) {
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: AlertDialog(
              backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.92),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: Colors.white.withValues(alpha: 0.18),
                  width: 1.2,
                ),
              ),
              title: const Row(
                children: [
                  Icon(Icons.lock_outline_rounded, color: _kAccentTeal, size: 20),
                  SizedBox(width: 8),
                  Text(
                    '需要密碼授權',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
              content: TextField(
                controller: pwdController,
                obscureText: !isPasswordVisible,
                style: const TextStyle(color: Colors.white),
                cursorColor: _kAccentTeal,
                onSubmitted: (String val) => Navigator.pop(dialogContext, val),
                decoration: InputDecoration(
                  hintText: '請輸入通訊模組更換密碼',
                  hintStyle: const TextStyle(color: Colors.white54, fontSize: 13),
                  enabledBorder: const UnderlineInputBorder(
                    borderSide: BorderSide(color: Colors.white24),
                  ),
                  focusedBorder: const UnderlineInputBorder(
                    borderSide: BorderSide(color: _kAccentTeal),
                  ),
                  suffixIcon: IconButton(
                    icon: Icon(
                      isPasswordVisible
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                      color: Colors.white54,
                    ),
                    onPressed: () =>
                        setState(() => isPasswordVisible = !isPasswordVisible),
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text(
                    '取消',
                    style: TextStyle(color: Colors.white54),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      Navigator.pop(dialogContext, pwdController.text),
                  child: const Text(
                    '確認執行',
                    style: TextStyle(
                      color: _kAccentTeal,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 350), pwdController.dispose);

    if (submittedPwd == null || !parentContext.mounted) return;

    if (submittedPwd == 'ftups84268760') {
      Navigator.push(
        parentContext,
        MaterialPageRoute(
          builder: (_) => DtuReplacementScreen(
            deviceDbId: deviceDbId,
            inverterSn: inverterSn,
          ),
        ),
      );
    } else {
      _showAdvSnackBar(
        parentContext,
        '授權密碼錯誤，拒絕存取！',
        bgColor: Colors.redAccent,
      );
    }
  }

  Future<void> _promptTransferDevice(BuildContext parentContext) async {
    final TextEditingController emailController = TextEditingController();
    bool isProcessing = false;

    await showDialog(
      context: parentContext,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext stateContext, StateSetter setState) {
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: AlertDialog(
              backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: Colors.white.withValues(alpha: 0.18),
                  width: 1.2,
                ),
              ),
              title: const Row(
                children: [
                  Icon(Icons.send_to_mobile_rounded, color: _kAccentAmber),
                  SizedBox(width: 8),
                  Text(
                    '設備移轉',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '請輸入接收者的註冊帳號 (電子郵件)，系統將產生一組 6 位數接收碼。',
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.white70,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: emailController,
                    keyboardType: TextInputType.emailAddress,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: _kAccentAmber,
                    decoration: const InputDecoration(
                      labelText: '接收者帳號 (電子郵件)',
                      labelStyle: TextStyle(color: Colors.white54, fontSize: 13),
                      enabledBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: Colors.white24),
                      ),
                      focusedBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: _kAccentAmber),
                      ),
                      prefixIcon: Icon(
                        Icons.email_outlined,
                        color: _kAccentAmber,
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isProcessing
                      ? null
                      : () => Navigator.pop(dialogContext),
                  child: const Text(
                    '取消',
                    style: TextStyle(color: Colors.white54),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _kAccentAmber,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    elevation: 0,
                  ),
                  onPressed: isProcessing
                      ? null
                      : () async {
                          final String targetEmail =
                              emailController.text.trim();
                          if (targetEmail.isEmpty) return;

                          final NavigatorState nav =
                              Navigator.of(dialogContext);
                          setState(() => isProcessing = true);

                          try {
                            final dynamic response =
                                await Supabase.instance.client.rpc(
                              'initiate_device_transfer',
                              params: {
                                'p_device_id': int.tryParse(deviceDbId) ?? 0,
                                'p_target_email': targetEmail,
                              },
                            );

                            nav.pop();
                            if (!parentContext.mounted) return;

                            if (response['success'] == true) {
                              _showVerificationCodeDialog(
                                parentContext,
                                targetEmail,
                                response['code'].toString(),
                              );
                            } else {
                              _showAdvSnackBar(
                                parentContext,
                                response['message'].toString(),
                                bgColor: Colors.redAccent,
                              );
                            }
                          } catch (e) {
                            nav.pop();
                            if (parentContext.mounted) {
                              _showAdvSnackBar(
                                parentContext,
                                _getFriendlyErrorMsg(e),
                                bgColor: Colors.redAccent,
                              );
                            }
                          }
                        },
                  child: isProcessing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            color: Colors.black87,
                            strokeWidth: 2,
                          ),
                        )
                      : const Text(
                          '產生接收碼',
                          style: TextStyle(
                            color: Colors.black87,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 350), emailController.dispose);
  }

  void _showVerificationCodeDialog(
    BuildContext parentContext,
    String targetEmail,
    String code,
  ) {
    showDialog(
      context: parentContext,
      barrierDismissible: false,
      builder: (BuildContext context) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: Colors.white.withValues(alpha: 0.18),
              width: 1.2,
            ),
          ),
          title: const Text(
            '移轉請求已建立',
            style: TextStyle(fontWeight: FontWeight.bold, color: _kAccentTeal),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '請將以下代碼提供給 $targetEmail',
                style: const TextStyle(fontSize: 13, color: Colors.white70),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: _kAccentAmber.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _kAccentAmber),
                ),
                child: Text(
                  code,
                  style: const TextStyle(
                    fontSize: 38,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 8,
                    color: _kAccentAmber,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                '對方必須在 24 小時內輸入此代碼，設備才會正式移轉。在對方接收前，您仍保有設備控制權。',
                style: TextStyle(
                  color: _kAccentRed,
                  fontSize: 11.5,
                  height: 1.5,
                ),
              ),
            ],
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _kAccentTeal,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                elevation: 0,
              ),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text(
                '我知道了',
                style: TextStyle(
                  color: Colors.black87,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _promptForceTransfer(BuildContext parentContext) async {
    final TextEditingController emailController = TextEditingController();
    bool isProcessing = false;

    await showDialog(
      context: parentContext,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext stateContext, StateSetter setState) {
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: AlertDialog(
              backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: Colors.redAccent.withValues(alpha: 0.5),
                  width: 1.5,
                ),
              ),
              title: const Row(
                children: [
                  Icon(Icons.warning_rounded, color: Colors.redAccent),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '設備所有權強制移轉 (root 權限)',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.redAccent,
                      ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '警告：此操作將無條件立即轉移設備所有權，並清除所有分享紀錄。',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Colors.white70,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: emailController,
                    keyboardType: TextInputType.emailAddress,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: Colors.redAccent,
                    decoration: const InputDecoration(
                      labelText: '接收者帳號 (電子郵件)',
                      labelStyle: TextStyle(color: Colors.white54, fontSize: 13),
                      enabledBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: Colors.white24),
                      ),
                      focusedBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: Colors.redAccent),
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isProcessing
                      ? null
                      : () => Navigator.pop(dialogContext),
                  child: const Text(
                    '取消',
                    style: TextStyle(color: Colors.white54),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    elevation: 0,
                  ),
                  onPressed: isProcessing
                      ? null
                      : () async {
                          final String targetEmail =
                              emailController.text.trim();
                          if (targetEmail.isEmpty) return;

                          final NavigatorState dialogNav =
                              Navigator.of(dialogContext);
                          final NavigatorState parentNav =
                              Navigator.of(parentContext);
                          setState(() => isProcessing = true);

                          try {
                            final dynamic response =
                                await Supabase.instance.client.rpc(
                              'force_transfer_device_ownership',
                              params: {
                                'p_device_id': int.tryParse(deviceDbId) ?? 0,
                                'p_target_email': targetEmail,
                              },
                            );

                            dialogNav.pop();
                            if (!parentContext.mounted) return;

                            if (response['success'] == true) {
                              _showAdvSnackBar(
                                parentContext,
                                response['message'].toString(),
                              );
                              parentNav.popUntil((route) => route.isFirst);
                            } else {
                              _showAdvSnackBar(
                                parentContext,
                                response['message'].toString(),
                                bgColor: Colors.redAccent,
                              );
                            }
                          } catch (e) {
                            dialogNav.pop();
                            if (parentContext.mounted) {
                              _showAdvSnackBar(
                                parentContext,
                                _getFriendlyErrorMsg(e),
                                bgColor: Colors.redAccent,
                              );
                            }
                          }
                        },
                  child: isProcessing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : const Text(
                          '強制移轉',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 350), emailController.dispose);
  }

  Widget _buildGlassTile({
    required BuildContext context,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool isDanger = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.0),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            decoration: BoxDecoration(
              color: isDanger
                  ? Colors.redAccent.withValues(alpha: 0.14)
                  : _kDarkCardBg.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isDanger
                    ? _kAccentRed.withValues(alpha: 0.45)
                    : Colors.white.withValues(alpha: _kCardBorderOpacity),
              ),
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: iconColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: iconColor.withValues(alpha: 0.30),
                          ),
                        ),
                        child: Icon(icon, color: iconColor, size: 20),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: isDanger
                                    ? const Color(0xFFFCA5A5)
                                    : Colors.white,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle,
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white54,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.arrow_forward_ios_rounded,
                        size: 14,
                        color: isDanger ? _kAccentRed : Colors.white38,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        extendBody: true,
        backgroundColor: Colors.black,
        appBar: _buildAdvAppBar(context, '進階設定', transparent: true),
        body: SizedBox.expand(
          child: Stack(
            children: [
              Positioned.fill(
                child: Image.asset('assets/menu_full_bg.png', fit: BoxFit.cover),
              ),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        _kBgTop.withValues(alpha: 0.78),
                        _kBgBottom.withValues(alpha: 0.94),
                      ],
                    ),
                  ),
                ),
              ),
              SafeArea(
                bottom: false,
                child: ListView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20.0,
                    vertical: 16.0,
                  ),
                  children: [
                    _buildGlassTile(
                      context: context,
                      icon: Icons.battery_charging_full_rounded,
                      iconColor: _kAccentTeal,
                      title: '電池參數',
                      subtitle: '設定充電電流與充放電截止電量',
                      onTap: () {
                        if (!isRootOrOwner) {
                          _showAdvSnackBar(
                            context,
                            '權限不足，無法執行此功能',
                            bgColor: Colors.orange.shade800,
                          );
                          return;
                        }
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => BatteryParameterSettingsScreen(
                              deviceDbId: deviceDbId,
                              inverterSn: inverterSn,
                            ),
                          ),
                        );
                      },
                    ),
                    _buildGlassTile(
                      context: context,
                      icon: Icons.swap_horiz_rounded,
                      iconColor: _kAccentBlue,
                      title: '通訊模組(DTU)更換',
                      subtitle: '通訊模組重新綁定',
                      onTap: () => _promptDtuPassword(context),
                    ),
                    _buildGlassTile(
                      context: context,
                      icon: Icons.send_to_mobile_rounded,
                      iconColor: _kAccentAmber,
                      title: '設備所有權移轉',
                      subtitle: '設備所有權移轉至其他使用者',
                      onTap: () {
                        if (!isRootOrOwner) {
                          _showAdvSnackBar(
                            context,
                            '權限不足，無法執行此功能',
                            bgColor: Colors.orange.shade800,
                          );
                          return;
                        }
                        _promptTransferDevice(context);
                      },
                    ),
                    if (isAdmin || isRoot) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Divider(
                          color: Colors.white.withValues(alpha: 0.10),
                          height: 1,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _buildGlassTile(
                        context: context,
                        icon: Icons.hub_rounded,
                        iconColor: const Color(0xFF38BDF8),
                        title: 'DTU連線狀態',
                        subtitle: '檢視DTU連線狀態與心跳訊號',
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => DtuConnectionStatusScreen(
                                initialSearchSn: inverterSn,
                              ),
                            ),
                          );
                        },
                      ),
                      if (isRoot)
                        _buildGlassTile(
                          context: context,
                          icon: Icons.gavel_rounded,
                          iconColor: _kAccentRed,
                          title: '設備所有權強制移轉(root權限)',
                          subtitle: '強制轉移設備所有權並清除分享紀錄',
                          isDanger: true,
                          onTap: () => _promptForceTransfer(context),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ==========================================
// 3. 系統進階設定 (SystemAdvancedSettingsScreen)
// ==========================================
class SystemAdvancedSettingsScreen extends StatelessWidget {
  final bool isRoot;
  const SystemAdvancedSettingsScreen({super.key, this.isRoot = false});

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _buildAdvAppBar(
          context,
          isRoot ? '進階設定 (root 權限)' : '進階設定 (管理員)',
        ),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (isRoot) ...[
                Container(
                  decoration: _obsidianCardDecoration(radius: 16),
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 6,
                      ),
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: _kAccentTeal.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.admin_panel_settings_rounded,
                          color: _kAccentTeal,
                        ),
                      ),
                      title: const Text(
                        '管理員權限設定',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      subtitle: const Text(
                        '指派或撤銷系統管理員身分',
                        style: TextStyle(fontSize: 12, color: Colors.white54),
                      ),
                      trailing: const Icon(
                        Icons.arrow_forward_ios_rounded,
                        size: 14,
                        color: Colors.white38,
                      ),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const AdminPromotionScreen(),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Container(
                decoration: _obsidianCardDecoration(radius: 16),
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    leading: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFF38BDF8).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.hub_rounded,
                        color: Color(0xFF38BDF8),
                      ),
                    ),
                    title: const Text(
                      'DTU連線狀態',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                    subtitle: const Text(
                      '檢視所有DTU連線狀態與心跳訊號',
                      style: TextStyle(fontSize: 12, color: Colors.white54),
                    ),
                    trailing: const Icon(
                      Icons.arrow_forward_ios_rounded,
                      size: 14,
                      color: Colors.white38,
                    ),
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const DtuConnectionStatusScreen(),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ==========================================
// 4. 電池參數設定 (BatteryParameterSettingsScreen)
// ==========================================
class BatteryParameterSettingsScreen extends StatefulWidget {
  final String deviceDbId;
  final String inverterSn;
  const BatteryParameterSettingsScreen({
    super.key,
    required this.deviceDbId,
    required this.inverterSn,
  });

  @override
  State<BatteryParameterSettingsScreen> createState() =>
      _BatteryParameterSettingsScreenState();
}

class _BatteryParameterSettingsScreenState
    extends State<BatteryParameterSettingsScreen>
    with WidgetsBindingObserver {
  static final RegExp _batsHeaderRegex = RegExp(r'\^D(092|102)');
  static final RegExp _leadingDigitsRegex = RegExp(r'^\d+');
  static const int _kSocStep = 5;

  bool _isLoading = true;
  bool _isConnectingMqtt = false;
  bool _isOnline = true;
  bool _isProductB = false;

  MqttServerClient? _mqttClient;
  StreamSubscription<MqttMsgBatch>? _mqttUpdatesSub;
  StreamSubscription<ConnectivityList>? _connectivitySubscription;

  int? _maxAcChargeCurrent;
  int? _offGridDischargeSoc; // 1. 無市電 - 截止放電電量 (0 ~ 80%, 有效上限 75%)
  int? _offGridRecoverySoc;  // 2. 無市電 - 重新放電電量 (10 ~ 80%, > 1.)
  int? _onGridDischargeSoc;  // 3. 有市電 - 截止放電電量 (5 ~ 95%, >= 2.)
  int? _onGridRecoverySoc;   // 4. 有市電 - 重新放電電量 (10 ~ 100%, > 3.)
  int? _acCouplingOffSoc;
  int? _acCouplingOnSoc;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setupDirectMqtt();

    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      ConnectivityList result,
    ) {
      final bool hasNetwork = !result.contains(ConnectivityResult.none);

      if (!hasNetwork && _isOnline) {
        _isOnline = false;
        _teardownMqtt();
        if (mounted) {
          _showAdvSnackBar(
            context,
            '網路連線中斷，暫停讀取',
            bgColor: Colors.orange.shade800,
          );
        }
      } else if (hasNetwork && !_isOnline) {
        _isOnline = true;
        if (mounted) {
          _showAdvSnackBar(context, '網路已恢復，重新連線中...');
          _setupDirectMqtt();
        }
      }
    });
  }

  void _teardownMqtt() {
    _mqttUpdatesSub?.cancel();
    _mqttUpdatesSub = null;
    _mqttClient?.disconnect();
    _mqttClient = null;
    _isConnectingMqtt = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted && _isOnline) _setupDirectMqtt();
      });
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _teardownMqtt();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySubscription?.cancel();
    _teardownMqtt();
    super.dispose();
  }

  Future<void> _setupDirectMqtt() async {
    if (_isConnectingMqtt || widget.inverterSn.isEmpty) return;
    _teardownMqtt();
    _isConnectingMqtt = true;

    final String clientId =
        'flutter_app_${DateTime.now().millisecondsSinceEpoch}';
    final MqttServerClient client =
        MqttServerClient.withPort(
            'vb6a817a.ala.eu-central-1.emqxsl.com',
            clientId,
            8883,
          )
          ..secure = true
          ..logging(on: false)
          ..connectionMessage = MqttConnectMessage()
              .authenticateAs('FTESS', '84268760')
              .withClientIdentifier(clientId)
              .startClean();

    _mqttClient = client;

    try {
      await client.connect();
      if (!mounted) {
        _teardownMqtt();
        return;
      }

      if (client.connectionStatus?.state == MqttConnectionState.connected) {
        client.subscribe(
          'inverter/telemetry/${widget.inverterSn}',
          MqttQos.atMostOnce,
        );
        _queryDeviceSettings();

        _mqttUpdatesSub = client.updates?.listen((MqttMsgBatch c) {
          if (c.isEmpty || c[0].payload is! MqttPublishMessage) return;
          final MqttPublishMessage recMess = c[0].payload as MqttPublishMessage;
          final String payloadString = String.fromCharCodes(
            recMess.payload.message,
          );

          final RegExpMatch? match = _batsHeaderRegex.firstMatch(payloadString);
          if (match != null) {
            final String header = match.group(0)!;
            final int startIndex = payloadString.indexOf(header);
            _parseBatsResponse(payloadString.substring(startIndex), header);
          }
        });
      }
    } catch (e) {
      debugPrint('❌ MQTT 連線失敗: $e');
      _teardownMqtt();
      if (mounted) setState(() => _isLoading = false);
    } finally {
      _isConnectingMqtt = false;
    }
  }

  Future<void> _queryDeviceSettings() async {
    try {
      await Supabase.instance.client.functions.invoke(
        'send-device-command',
        body: {
          'sn': widget.inverterSn,
          'commands': ['^P005BATS\r'],
        },
      );
    } catch (e) {
      if (mounted) {
        _showAdvSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
      }
    } finally {
      Future.delayed(const Duration(seconds: 4), () {
        if (mounted && _isLoading) setState(() => _isLoading = false);
      });
    }
  }

  void _parseBatsResponse(String cleanString, String header) {
    if (!mounted) return;
    try {
      final List<String> parts = cleanString.split(',');
      int vvvv, xxx, yyy, zzz, aaa, eeeVal = 0, fffVal = 0;
      bool isDeviceB = false;

      if (header == '^D092' && parts.length >= 22) {
        vvvv = int.parse(parts[16]);
        xxx = int.parse(parts[18]);
        yyy = int.parse(parts[19]);
        zzz = int.parse(parts[20]);
        aaa = int.parse(
          _leadingDigitsRegex.firstMatch(parts[21])?.group(0) ?? '0',
        );
      } else if (header == '^D102' && parts.length >= 25) {
        isDeviceB = true;
        vvvv = int.parse(parts[16]);
        xxx = int.parse(parts[18]);
        yyy = int.parse(parts[19]);
        zzz = int.parse(parts[20]);
        aaa = int.parse(parts[21]);
        eeeVal = int.parse(parts[22]);
        fffVal = int.parse(parts[23]);
      } else {
        return;
      }

      setState(() {
        _isProductB = isDeviceB;
        _maxAcChargeCurrent = (vvvv ~/ 10).clamp(10, 100);
        _offGridDischargeSoc = xxx.clamp(0, 80);
        _offGridRecoverySoc = yyy.clamp(10, 80);
        _onGridDischargeSoc = zzz.clamp(5, 95);
        _onGridRecoverySoc = aaa.clamp(10, 100);

        if (_isProductB) {
          _acCouplingOffSoc = eeeVal.clamp(10, 100);
          _acCouplingOnSoc = fffVal.clamp(5, 80);
        }
        _isLoading = false;
      });

      _showAdvSnackBar(context, '已成功讀取設備電池參數');
    } catch (e) {
      debugPrint('解析失敗: $e');
    }
  }

  // ==========================================
  // 🎯 四條 SOC 滑桿全鏈路雙向連動引擎
  //    嚴格維持物理保護鏈： [1.無市電截止] < [2.無市電重新] <= [3.有市電截止] < [4.有市電重新]
  // ==========================================

  // 拖曳「1. 無市電 - 截止放電電量」(0 ~ 80%, 因 2. 上限為 80% 且須 2 > 1，故 1. 有效上限為 75%)
  void _onOffGridDischargeChanged(int val) {
    final int v1 = val.clamp(0, 75);
    setState(() {
      _offGridDischargeSoc = v1;
      // 規則 A：2. 無市電重新 > 1. 無市電截止 (至少 v1 + 5, 且最低 10%)
      final int minV2 = (v1 + _kSocStep).clamp(10, 80);
      if (_offGridRecoverySoc != null && _offGridRecoverySoc! < minV2) {
        _offGridRecoverySoc = minV2;
      }
      final int currentV2 = _offGridRecoverySoc ?? minV2;

      // 規則 B：3. 有市電截止 >= 2. 無市電重新
      if (_onGridDischargeSoc != null && _onGridDischargeSoc! < currentV2) {
        _onGridDischargeSoc = currentV2.clamp(5, 95);
      }
      final int currentV3 = _onGridDischargeSoc ?? currentV2;

      // 規則 C：4. 有市電重新 > 3. 有市電截止 (至少 v3 + 5)
      final int minV4 = (currentV3 + _kSocStep).clamp(15, 100);
      if (_onGridRecoverySoc != null && _onGridRecoverySoc! < minV4) {
        _onGridRecoverySoc = minV4;
      }
    });
  }

  // 拖曳「2. 無市電 - 重新放電電量」(10 ~ 80%)
  void _onOffGridRecoveryChanged(int val) {
    final int v2 = val.clamp(10, 80);
    setState(() {
      _offGridRecoverySoc = v2;
      // 往下連動：確保 1. 無市電截止 < 2. 無市電重新 (最大為 v2 - 5)
      final int maxV1 = (v2 - _kSocStep).clamp(0, 75);
      if (_offGridDischargeSoc != null && _offGridDischargeSoc! > maxV1) {
        _offGridDischargeSoc = maxV1;
      }

      // 往上連動：確保 3. 有市電截止 >= 2. 無市電重新
      if (_onGridDischargeSoc != null && _onGridDischargeSoc! < v2) {
        _onGridDischargeSoc = v2.clamp(5, 95);
      }
      final int currentV3 = _onGridDischargeSoc ?? v2;

      // 往上連動：確保 4. 有市電重新 > 3. 有市電截止
      final int minV4 = (currentV3 + _kSocStep).clamp(15, 100);
      if (_onGridRecoverySoc != null && _onGridRecoverySoc! < minV4) {
        _onGridRecoverySoc = minV4;
      }
    });
  }

  // 拖曳「3. 有市電 - 截止放電電量」(軌道 5 ~ 95%；因 2. 最低為 10% 且須 3 >= 2，有效範圍為 10 ~ 95%)
  void _onOnGridDischargeChanged(int val) {
    final int v3 = (_offGridRecoverySoc != null)
        ? val.clamp(10, 95)
        : val.clamp(5, 95);
    setState(() {
      _onGridDischargeSoc = v3;
      // 往上連動：確保 4. 有市電重新 > 3. 有市電截止 (至少 v3 + 5)
      final int minV4 = (v3 + _kSocStep).clamp(15, 100);
      if (_onGridRecoverySoc != null && _onGridRecoverySoc! < minV4) {
        _onGridRecoverySoc = minV4;
      }

      // 往下連動：確保 2. 無市電重新 <= 3. 有市電截止
      if (_offGridRecoverySoc != null && _offGridRecoverySoc! > v3) {
        _offGridRecoverySoc = v3.clamp(10, 80);
      }
      final int currentV2 = _offGridRecoverySoc ?? v3.clamp(10, 80);

      // 往下連動：確保 1. 無市電截止 < 2. 無市電重新
      final int maxV1 = (currentV2 - _kSocStep).clamp(0, 75);
      if (_offGridDischargeSoc != null && _offGridDischargeSoc! > maxV1) {
        _offGridDischargeSoc = maxV1;
      }
    });
  }

  // 拖曳「4. 有市電 - 重新放電電量」(軌道 10 ~ 100%；因 3 >= 10% 且須 4 > 3，有效範圍為 15 ~ 100%)
  void _onOnGridRecoveryChanged(int val) {
    final int minAllowedV4 = (_offGridRecoverySoc != null) ? 15 : 10;
    final int v4 = val.clamp(minAllowedV4, 100);
    setState(() {
      _onGridRecoverySoc = v4;
      // 往下連動：確保 3. 有市電截止 < 4. 有市電重新 (最大為 v4 - 5)
      final int maxV3 = (v4 - _kSocStep).clamp(5, 95);
      if (_onGridDischargeSoc != null && _onGridDischargeSoc! > maxV3) {
        _onGridDischargeSoc = maxV3;
      }
      final int currentV3 = _onGridDischargeSoc ?? maxV3;

      // 往下連動：確保 2. 無市電重新 <= 3. 有市電截止
      if (_offGridRecoverySoc != null && _offGridRecoverySoc! > currentV3) {
        _offGridRecoverySoc = currentV3.clamp(10, 80);
      }
      final int currentV2 = _offGridRecoverySoc ?? currentV3.clamp(10, 80);

      // 往下連動：確保 1. 無市電截止 < 2. 無市電重新
      final int maxV1 = (currentV2 - _kSocStep).clamp(0, 75);
      if (_offGridDischargeSoc != null && _offGridDischargeSoc! > maxV1) {
        _offGridDischargeSoc = maxV1;
      }
    });
  }

  // 🛡️ 核心守門員：派發逆變器指令前，先透過 Supabase RLS 驗證當前帳號是否具備寫入權限
  Future<String> _verifyDeviceWriteAccessAndGetSn() async {
    if (widget.deviceDbId.isEmpty) throw Exception('RLS_BLOCKED');

    final SupabaseClient supabase = Supabase.instance.client;
    final Map<String, dynamic>? current = await supabase
        .from('devices')
        .select('sn')
        .eq('id', widget.deviceDbId)
        .maybeSingle();

    if (current == null) throw Exception('RLS_BLOCKED');
    final String dbSn = (current['sn'] ?? '').toString();
    if (dbSn.isEmpty) throw Exception('DEVICE_CMD_FAILED');

    final List<dynamic> updated = await supabase
        .from('devices')
        .update({'sn': dbSn})
        .eq('id', widget.deviceDbId)
        .select('sn');

    if (updated.isEmpty) {
      throw Exception('RLS_BLOCKED');
    }
    return dbSn;
  }

  Future<void> _sendAcChargeCurrent() async {
    if (_maxAcChargeCurrent == null) {
      _showAdvSnackBar(
        context,
        '尚未讀取完成，請稍候...',
        bgColor: Colors.orange.shade800,
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final String verifiedSn = await _verifyDeviceWriteAccessAndGetSn();

      final String currentStr = (_maxAcChargeCurrent! * 10)
          .toString()
          .padLeft(4, '0');
      final FunctionResponse response = await Supabase.instance.client.functions
          .invoke(
            'send-device-command',
            body: {
              'sn': verifiedSn,
              'commands': ['^S011MUCHGC$currentStr\r'],
            },
          );

      if (response.status != 200) {
        throw Exception('DEVICE_CMD_FAILED');
      }

      await logUserAction(
        '更改電池參數',
        details: '將設備 $verifiedSn 的最大充電電流設為 $_maxAcChargeCurrent A',
      );
      if (mounted) _showAdvSnackBar(context, '充電電流設定已發送');
    } catch (e) {
      if (mounted) {
        _showAdvSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _sendSocSettings() async {
    if (_offGridDischargeSoc == null ||
        _offGridRecoverySoc == null ||
        _onGridDischargeSoc == null ||
        _onGridRecoverySoc == null) {
      _showAdvSnackBar(
        context,
        '請先等待讀取或設定所有參數',
        bgColor: Colors.orange.shade800,
      );
      return;
    }

    // 🛡️ 送出前硬性驗證三條物理邏輯（防止設備初始舊參數違規被直接送出）
    if (_offGridRecoverySoc! <= _offGridDischargeSoc!) {
      _showAdvSnackBar(
        context,
        '設定無效：無市電「重新放電電量(${_offGridRecoverySoc!}%)」須大於「截止放電電量(${_offGridDischargeSoc!}%)」！',
        bgColor: Colors.redAccent,
        durationMs: 3200,
      );
      return;
    }

    if (_onGridDischargeSoc! < _offGridRecoverySoc!) {
      _showAdvSnackBar(
        context,
        '設定無效：有市電「截止放電電量(${_onGridDischargeSoc!}%)」須大於或等於無市電「重新放電電量(${_offGridRecoverySoc!}%)」，避免市電中斷時輸出中斷！',
        bgColor: Colors.redAccent,
        durationMs: 3500,
      );
      return;
    }

    if (_onGridRecoverySoc! <= _onGridDischargeSoc!) {
      _showAdvSnackBar(
        context,
        '設定無效：有市電「重新放電電量(${_onGridRecoverySoc!}%)」須大於「截止放電電量(${_onGridDischargeSoc!}%)」！',
        bgColor: Colors.redAccent,
        durationMs: 3200,
      );
      return;
    }

    if (_isProductB && (_acCouplingOffSoc == null || _acCouplingOnSoc == null)) {
      _showAdvSnackBar(
        context,
        '設備尚未完成 AC Coupling 參數讀取，請稍候重試',
        bgColor: Colors.orange.shade800,
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final String verifiedSn = await _verifyDeviceWriteAccessAndGetSn();

      final String aaaStr = _offGridDischargeSoc!.toString().padLeft(3, '0');
      final String bbbStr = _offGridRecoverySoc!.toString().padLeft(3, '0');
      final String cccStr = _onGridDischargeSoc!.toString().padLeft(3, '0');
      final String dddStr = _onGridRecoverySoc!.toString().padLeft(3, '0');

      final String cmd = _isProductB
          ? '^S029BATDS$aaaStr,$bbbStr,$cccStr,$dddStr,${_acCouplingOffSoc!.toString().padLeft(3, '0')},${_acCouplingOnSoc!.toString().padLeft(3, '0')}\r'
          : '^S021BATDS$aaaStr,$bbbStr,$cccStr,$dddStr\r';

      final FunctionResponse response = await Supabase.instance.client.functions
          .invoke(
            'send-device-command',
            body: {
              'sn': verifiedSn,
              'commands': [cmd],
            },
          );

      if (response.status != 200) {
        throw Exception('DEVICE_CMD_FAILED');
      }

      await logUserAction(
        '更改電池參數',
        details:
            '針對設備 $verifiedSn 更新 SOC 參數 (離網:$_offGridDischargeSoc%/$_offGridRecoverySoc%, 併網:$_onGridDischargeSoc%/$_onGridRecoverySoc%)',
      );
      if (mounted) _showAdvSnackBar(context, '電池電量設定已發送');
    } catch (e) {
      if (mounted) {
        _showAdvSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _buildSendButton({
    required String label,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      height: 46,
      width: double.infinity,
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: _kPrimaryBtnTeal,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: onPressed,
        child: Text(
          label,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
        ),
      ),
    );
  }

  Widget _buildPowerwallSlider({
    required String title,
    String? subtitle,
    required int? value,
    required int min,
    required int max,
    required int step,
    required ValueChanged<int> onChanged,
    required String Function(int) leftLabelBuilder,
    required String Function(int) rightLabelBuilder,
    Color activeColor = _kAccentTeal,
  }) {
    final int safeValue =
        (value != null && value >= min && value <= max) ? value : min;

    return Padding(
      padding: const EdgeInsets.only(bottom: 24.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 14.5,
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 12,
                color: Colors.white54,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                value != null ? leftLabelBuilder(value) : '--',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                  color: activeColor,
                ),
              ),
              Text(
                value != null ? rightLabelBuilder(value) : '',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Colors.white60,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _TeslaSlider(
            value: safeValue,
            min: min,
            max: max,
            step: step,
            activeColor: activeColor,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _buildAdvAppBar(context, '電池參數', centerTitle: true),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: Stack(
            children: [
              ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // 卡片 1：充電設定
                  Container(
                    decoration: _obsidianCardDecoration(radius: 16),
                    padding: const EdgeInsets.all(20.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(
                              Icons.bolt_rounded,
                              color: _kAccentTeal,
                              size: 18,
                            ),
                            SizedBox(width: 6),
                            Text(
                              '充電設定',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: _kAccentTeal,
                              ),
                            ),
                          ],
                        ),
                        Divider(
                          color: Colors.white.withValues(alpha: 0.08),
                          height: 28,
                        ),
                        _buildPowerwallSlider(
                          title: '最大市電充電電流',
                          value: _maxAcChargeCurrent,
                          min: 10,
                          max: 100,
                          step: 10,
                          activeColor: _kAccentTeal,
                          onChanged: (int v) =>
                              setState(() => _maxAcChargeCurrent = v),
                          leftLabelBuilder: (int v) => '$v A',
                          rightLabelBuilder: (_) => '100 A (Max.)',
                        ),
                        _buildSendButton(
                          label: '設定',
                          onPressed: _sendAcChargeCurrent,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // 卡片 2：電池電量相關設定 (含全鏈路防呆保護)
                  Container(
                    decoration: _obsidianCardDecoration(radius: 16),
                    padding: const EdgeInsets.all(20.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(
                              Icons.battery_saver_rounded,
                              color: _kAccentTeal,
                              size: 18,
                            ),
                            SizedBox(width: 6),
                            Text(
                              '電池電量相關設定',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: _kAccentTeal,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),

                        // 🎯 邏輯關係總覽提示卡
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: _kAccentTeal.withValues(alpha: 0.09),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: _kAccentTeal.withValues(alpha: 0.28),
                            ),
                          ),
                          child: const Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.shield_outlined,
                                size: 16,
                                color: _kAccentTeal,
                              ),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '貼心提醒：\n'
                                  '- 各模式之「重新放電電量」需 >「截止放電電量」。\n'
                                  '- 有市電狀態「截止放電電量」需 ≥ 無市電狀態「重新放電電量」，避免停電切換瞬間發生輸出中斷。',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.white70,
                                    height: 1.48,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        Divider(
                          color: Colors.white.withValues(alpha: 0.08),
                          height: 28,
                        ),
                        const Row(
                          children: [
                            Icon(
                              Icons.power_off_rounded,
                              size: 18,
                              color: _kAccentBlue,
                            ),
                            SizedBox(width: 8),
                            Text(
                              '無市電 (Off-Grid) 狀態',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: _kAccentBlue,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        _buildPowerwallSlider(
                          title: '1. 電池截止放電電量',
                          subtitle: '市電停電時，電池停止放電的最低電量',
                          value: _offGridDischargeSoc,
                          min: 0,
                          max: 80,
                          step: _kSocStep,
                          activeColor: _kAccentBlue,
                          onChanged: _onOffGridDischargeChanged,
                          leftLabelBuilder: (int v) => '$v% 放電截止電量',
                          rightLabelBuilder: (int v) => '${100 - v}% 可用電量',
                        ),
                        _buildPowerwallSlider(
                          title: '2. 電池重新放電電量',
                          subtitle: '市電停電時，允許恢復放電的最低電量門檻',
                          value: _offGridRecoverySoc,
                          min: 10,
                          max: 80,
                          step: _kSocStep,
                          activeColor: _kAccentBlue,
                          onChanged: _onOffGridRecoveryChanged,
                          leftLabelBuilder: (int v) => '$v% 恢復放電閾值',
                          rightLabelBuilder: (_) => _offGridDischargeSoc != null
                              ? '下限 > $_offGridDischargeSoc%'
                              : '',
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8.0),
                          child: Divider(
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                        const Row(
                          children: [
                            Icon(
                              Icons.power_rounded,
                              size: 18,
                              color: _kAccentAmber,
                            ),
                            SizedBox(width: 8),
                            Text(
                              '有市電 (On-Grid) 狀態',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: _kAccentAmber,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        _buildPowerwallSlider(
                          title: '3. 電池截止放電電量',
                          subtitle: '市電正常時，預留給緊急斷電備援的最低電量',
                          value: _onGridDischargeSoc,
                          min: 5,
                          max: 95,
                          step: _kSocStep,
                          activeColor: _kAccentAmber,
                          onChanged: _onOnGridDischargeChanged,
                          leftLabelBuilder: (int v) => '$v% 備援儲備',
                          rightLabelBuilder: (int v) => '${100 - v}% 可用循環電量',
                        ),
                        _buildPowerwallSlider(
                          title: '4. 電池重新放電電量',
                          subtitle: '市電正常時，允許再次放電的最低電量門檻',
                          value: _onGridRecoverySoc,
                          min: 10,
                          max: 100,
                          step: _kSocStep,
                          activeColor: _kAccentAmber,
                          onChanged: _onOnGridRecoveryChanged,
                          leftLabelBuilder: (int v) => '$v% 恢復放電閾值',
                          rightLabelBuilder: (_) => _onGridDischargeSoc != null
                              ? '下限 > $_onGridDischargeSoc%'
                              : '',
                        ),
                        const SizedBox(height: 4),
                        _buildSendButton(
                          label: '設定',
                          onPressed: _sendSocSettings,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 40),
                ],
              ),
              if (_isLoading)
                BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 4, sigmaY: 4),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.55),
                    child: const Center(
                      child: CircularProgressIndicator(color: _kAccentTeal),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ==========================================
// 🎛️ 客製化 Tesla Powerwall 互動滑桿
// ==========================================
class _TeslaSlider extends StatefulWidget {
  final int value;
  final int min;
  final int max;
  final int step;
  final Color activeColor;
  final ValueChanged<int> onChanged;

  const _TeslaSlider({
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.activeColor,
    required this.onChanged,
  });

  @override
  State<_TeslaSlider> createState() => _TeslaSliderState();
}

class _TeslaSliderState extends State<_TeslaSlider> {
  bool _isInteracting = false;
  int _lastHapticValue = 0;

  @override
  void initState() {
    super.initState();
    _lastHapticValue = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final int divisions = ((widget.max - widget.min) / widget.step).round();

    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeInOutCubic,
      tween: Tween<double>(begin: 8.0, end: _isInteracting ? 20.0 : 8.0),
      builder: (BuildContext context, double trackHeight, Widget? child) {
        return SliderTheme(
          data: SliderThemeData(
            trackHeight: trackHeight,
            activeTrackColor: widget.activeColor,
            inactiveTrackColor: Colors.white.withValues(alpha: 0.12),
            thumbColor: Colors.white,
            overlayColor: widget.activeColor.withValues(alpha: 0.18),
            thumbShape: const RoundSliderThumbShape(
              enabledThumbRadius: 13.0,
              elevation: 4.0,
            ),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 24.0),
            tickMarkShape: const _VerticalLineTickMarkShape(tickThickness: 2.2),
            activeTickMarkColor: _isInteracting
                ? Colors.black.withValues(alpha: 0.45)
                : Colors.transparent,
            inactiveTickMarkColor: _isInteracting
                ? Colors.white.withValues(alpha: 0.35)
                : Colors.transparent,
            trackShape: const RoundedRectSliderTrackShape(),
          ),
          child: Slider(
            value: widget.value.toDouble(),
            min: widget.min.toDouble(),
            max: widget.max.toDouble(),
            divisions: divisions,
            onChangeStart: (_) {
              setState(() => _isInteracting = true);
              HapticFeedback.lightImpact();
            },
            onChanged: (double val) {
              final int intNewVal = val.round();
              if (intNewVal != _lastHapticValue) {
                HapticFeedback.selectionClick();
                _lastHapticValue = intNewVal;
              }
              widget.onChanged(intNewVal);
            },
            onChangeEnd: (_) => setState(() => _isInteracting = false),
          ),
        );
      },
    );
  }
}

class _VerticalLineTickMarkShape extends SliderTickMarkShape {
  final double tickThickness;
  const _VerticalLineTickMarkShape({this.tickThickness = 2.0});

  @override
  Size getPreferredSize({
    required SliderThemeData sliderTheme,
    required bool isEnabled,
  }) {
    return Size(tickThickness, sliderTheme.trackHeight ?? 4.0);
  }

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    required bool isEnabled,
  }) {
    final bool isLeft = center.dx <= thumbCenter.dx;
    final Color? tickColor = isLeft
        ? sliderTheme.activeTickMarkColor
        : sliderTheme.inactiveTickMarkColor;
    if (tickColor == null || tickColor == Colors.transparent) return;

    final double lineLength = (sliderTheme.trackHeight ?? 4.0) * 0.58;
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: center,
          width: tickThickness,
          height: lineLength,
        ),
        const Radius.circular(1.0),
      ),
      Paint()..color = tickColor,
    );
  }
}
