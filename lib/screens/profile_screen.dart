import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/audit_logger.dart';
import 'advanced_settings_screens.dart';
import 'settings_screens.dart';

// ==========================================
// 🎨 共用 Tesla 曜石黑高質感色票與 UI 輔助工具
// ==========================================
const Color _kBgTop = Color(0xFF0A0E14);
const Color _kBgBottom = Color(0xFF030406);
const Color _kAppBarBg = Color(0xFF0F141C);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kInputFillBg = Color(0xFF141A23);
const Color _kAccentTeal = Color(0xFF2DD4BF);
const Color _kPrimaryBtnTeal = Color(0xFF0D9488);
const Color _kAccentGreen = Color(0xFF4ADE80);
const Color _kAccentAmber = Color(0xFFFBBF24);
const Color _kAccentRed = Color(0xFFF87171);
const double _kCardOpacity = 0.78;
const double _kCardBorderOpacity = 0.14;

String _getFriendlyErrorMsg(dynamic e) {
  final String raw = e.toString();
  debugPrint('🔒 [Profile Error]: $raw');

  if (raw.contains('SocketException') ||
      raw.contains('Failed host lookup') ||
      raw.contains('ClientException') ||
      raw.contains('TimeoutException')) {
    return '無法連線至雲端伺服器，請檢查您的網路連線狀態。';
  }
  if (raw.contains('same_password') || raw.contains('different from the old password')) {
    return '新密碼不可與目前使用的舊密碼相同。';
  }
  if (raw.contains('weak_password')) {
    return '密碼強度不足，請設定至少 6 位數以上的密碼。';
  }
  if (raw.contains('PGRST116') || raw.contains('42501') || raw.contains('permission denied')) {
    return '權限不足或資料存取受限，無法執行此變更。';
  }
  return '系統處理異常，請稍後再試。';
}

void _showProfileSnackBar(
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

BoxDecoration _obsidianCardDecoration({double radius = 16, Color? borderColor}) {
  return BoxDecoration(
    color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: borderColor ?? Colors.white.withValues(alpha: _kCardBorderOpacity),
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

PreferredSizeWidget _buildObsidianSubAppBar(BuildContext context, String title) {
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
// 👤 1. 個人中心主畫面 (ProfileScreen)
// ==========================================
class ProfileScreen extends StatefulWidget {
  final String nickname;
  final String accountType;
  final String userEmail;
  final String? avatarUrl;
  final Future<void> Function() onLogout;
  final VoidCallback onProfileDataChanged;

  const ProfileScreen({
    super.key,
    required this.nickname,
    required this.accountType,
    required this.userEmail,
    required this.avatarUrl,
    required this.onLogout,
    required this.onProfileDataChanged,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _isActionLoading = false;
  final TextEditingController _nicknameEditController = TextEditingController();
  final TextEditingController _newPasswordController = TextEditingController();
  final TextEditingController _confirmPasswordController = TextEditingController();

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void dispose() {
    _nicknameEditController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _pickAndUploadAvatar(ImageSource source) async {
    final ImagePicker picker = ImagePicker();
    final XFile? image = await picker.pickImage(source: source, imageQuality: 70);
    if (image == null) return;

    setState(() => _isActionLoading = true);
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) return;

      final Uint8List fileBytes = await image.readAsBytes();
      final String fileName = '${user.id}.jpg';

      await _supabase.storage.from('avatars').uploadBinary(
            fileName,
            fileBytes,
            fileOptions: const FileOptions(
              cacheControl: '0',
              upsert: true,
              contentType: 'image/jpeg',
            ),
          );
      final String publicUrl = _supabase.storage.from('avatars').getPublicUrl(fileName);
      await _supabase.from('profiles').update({'avatar_url': publicUrl}).eq('id', user.id);

      await logUserAction('更改個人資料', details: '上傳並更新了個人頭像圖片');
      widget.onProfileDataChanged();

      if (!mounted) return;
      _showProfileSnackBar(context, '頭像上傳成功！');
    } catch (e) {
      if (!mounted) return;
      _showProfileSnackBar(context, '頭像上傳異常: ${_getFriendlyErrorMsg(e)}', bgColor: Colors.redAccent);
    } finally {
      if (mounted) setState(() => _isActionLoading = false);
    }
  }

  void _showAvatarSourceBottomSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (sheetCtx) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            padding: const EdgeInsets.only(top: 12, bottom: 12),
            decoration: BoxDecoration(
              color: const Color(0xFF121822).withValues(alpha: 0.95),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.16), width: 1.2)),
            ),
            child: SafeArea(
              top: false,
              // 👇 在這裡包一層透明 Material，消除點擊頭像時兩個 ListTile 拋出的例外
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.24),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: _kAccentTeal.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.photo_library_rounded, color: _kAccentTeal, size: 20),
                      ),
                      title: const Text('從手機相簿選取', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14)),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        _pickAndUploadAvatar(ImageSource.gallery);
                      },
                    ),
                    if (!kIsWeb) ...[
                      Divider(height: 1, indent: 20, endIndent: 20, color: Colors.white.withValues(alpha: 0.08)),
                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: _kAccentAmber.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.camera_alt_rounded, color: _kAccentAmber, size: 20),
                        ),
                        title: const Text('開啟相機拍照', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14)),
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _pickAndUploadAvatar(ImageSource.camera);
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _editNicknameDialog() {
    _nicknameEditController.text = widget.nickname;
    showDialog(
      context: context,
      builder: (dialogContext) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.badge_outlined, color: _kAccentTeal, size: 20),
              SizedBox(width: 8),
              Text('修改個人暱稱', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: TextField(
            controller: _nicknameEditController,
            style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w600),
            cursorColor: _kAccentTeal,
            decoration: InputDecoration(
              hintText: '請輸入新的暱稱',
              hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
              filled: true,
              fillColor: _kInputFillBg,
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _kAccentTeal, width: 1.4),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () async {
                final String newName = _nicknameEditController.text.trim();
                if (newName.isEmpty) return;
                Navigator.pop(dialogContext);

                final String? uid = _supabase.auth.currentUser?.id;
                if (uid == null) return;

                setState(() => _isActionLoading = true);
                try {
                  await _supabase.from('profiles').update({'nickname': newName}).eq('id', uid);
                  await logUserAction('更改個人資料', details: '將個人暱稱更改為: $newName');
                  widget.onProfileDataChanged();

                  if (!mounted) return;
                  _showProfileSnackBar(context, '個人暱稱已更新');
                } catch (e) {
                  if (!mounted) return;
                  _showProfileSnackBar(context, '修改失敗: ${_getFriendlyErrorMsg(e)}', bgColor: Colors.redAccent);
                } finally {
                  if (mounted) setState(() => _isActionLoading = false);
                }
              },
              child: const Text('儲存', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  void _changePasswordDialog() {
    _newPasswordController.clear();
    _confirmPasswordController.clear();

    bool isNewPasswordVisible = false;
    bool isConfirmPasswordVisible = false;
    bool isUpdatingPwd = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (contextBuilder, setStateDialog) {
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: AlertDialog(
              backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 1.2),
              ),
              title: const Row(
                children: [
                  Icon(Icons.lock_reset_rounded, color: _kAccentTeal, size: 22),
                  SizedBox(width: 8),
                  Text('修改密碼', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: _newPasswordController,
                    obscureText: !isNewPasswordVisible,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: _kAccentTeal,
                    decoration: InputDecoration(
                      labelText: '新密碼 (最少 6 個字元)',
                      labelStyle: const TextStyle(color: Colors.white54, fontSize: 13),
                      enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                      focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _kAccentTeal)),
                      suffixIcon: IconButton(
                        icon: Icon(
                          isNewPasswordVisible ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                          color: Colors.white54,
                          size: 20,
                        ),
                        onPressed: () => setStateDialog(() => isNewPasswordVisible = !isNewPasswordVisible),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _confirmPasswordController,
                    obscureText: !isConfirmPasswordVisible,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: _kAccentTeal,
                    decoration: InputDecoration(
                      labelText: '再次確認新密碼',
                      labelStyle: const TextStyle(color: Colors.white54, fontSize: 13),
                      enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                      focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _kAccentTeal)),
                      suffixIcon: IconButton(
                        icon: Icon(
                          isConfirmPasswordVisible ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                          color: Colors.white54,
                          size: 20,
                        ),
                        onPressed: () => setStateDialog(() => isConfirmPasswordVisible = !isConfirmPasswordVisible),
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isUpdatingPwd ? null : () => Navigator.pop(dialogContext),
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
                  onPressed: isUpdatingPwd
                      ? null
                      : () async {
                          final String p1 = _newPasswordController.text;
                          final String p2 = _confirmPasswordController.text;

                          if (p1.isEmpty || p2.isEmpty) return;
                          if (p1 != p2) {
                            _showProfileSnackBar(context, '兩次密碼不一致', bgColor: Colors.orange.shade800);
                            return;
                          }
                          if (p1.length < 6) {
                            _showProfileSnackBar(context, '密碼長度至少需要 6 個字元', bgColor: Colors.orange.shade800);
                            return;
                          }

                          setStateDialog(() => isUpdatingPwd = true);
                          try {
                            await _supabase.auth.updateUser(UserAttributes(password: p1));
                            await logUserAction('更改帳號安全設定', details: '使用者成功變更了登入密碼');

                            if (!dialogContext.mounted) return;
                            Navigator.pop(dialogContext);

                            if (!mounted) return;
                            _showProfileSnackBar(context, '密碼更新成功！');
                          } catch (e) {
                            debugPrint('密碼更新失敗: $e');
                            if (contextBuilder.mounted) {
                              setStateDialog(() => isUpdatingPwd = false);
                            }
                            if (!mounted) return;
                            _showProfileSnackBar(context, '密碼更新失敗: ${_getFriendlyErrorMsg(e)}', bgColor: Colors.redAccent);
                          }
                        },
                  child: isUpdatingPwd
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Text('確認修改', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _openPushSettings() async {
    final user = _supabase.auth.currentUser;
    if (user == null) return;

    setState(() => _isActionLoading = true);
    try {
      final List devices = await _supabase.rpc('get_accessible_devices') as List;
      if (!mounted) return;

      setState(() => _isActionLoading = false);
      if (devices.isNotEmpty) {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PushNotificationSettingsScreen(
              deviceDbId: devices.first['id'].toString(),
            ),
          ),
        );
      } else {
        _showProfileSnackBar(
          context,
          '請先新增首台設備（或接收分享設備），即可開啟推播設定。',
          bgColor: Colors.orange.shade800,
        );
      }
    } catch (e) {
      debugPrint('無法取得設備 ID 以進入推播設定: $e');
      if (!mounted) return;
      setState(() => _isActionLoading = false);
      _showProfileSnackBar(context, '系統連線異常: ${_getFriendlyErrorMsg(e)}', bgColor: Colors.redAccent);
    }
  }

  Future<void> _handleSecureLogout() async {
    setState(() => _isActionLoading = true);
    try {
      final user = _supabase.auth.currentUser;
      if (user != null) {
        await _supabase.from('profiles').update({'fcm_token': null}).eq('id', user.id);
      }
      final String platform = kIsWeb ? '網頁版後台' : '手機 APP';
      await logUserAction('登出', details: '使用者從 $platform 登出系統');
    } catch (e) {
      debugPrint('清除 FCM Token 失敗: $e');
    } finally {
      await widget.onLogout();
      if (mounted) setState(() => _isActionLoading = false);
    }
  }

  void _confirmLogoutDialog() {
    showDialog(
      context: context,
      builder: (dialogCtx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: _kAccentRed.withValues(alpha: 0.4), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.logout_rounded, color: _kAccentRed, size: 20),
              SizedBox(width: 8),
              Text('登出確認', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: const Text(
            '您確定要登出並離開系統嗎？',
            style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(dialogCtx);
                _handleSecureLogout();
              },
              child: const Text('確定登出', style: TextStyle(color: _kAccentRed, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    required VoidCallback onTap,
    bool isDanger = false,
    BorderRadius? borderRadius,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        shape: borderRadius != null ? RoundedRectangleBorder(borderRadius: borderRadius) : null,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: iconColor, size: 19),
      ),
      title: Text(
        title,
        style: TextStyle(
          color: isDanger ? const Color(0xFFFCA5A5) : Colors.white,
          fontSize: 14,
          fontWeight: isDanger ? FontWeight.bold : FontWeight.w600,
        ),
      ),
      trailing: Icon(
        Icons.chevron_right_rounded,
        color: isDanger ? _kAccentRed : Colors.white38,
        size: 20,
      ),
      onTap: onTap,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isRoot = widget.accountType == '系統管理員(root)';
    final bool isAdmin = isRoot || widget.accountType == '系統管理員' || widget.accountType == 'admin';
    final Color roleBadgeColor = isRoot ? _kAccentRed : (isAdmin ? _kAccentAmber : _kAccentTeal);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: Stack(
            // ✅ 修改後（關閉底部重複內縮，讓內容直接無縫延伸貼齊底部導覽列）：
            children: [
              SafeArea(
                bottom: false, // 👈 補上這一行，徹底消除導覽列上方的黑色遮蔽斷層！
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  children: [
                    // 1. 個人頭像與身分資訊卡
                    Padding(
                      padding: const EdgeInsets.only(top: 18, bottom: 6, left: 16, right: 16),
                      child: Column(
                        children: [
                          Stack(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(color: _kAccentTeal.withValues(alpha: 0.55), width: 1.8),
                                  boxShadow: [
                                    BoxShadow(
                                      color: _kAccentTeal.withValues(alpha: 0.18),
                                      blurRadius: 16,
                                      spreadRadius: 1,
                                    ),
                                  ],
                                ),
                                child: CircleAvatar(
                                  radius: 44,
                                  backgroundColor: _kInputFillBg,
                                  backgroundImage:
                                      widget.avatarUrl != null ? NetworkImage(widget.avatarUrl!) : null,
                                  child: widget.avatarUrl == null
                                      ? const Text(
                                          'FT',
                                          style: TextStyle(fontSize: 26, color: _kAccentTeal, fontWeight: FontWeight.bold),
                                        )
                                      : null,
                                ),
                              ),
                              Positioned(
                                bottom: 0,
                                right: 0,
                                child: Material(
                                  color: _kPrimaryBtnTeal,
                                  shape: CircleBorder(
                                    side: BorderSide(color: _kDarkCardBg, width: 2),
                                  ),
                                  child: InkWell(
                                    customBorder: const CircleBorder(),
                                    onTap: _showAvatarSourceBottomSheet,
                                    child: const Padding(
                                      padding: EdgeInsets.all(7.0),
                                      child: Icon(Icons.camera_alt_rounded, size: 15, color: Colors.white),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(width: 28),
                              Flexible(
                                child: Text(
                                  widget.nickname,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                                ),
                              ),
                              const SizedBox(width: 4),
                              InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap: _editNicknameDialog,
                                child: const Padding(
                                  padding: EdgeInsets.all(6.0),
                                  child: Icon(Icons.edit_rounded, color: _kAccentTeal, size: 16),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            widget.userEmail.isNotEmpty ? widget.userEmail : '未取得帳號資訊',
                            style: const TextStyle(color: Colors.white54, fontSize: 12.5, letterSpacing: 0.4),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                            decoration: BoxDecoration(
                              color: roleBadgeColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: roleBadgeColor.withValues(alpha: 0.40)),
                            ),
                            child: Text(
                              widget.accountType,
                              style: TextStyle(color: roleBadgeColor, fontSize: 11, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 24),
                    const Padding(
                      padding: EdgeInsets.only(left: 6.0, bottom: 10.0),
                      child: Text(
                        '個人化設定',
                        style: TextStyle(color: Colors.white70, fontSize: 12.5, fontWeight: FontWeight.bold),
                      ),
                    ),

                    // 2. 功能列表卡
                    Container(
                      decoration: _obsidianCardDecoration(radius: 16),
                      child: Column(
                        children: [
                          if (isAdmin) ...[
                            _buildMenuRow(
                              icon: Icons.admin_panel_settings_rounded,
                              iconColor: isRoot ? _kAccentRed : _kAccentAmber,
                              title: isRoot ? '進階設定 (root權限)' : '進階設定 (管理員)',
                              isDanger: isRoot,
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                              onTap: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => SystemAdvancedSettingsScreen(isRoot: isRoot),
                                  ),
                                );
                              },
                            ),
                            Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                          ],
                          _buildMenuRow(
                            icon: Icons.lock_reset_rounded,
                            iconColor: _kAccentTeal,
                            title: '修改密碼',
                            borderRadius: isAdmin ? null : const BorderRadius.vertical(top: Radius.circular(16)),
                            onTap: _changePasswordDialog,
                          ),
                          Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                          _buildMenuRow(
                            icon: Icons.notifications_active_rounded,
                            iconColor: _kAccentAmber,
                            title: '系統推播通知',
                            onTap: _openPushSettings,
                          ),
                          Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                          _buildMenuRow(
                            icon: Icons.info_outline_rounded,
                            iconColor: const Color(0xFF60A5FA),
                            title: '軟體資訊',
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(builder: (_) => const SoftwareInfoScreen()),
                              );
                            },
                          ),
                          Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                          _buildMenuRow(
                            icon: Icons.no_accounts_rounded,
                            iconColor: _kAccentRed,
                            title: '帳號刪除註銷',
                            isDanger: true,
                            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => AccountDeletionScreen(onLogout: widget.onLogout),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 28),

                    // 3. 帳號登出按鈕
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          backgroundColor: Colors.redAccent.withValues(alpha: 0.12),
                          foregroundColor: _kAccentRed,
                          side: BorderSide(color: _kAccentRed.withValues(alpha: 0.45), width: 1.2),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _confirmLogoutDialog,
                        icon: const Icon(Icons.logout_rounded, size: 18),
                        label: const Text('帳號登出', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold)),
                      ),
                    ),
                    const SizedBox(height: 36),
                  ],
                ),
              ),

              if (_isActionLoading)
                BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 4, sigmaY: 4),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.55),
                    child: const Center(child: CircularProgressIndicator(color: _kAccentTeal)),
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
// ⚠️ 2. 帳號刪除註銷畫面 (AccountDeletionScreen)
// ==========================================
class AccountDeletionScreen extends StatefulWidget {
  final Future<void> Function() onLogout;
  const AccountDeletionScreen({super.key, required this.onLogout});

  @override
  State<AccountDeletionScreen> createState() => _AccountDeletionScreenState();
}

class _AccountDeletionScreenState extends State<AccountDeletionScreen> {
  bool _isCheckingConditions = true;
  bool _isDeleting = false;
  bool _canDelete = false;
  int _deviceCount = 0;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _checkEligibilityConditions();
  }

  Future<void> _checkEligibilityConditions() async {
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) {
        if (mounted) setState(() => _isCheckingConditions = false);
        return;
      }
      final List response = await _supabase
          .from('devices')
          .select('id')
          .eq('user_id', user.id) as List;

      if (!mounted) return;
      setState(() {
        _deviceCount = response.length;
        _canDelete = _deviceCount == 0;
        _isCheckingConditions = false;
      });
    } catch (e) {
      if (!mounted) return;
      _showProfileSnackBar(context, '驗證失敗: ${_getFriendlyErrorMsg(e)}', bgColor: Colors.redAccent);
      setState(() => _isCheckingConditions = false);
    }
  }

  Future<void> _executeAccountDeletion() async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: _kAccentRed.withValues(alpha: 0.45), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: _kAccentRed, size: 22),
              SizedBox(width: 8),
              Text('註銷確認', style: TextStyle(color: _kAccentRed, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: const Text(
            '您確定要完全註銷此帳號嗎？\n此操作將會清除所有雲端數據，且永遠無法恢復。',
            style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('確定註銷', style: TextStyle(color: _kAccentRed, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    if (confirm != true || _isDeleting) return;
    if (!mounted) return;

    // 先取得頂層 MaterialApp 共用的 ScaffoldMessenger，以便在切換回登入頁後穩定顯示通知
    final ScaffoldMessengerState? rootMessenger =
        ScaffoldMessenger.maybeOf(context);

    setState(() => _isDeleting = true);
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) {
        throw Exception('找不到目前登入的帳號狀態，請重新登入後再試。');
      }

      // 1. 嘗試移除個人頭像檔（無頭像或權限略過時不中斷主流程）
      try {
        await _supabase.storage.from('avatars').remove(['${user.id}.jpg']);
      } catch (storageErr) {
        debugPrint('⚠️ [AccountDeletion] 略過頭像清理: $storageErr');
      }

      // 2. 寫入稽核紀錄（後端 RPC 隨後會自動將該筆紀錄的 user_id 轉為 NULL 保留軌跡）
      try {
        await logUserAction(
          '註銷帳號',
          details: '使用者 (${user.email ?? user.id}) 主動註銷並永久刪除帳號',
        );
      } catch (logErr) {
        debugPrint('⚠️ [AccountDeletion] 略過稽核日誌寫入: $logErr');
      }

      // 3. 呼叫後端 RPC 徹底刪除關聯資料與 auth.users
      await _supabase.rpc('delete_user_own_account');

      // 4. 先退回根路由，並統一交由外層 widget.onLogout() 設定主動登出旗標與清除本地 Session
      //    （不再提前呼叫 _supabase.auth.signOut，避免觸發「憑證過期」誤判）
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      await widget.onLogout();

      // 5. 待登入頁掛載完成後，於頂層顯示 2.8 秒的完成註銷提示
      WidgetsBinding.instance.addPostFrameCallback((_) {
        rootMessenger
          ?..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: const Text(
                '您的帳號已完成註銷，感謝您的使用。',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
              backgroundColor: _kPrimaryBtnTeal,
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              duration: const Duration(milliseconds: 2800),
            ),
          );
      });
    } catch (e, stack) {
      debugPrint('❌ [AccountDeletion RPC Failed]: $e\n$stack');
      if (!mounted) return;
      setState(() => _isDeleting = false);
      _showProfileSnackBar(
        context,
        '註銷執行失敗: ${_getFriendlyErrorMsg(e)}',
        bgColor: Colors.redAccent,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _buildObsidianSubAppBar(context, '註銷帳號'),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: _isCheckingConditions
              ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
              : SafeArea(
                  top: false, // 保護底部「確認註銷」按鈕不與系統導覽列重疊，同時保留全螢幕深色漸層
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                    children: [
                      Expanded(
                        child: ListView(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(18),
                              decoration: _obsidianCardDecoration(radius: 16),
                              child: const Text(
                                '1. 註銷帳號後，您的身份、帳號、設備資訊與歷史資料都將會被清空，並且無法恢復。\n\n'
                                '2. 註銷帳號後，您可重新使用該電子信箱進行註冊，但既有資料將不予保留。\n\n'
                                '3. 註銷帳號前必須滿足「帳號下無綁定設備」條件，請先移除或移轉所有設備後再繼續操作。',
                                style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.65),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Container(
                              padding: const EdgeInsets.all(18),
                              decoration: _obsidianCardDecoration(
                                radius: 16,
                                borderColor: (_canDelete ? _kAccentGreen : _kAccentRed).withValues(alpha: 0.35),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    '註銷帳號，您必須滿足以下條件：',
                                    style: TextStyle(color: _kAccentRed, fontSize: 14, fontWeight: FontWeight.bold),
                                  ),
                                  const SizedBox(height: 16),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              '• 帳號下沒有任何設備',
                                              style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.bold),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              '需清空帳號下的所有設備 (目前綁定: $_deviceCount 台)',
                                              style: const TextStyle(color: Colors.white54, fontSize: 12),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Icon(
                                        _canDelete ? Icons.check_circle_rounded : Icons.cancel_rounded,
                                        color: _canDelete ? _kAccentGreen : _kAccentRed,
                                        size: 24,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 8.0),
                        child: Column(
                          children: [
                            const Text(
                              '點選下方「確認註銷」按鈕，即代表您已閱讀以上內容並同意註銷該帳號。',
                              style: TextStyle(color: Colors.white54, fontSize: 11.5, height: 1.5),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              height: 48,
                              child: ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _canDelete ? Colors.red.shade600 : Colors.white12,
                                  disabledBackgroundColor: Colors.white12,
                                  foregroundColor: _canDelete ? Colors.white : Colors.white38,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                  elevation: 0,
                                ),
                                onPressed: _isDeleting
                                    ? null
                                    : (_canDelete
                                        ? _executeAccountDeletion
                                        : () => _showProfileSnackBar(
                                              context,
                                              '您的帳號目前仍綁定設備，請先退回設備清單移除所有設備後再進行註銷。',
                                              bgColor: Colors.orange.shade800,
                                            )),
                                child: _isDeleting
                                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                                    : const Text('確認註銷', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold)),
                              ),
                            ),
                            const SizedBox(height: 4),
                          ],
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
// ℹ️ 3. 軟體資訊與隱私權政策畫面 (SoftwareInfoScreen)
// ==========================================
class SoftwareInfoScreen extends StatefulWidget {
  const SoftwareInfoScreen({super.key});

  @override
  State<SoftwareInfoScreen> createState() => _SoftwareInfoScreenState();
}

class _SoftwareInfoScreenState extends State<SoftwareInfoScreen> {
  String _version = '讀取中...';
  late final Future<String> _privacyPolicyFuture;

  @override
  void initState() {
    super.initState();
    _initPackageInfo();
    _privacyPolicyFuture = _loadPrivacyPolicy();
  }

  Future<void> _initPackageInfo() async {
    try {
      final PackageInfo info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() => _version = '${info.version} (Build ${info.buildNumber})');
    } catch (_) {
      if (!mounted) return;
      setState(() => _version = '版本讀取失敗');
    }
  }

  Future<String> _loadPrivacyPolicy() async {
    try {
      return await rootBundle.loadString('assets/privacy_policy.txt');
    } catch (_) {
      return '無法載入隱私政策，請確認檔案路徑是否正確。';
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _buildObsidianSubAppBar(context, '軟體資訊'),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: SafeArea(
            top: false, // 讓隱私權政策卡片下緣自動避開 iOS Home Bar 與 Android 導覽鍵
            child: Column(
              children: [
                // ... 中間程式碼維持不變 ...
              // 頂部品牌識別區
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                child: Column(
                  children: [
                    Container(
                      width: 74,
                      height: 74,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 1.2),
                        boxShadow: [
                          BoxShadow(
                            color: _kAccentTeal.withValues(alpha: 0.16),
                            blurRadius: 18,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(17),
                        child: Image.asset('assets/icon.png', fit: BoxFit.cover),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'FTESS Home',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white, letterSpacing: 0.6),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        color: _kAccentTeal.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: _kAccentTeal.withValues(alpha: 0.30)),
                      ),
                      child: Text(
                        'Version $_version',
                        style: const TextStyle(fontSize: 12, color: _kAccentTeal, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),

              // 隱私權政策內文卡片
              Expanded(
                child: Container(
                  margin: const EdgeInsets.all(16),
                  decoration: _obsidianCardDecoration(radius: 16),
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(18, 16, 18, 12),
                        child: Row(
                          children: [
                            Icon(Icons.shield_outlined, size: 17, color: _kAccentTeal),
                            SizedBox(width: 8),
                            Text('隱私權政策', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                      Expanded(
                        child: FutureBuilder<String>(
                          future: _privacyPolicyFuture,
                          builder: (context, snapshot) {
                            if (snapshot.connectionState == ConnectionState.waiting) {
                              return const Center(child: CircularProgressIndicator(color: _kAccentTeal));
                            } else if (snapshot.hasError) {
                              return const Center(child: Text('讀取失敗', style: TextStyle(color: _kAccentRed)));
                            } else {
                              return SingleChildScrollView(
                                padding: const EdgeInsets.all(18),
                                child: Text(
                                  snapshot.data ?? '',
                                  style: const TextStyle(fontSize: 13, color: Colors.white70, height: 1.65),
                                ),
                              );
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    ),
  );
}
}