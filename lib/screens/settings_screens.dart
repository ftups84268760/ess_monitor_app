import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/constants.dart';
import '../utils/audit_logger.dart';
import 'advanced_settings_screens.dart';
import 'device_info_settings_screen.dart';
import 'tou_settings_screen.dart';

typedef JsonMap = Map<String, dynamic>;
typedef ForecastItem = Map<String, String>;
typedef ForecastList = List<ForecastItem>;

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
const Color _kAccentAmber = Color(0xFFFBBF24);
const Color _kAccentRed = Color(0xFFF87171);
const double _kCardOpacity = 0.78;
const double _kCardBorderOpacity = 0.14;

String _getFriendlyErrorMsg(dynamic e) {
  final String raw = e.toString();
  debugPrint('🔒 [Settings Error]: $raw');

  if (raw.contains('SocketException') ||
      raw.contains('Failed host lookup') ||
      raw.contains('TimeoutException')) {
    return '無法連線至雲端伺服器，請檢查您的網路連線狀態。';
  }
  if (raw.contains('RLS_BLOCKED') ||
      raw.contains('PGRST116') ||
      raw.contains('42501') ||
      raw.contains('permission denied')) {
    return '資料庫儲存受限：請確認帳號擁有該設備之寫入授權。';
  }
  if (raw.contains('DEVICE_CMD_FAILED')) {
    return '雲端派發給設備失敗，請確認設備連線狀態。';
  }
  return '設定儲存失敗，請稍後再試。';
}

void _showSettingsSnackBar(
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

BoxDecoration _obsidianCardDecoration({double radius = 16, double opacity = _kCardOpacity}) {
  return BoxDecoration(
    color: _kDarkCardBg.withValues(alpha: opacity),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: Colors.white.withValues(alpha: _kCardBorderOpacity)),
    boxShadow: [
      BoxShadow(
        color: Colors.black.withValues(alpha: 0.35),
        blurRadius: 14,
        offset: const Offset(0, 4),
      ),
    ],
  );
}

PreferredSizeWidget _buildObsidianAppBar(
  BuildContext context,
  String title, {
  bool transparent = false,
}) {
  return AppBar(
    systemOverlayStyle: SystemUiOverlayStyle.light,
    title: Text(
      title,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
    ),
    backgroundColor: transparent ? Colors.transparent : _kAppBarBg.withValues(alpha: 0.92),
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    leading: IconButton(
      icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 17, color: Colors.white),
      onPressed: () => Navigator.pop(context),
    ),
  );
}

// ==========================================
// 1. 系統設定主選單 (SettingsSubMenuScreen)
// ==========================================
class SettingsSubMenuScreen extends StatefulWidget {
  final String deviceDbId;
  final String? accountType;
  final String? inverterSn;

  const SettingsSubMenuScreen({
    super.key,
    required this.deviceDbId,
    this.accountType,
    this.inverterSn,
  });

  @override
  State<SettingsSubMenuScreen> createState() => _SettingsSubMenuScreenState();
}

class _SettingsSubMenuScreenState extends State<SettingsSubMenuScreen> {
  bool _isLoading = true;
  bool _hasPermission = false;
  bool _isRootOrOwner = false;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _checkUserPermission();
  }

  Future<void> _checkUserPermission() async {
    try {
      final user = _supabase.auth.currentUser;
      if (user == null || widget.deviceDbId.isEmpty) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final data = await _supabase
          .from('devices')
          .select('user_id')
          .eq('id', widget.deviceDbId)
          .maybeSingle();

      final bool isOwner = data != null && data['user_id'] == user.id;
      final bool isRoot = widget.accountType == '系統管理員(root)';
      final bool isAdmin =
          widget.accountType == 'admin' || widget.accountType == '系統管理員' || isRoot;

      if (mounted) {
        setState(() {
          _hasPermission = isOwner || isAdmin;
          _isRootOrOwner = isOwner || isRoot;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('檢查設定權限失敗: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isRoot = widget.accountType == '系統管理員(root)';
    final bool isAdmin =
        isRoot || widget.accountType == '系統管理員' || widget.accountType == 'admin';

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        extendBody: true,
        backgroundColor: Colors.black,
        appBar: _buildObsidianAppBar(context, '系統設定', transparent: true),
        body: SizedBox.expand(
          child: Stack(
            children: [
              // 保留專屬底圖並疊加曜石黑漸層暗角，兼顧視覺層次與深色一致性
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
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
                    : ListView(
                        padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 16.0),
                        children: [
                          _buildSubMenuTile(
                            context: context,
                            icon: Icons.tsunami_outlined,
                            iconColor: const Color(0xFF38BDF8),
                            title: '惡劣天氣提醒',
                            subtitle: '惡劣天氣提醒通知與備援模式設定',
                            targetScreen: WeatherForecastScreen(
                              deviceDbId: widget.deviceDbId,
                              isRootOrOwner: _isRootOrOwner,
                            ),
                          ),
                          _buildSubMenuTile(
                            context: context,
                            icon: Icons.schedule_rounded,
                            iconColor: _kAccentTeal,
                            title: '時間電價排程',
                            subtitle: '充放電時段設定',
                            targetScreen: TouSettingsScreen(
                              deviceDbId: widget.deviceDbId,
                              isRootOrOwner: _isRootOrOwner,
                            ),
                          ),
                          _buildSubMenuTile(
                            context: context,
                            icon: Icons.price_change_outlined,
                            iconColor: _kAccentAmber,
                            title: '電價方案',
                            subtitle: '台電電價方案設定',
                            targetScreen: ElectricityTariffScreen(
                              deviceDbId: widget.deviceDbId,
                              isRootOrOwner: _isRootOrOwner,
                            ),
                          ),
                          _buildSubMenuTile(
                            context: context,
                            icon: Icons.developer_board_rounded,
                            iconColor: const Color(0xFF4ADE80),
                            title: '設備資訊',
                            subtitle: '檢視設備資訊及設定',
                            targetScreen: DeviceInfoSettingsScreen(
                              deviceDbId: widget.deviceDbId,
                              isRootOrOwner: _isRootOrOwner,
                              accountType: widget.accountType ?? '一般使用者',
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Divider(color: Colors.white.withValues(alpha: 0.10), height: 1),
                          ),
                          const SizedBox(height: 8),
                          _buildSubMenuTile(
                            context: context,
                            icon: Icons.tune_rounded,
                            iconColor: const Color(0xFFA78BFA),
                            title: '進階設定',
                            subtitle: '設備進階設定',
                            targetScreen: DeviceAdvancedSettingsScreen(
                              deviceDbId: widget.deviceDbId,
                              inverterSn: widget.inverterSn ?? '',
                              isRootOrOwner: _isRootOrOwner,
                              isRoot: isRoot,
                              isAdmin: isAdmin,
                            ),
                          ),
                          const SizedBox(height: 24),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubMenuTile({
    required BuildContext context,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required Widget targetScreen,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.0),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            decoration: _obsidianCardDecoration(radius: 16, opacity: 0.72),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () {
                  if (!_hasPermission) {
                    _showSettingsSnackBar(
                      context,
                      '無此修改權限，僅設備擁有者可進入設定。',
                      bgColor: Colors.redAccent,
                    );
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => targetScreen));
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: iconColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: iconColor.withValues(alpha: 0.30)),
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
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle,
                              style: const TextStyle(fontSize: 11, color: Colors.white54),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: Colors.white38),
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
// 2. 系統推播通知設定 (PushNotificationSettingsScreen)
// ==========================================
class PushNotificationSettingsScreen extends StatefulWidget {
  final String deviceDbId;
  const PushNotificationSettingsScreen({super.key, required this.deviceDbId});

  @override
  State<PushNotificationSettingsScreen> createState() => _PushNotificationSettingsScreenState();
}

class _PushNotificationSettingsScreenState extends State<PushNotificationSettingsScreen> {
  bool _isLoading = true;
  bool _isSaving = false;

  bool gridOff = true;
  bool batteryFull = true;
  bool batteryLow = true;
  bool loadFull = true;
  bool loadOverload = true;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _fetchNotificationSettings();
  }

  Future<void> _updateMasterToggle(bool enabled) async {
    setState(() => GlobalState.isPushNotificationEnabled = enabled);

    try {
      final user = _supabase.auth.currentUser;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('push_notifications_enabled', enabled);

      if (user != null) {
        await _supabase
            .from('profiles')
            .update({'push_notifications_enabled': enabled})
            .eq('id', user.id);
      }
    } catch (e) {
      debugPrint('全域推播狀態儲存失敗: $e');
    }
  }

  Future<void> _fetchNotificationSettings() async {
    try {
      if (widget.deviceDbId.isEmpty) return;

      final data = await _supabase
          .from('devices')
          .select('notification_settings')
          .eq('id', widget.deviceDbId)
          .maybeSingle();

      final settings = data?['notification_settings'];
      if (settings is Map && mounted) {
        setState(() {
          gridOff = settings['grid_off'] ?? true;
          batteryFull = settings['battery_full'] ?? true;
          batteryLow = settings['battery_low'] ?? true;
          loadFull = settings['load_full'] ?? true;
          loadOverload = settings['load_overload'] ?? true;
        });
      }
    } catch (e) {
      debugPrint('讀取推播設定異常 (套用預設值): $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _saveNotificationSettings() async {
    if (widget.deviceDbId.isEmpty) return;
    setState(() => _isSaving = true);

    final JsonMap newSettings = {
      'grid_off': gridOff,
      'battery_full': batteryFull,
      'battery_low': batteryLow,
      'load_full': loadFull,
      'load_overload': loadOverload,
    };

    try {
      final List updated = await _supabase
        .from('devices')
        .update({'notification_settings': newSettings})
        .eq('id', widget.deviceDbId)
        .select('id');
      if (updated.isEmpty) throw Exception('RLS_BLOCKED');

      if (mounted) {
        _showSettingsSnackBar(context, '設定完成');
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        _showSettingsSnackBar(context, _getFriendlyErrorMsg(e), bgColor: Colors.redAccent);
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isMasterEnabled = GlobalState.isPushNotificationEnabled;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _buildObsidianAppBar(context, '系統推播通知設定'),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: _isLoading
              ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
              : ListView(
                  padding: const EdgeInsets.all(16.0),
                  children: [
                    Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: _obsidianCardDecoration(radius: 16),
                      child: Material(
                        type: MaterialType.transparency,
                        child: SwitchListTile(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          secondary: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: _kAccentTeal.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.notifications_active_rounded, color: _kAccentTeal, size: 20),
                          ),
                          title: const Text('允許所有系統推播通知', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)),
                          subtitle: const Text('關閉後將暫停接收所有警告與提示', style: TextStyle(fontSize: 11, color: Colors.white54)),
                          activeThumbColor: Colors.black,
                          activeTrackColor: _kAccentTeal,
                          inactiveThumbColor: Colors.white60,
                          inactiveTrackColor: Colors.white12,
                          value: isMasterEnabled,
                          onChanged: _updateMasterToggle,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Padding(
                      padding: EdgeInsets.only(left: 4.0, bottom: 12.0),
                      child: Text(
                        '細項條件設定 (需開啟「允許所有系統推播通知」)',
                        style: TextStyle(fontSize: 12, color: Colors.white70, fontWeight: FontWeight.bold),
                      ),
                    ),
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 200),
                      opacity: isMasterEnabled ? 1.0 : 0.42,
                      child: IgnorePointer(
                        ignoring: !isMasterEnabled,
                        child: Container(
                          decoration: _obsidianCardDecoration(radius: 16),
                          child: Column(
                            children: [
                              _buildSwitchTile('⚡ 市電停電 / 復電', '當電網斷電或恢復供電時，發送即時狀態推播', gridOff, (v) => setState(() => gridOff = v)),
                              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                              _buildSwitchTile('🔋 電池容量已滿 (100%)', '當儲能電池充飽電達 100% 時', batteryFull, (v) => setState(() => batteryFull = v)),
                              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                              _buildSwitchTile('🪫 電池容量低電位 (<20%)', '當電池剩餘電量低於 20% 安全儲備時', batteryLow, (v) => setState(() => batteryLow = v)),
                              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                              _buildSwitchTile('🏠 負載滿載', '當負載接近逆變器額定功率時', loadFull, (v) => setState(() => loadFull = v)),
                              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                              _buildSwitchTile('⚠️ 負載過載', '當負載超越逆變器最大容許功率時', loadOverload, (v) => setState(() => loadOverload = v)),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 28),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _kPrimaryBtnTeal,
                        disabledBackgroundColor: Colors.white12,
                        foregroundColor: Colors.white,
                        disabledForegroundColor: Colors.white38,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      ),
                      onPressed: (_isSaving || !isMasterEnabled) ? null : _saveNotificationSettings,
                      child: Text(
                        _isSaving ? '儲存中...' : '儲存設定',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildSwitchTile(String title, String subtitle, bool value, ValueChanged<bool> onChanged) {
    return Material(
      type: MaterialType.transparency,
      child: SwitchListTile(
        dense: true,
        activeThumbColor: Colors.black,
        activeTrackColor: _kAccentTeal,
        inactiveThumbColor: Colors.white60,
        inactiveTrackColor: Colors.white12,
        title: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.white)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 11, color: Colors.white54)),
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}

// ==========================================
// 3. 電價方案設定 (ElectricityTariffScreen) — 區段置中單價列 ＋ 費率摘要膠囊版
// ==========================================
enum _TariffTier { offPeak, halfPeak, peak, flat }

class _TariffSegment {
  final int startHour;
  final int endHour;
  final _TariffTier tier;
  final double rate;

  const _TariffSegment({
    required this.startHour,
    required this.endHour,
    required this.tier,
    required this.rate,
  });

  String get tierLabel {
    switch (tier) {
      case _TariffTier.offPeak:
        return '離峰';
      case _TariffTier.halfPeak:
        return '半尖峰';
      case _TariffTier.peak:
        return '尖峰';
      case _TariffTier.flat:
        return '單一費率';
    }
  }

  Color get barColor {
    switch (tier) {
      case _TariffTier.offPeak:
        return const Color(0xFFCBD5E1);
      case _TariffTier.halfPeak:
        return const Color(0xFFF59E0B);
      case _TariffTier.peak:
        return const Color(0xFFEF4444);
      case _TariffTier.flat:
        return _kPrimaryBtnTeal;
    }
  }

  Color get chipAccentColor {
    switch (tier) {
      case _TariffTier.offPeak:
        return const Color(0xFFCBD5E1);
      case _TariffTier.halfPeak:
        return _kAccentAmber;
      case _TariffTier.peak:
        return _kAccentRed;
      case _TariffTier.flat:
        return _kAccentTeal;
    }
  }

  Color get innerTextColor =>
      tier == _TariffTier.offPeak ? const Color(0xFF0F172A) : Colors.white;
}

class _AnimBarSlot {
  final double startHour;
  final double endHour;
  final Color color;

  const _AnimBarSlot({
    required this.startHour,
    required this.endHour,
    required this.color,
  });

  static _AnimBarSlot lerp(_AnimBarSlot a, _AnimBarSlot b, double t) {
    return _AnimBarSlot(
      startHour: a.startHour + (b.startHour - a.startHour) * t,
      endHour: a.endHour + (b.endHour - a.endHour) * t,
      color: Color.lerp(a.color, b.color, t) ?? b.color,
    );
  }
}

class _TrianglePointerPainter extends CustomPainter {
  final Color color;
  final bool pointDown;

  const _TrianglePointerPainter({required this.color, this.pointDown = true});

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final Path path = Path();
    if (pointDown) {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width / 2, size.height)
        ..close();
    } else {
      path
        ..moveTo(size.width / 2, 0)
        ..lineTo(0, size.height)
        ..lineTo(size.width, size.height)
        ..close();
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _TrianglePointerPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.pointDown != pointDown;
}

class _RulerLabelBox {
  final int hour;
  final TextPainter tp;
  double left;

  _RulerLabelBox({
    required this.hour,
    required this.tp,
    required this.left,
  });

  double get width => tp.width;
  double get right => left + tp.width;
}

class _HourlyRulerPainter extends CustomPainter {
  static const Color _kSwitchGreen = Color(0xFF4ADE80);

  final Set<int> switchingHours;
  final bool isWideSpace;

  const _HourlyRulerPainter({
    required this.switchingHours,
    required this.isWideSpace,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    if (w <= 0) return;

    final Paint majorTickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.42)
      ..strokeWidth = 1.1;
    final Paint minorTickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.18)
      ..strokeWidth = 0.9;
    final Paint switchTickPaint = Paint()
      ..color = _kSwitchGreen
      ..strokeWidth = 1.45;
    final Paint halfHourDotPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.10)
      ..strokeWidth = 0.8;

    for (int h = 0; h <= 24; h++) {
      final double x = (h / 24.0) * w;
      final bool isSwitch = switchingHours.contains(h) && h > 0 && h < 24;
      final bool isMajor = h % 3 == 0;

      final double tickLen = isSwitch ? 6.5 : (isMajor ? 5.2 : 3.0);
      final Paint p = isSwitch
          ? switchTickPaint
          : (isMajor ? majorTickPaint : minorTickPaint);
      canvas.drawLine(Offset(x, 0), Offset(x, tickLen), p);

      if (isWideSpace && h < 24) {
        final double halfX = ((h + 0.5) / 24.0) * w;
        canvas.drawLine(Offset(halfX, 0), Offset(halfX, 1.8), halfHourDotPaint);
      }
    }

    final List<int> mandatoryHours = {
      0,
      24,
      ...switchingHours.where((h) => h > 0 && h < 24),
    }.toList()
      ..sort();

    bool hasAdjacentMandatory = false;
    for (int i = 0; i < mandatoryHours.length - 1; i++) {
      if (mandatoryHours[i + 1] - mandatoryHours[i] <= 1) {
        hasAdjacentMandatory = true;
        break;
      }
    }

    final double hourPx = w / 24.0;
    final double baseFontSize =
        (hasAdjacentMandatory && hourPx < 12.5) ? 8.6 : 9.6;

    TextPainter buildTp(int h, {required bool isSwitch, required bool isEndpoint}) {
      return TextPainter(
        text: TextSpan(
          text: h.toString().padLeft(2, '0'),
          style: TextStyle(
            color: isSwitch
                ? _kSwitchGreen
                : (isEndpoint ? Colors.white70 : Colors.white38),
            fontSize: baseFontSize,
            fontWeight: isSwitch
                ? FontWeight.w800
                : (isEndpoint ? FontWeight.w700 : FontWeight.w500),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    }

    double idealLeft(int h, double tpWidth) {
      if (h == 0) return 0.0;
      if (h == 24) return (w - tpWidth).clamp(0.0, w);
      return ((h / 24.0) * w - tpWidth / 2).clamp(0.0, (w - tpWidth).clamp(0.0, w));
    }

    final List<_RulerLabelBox> placed = mandatoryHours.map((h) {
      final bool isSwitch = switchingHours.contains(h) && h > 0 && h < 24;
      final bool isEndpoint = h == 0 || h == 24;
      final TextPainter tp = buildTp(h, isSwitch: isSwitch, isEndpoint: isEndpoint);
      return _RulerLabelBox(hour: h, tp: tp, left: idealLeft(h, tp.width));
    }).toList();

    const double minGapPx = 1.8;
    for (int iter = 0; iter < 4; iter++) {
      for (int i = 0; i < placed.length - 1; i++) {
        final double overlap = (placed[i].right + minGapPx) - placed[i + 1].left;
        if (overlap > 0) {
          if (placed[i].hour == 0) {
            placed[i + 1].left += overlap;
          } else if (placed[i + 1].hour == 24) {
            placed[i].left -= overlap;
          } else {
            placed[i].left -= overlap / 2;
            placed[i + 1].left += overlap / 2;
          }
        }
      }
      if (placed.isNotEmpty) {
        if (placed.first.left < 0) placed.first.left = 0;
        if (placed.last.right > w) placed.last.left = (w - placed.last.width).clamp(0.0, w);
      }
    }

    final int step = w >= 500 ? 1 : 2;
    const double fillerMarginPx = 3.6;
    for (int h = step; h < 24; h += step) {
      if (mandatoryHours.contains(h)) continue;
      final TextPainter tp = buildTp(h, isSwitch: false, isEndpoint: false);
      final double left = idealLeft(h, tp.width);
      final double right = left + tp.width;

      final bool hitsExisting = placed.any(
        (box) => (right + fillerMarginPx) > box.left && (left - fillerMarginPx) < box.right,
      );
      if (!hitsExisting) {
        placed.add(_RulerLabelBox(hour: h, tp: tp, left: left));
      }
    }

    for (final box in placed) {
      box.tp.paint(canvas, Offset(box.left, 8.0));
    }
  }

  @override
  bool shouldRepaint(covariant _HourlyRulerPainter oldDelegate) =>
      !setEquals(oldDelegate.switchingHours, switchingHours) ||
      oldDelegate.isWideSpace != isWideSpace;
}

// 100% 滿版橫向電價長條元件（上方精準區段單價列 ＋ 中間時段色塊 ＋ 底部不重複費率膠囊）
class _AnimatedTariffTimelineRow extends StatefulWidget {
  final String badgeText;
  final String seasonPeriodNote;
  final Color badgeColor;
  final List<_TariffSegment> segments;
  final bool showLiveMarker;
  final bool isViewingTodayTab;
  final double timeFraction;

  const _AnimatedTariffTimelineRow({
    required this.badgeText,
    required this.seasonPeriodNote,
    required this.badgeColor,
    required this.segments,
    required this.showLiveMarker,
    required this.isViewingTodayTab,
    required this.timeFraction,
  });

  @override
  State<_AnimatedTariffTimelineRow> createState() =>
      _AnimatedTariffTimelineRowState();
}

class _AnimatedTariffTimelineRowState extends State<_AnimatedTariffTimelineRow>
    with SingleTickerProviderStateMixin {
  static const int _kMaxSlots = 4;
  late final AnimationController _controller;
  late final CurvedAnimation _curve;
  late List<_AnimBarSlot> _fromSlots;
  late List<_AnimBarSlot> _toSlots;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _curve = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    _toSlots = _normalizeSegments(widget.segments);
    _fromSlots = _toSlots;
    _controller.value = 1.0;
  }

  @override
  void didUpdateWidget(covariant _AnimatedTariffTimelineRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_segmentsSignature(oldWidget.segments) !=
        _segmentsSignature(widget.segments)) {
      _fromSlots = _currentSlots();
      _toSlots = _normalizeSegments(widget.segments);
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  String _segmentsSignature(List<_TariffSegment> list) => list
      .map((s) => '${s.startHour}-${s.endHour}-${s.tier.index}-${s.rate}')
      .join('|');

  List<_AnimBarSlot> _normalizeSegments(List<_TariffSegment> segs) {
    final List<_AnimBarSlot> normalized = [];
    for (int i = 0; i < _kMaxSlots; i++) {
      if (i < segs.length) {
        normalized.add(
          _AnimBarSlot(
            startHour: segs[i].startHour.toDouble(),
            endHour: segs[i].endHour.toDouble(),
            color: segs[i].barColor,
          ),
        );
      } else {
        final Color fallbackColor =
            segs.isNotEmpty ? segs.last.barColor : _kPrimaryBtnTeal;
        normalized.add(
          _AnimBarSlot(startHour: 24.0, endHour: 24.0, color: fallbackColor),
        );
      }
    }
    return normalized;
  }

  List<_AnimBarSlot> _currentSlots() {
    final double t = _curve.value;
    return List.generate(
      _kMaxSlots,
      (i) => _AnimBarSlot.lerp(_fromSlots[i], _toSlots[i], t),
    );
  }

  // 擷取當季不重複的「時段 ＋ 單價」組合（依 離峰 -> 半尖峰 -> 尖峰 排序），供長條下方膠囊清楚對照單位
  List<_TariffSegment> _extractUniqueTiers() {
    final Map<_TariffTier, _TariffSegment> uniqueMap = {};
    for (final seg in widget.segments) {
      uniqueMap.putIfAbsent(seg.tier, () => seg);
    }
    final List<_TariffSegment> list = uniqueMap.values.toList()
      ..sort((a, b) => a.tier.index.compareTo(b.tier.index));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    const double priceRowHeight = 18.0;
    const double barHeight = 28.0;
    const double rulerHeight = 22.0;

    final String sig = _segmentsSignature(widget.segments);
    final List<_TariffSegment> uniqueTiers = _extractUniqueTiers();
    final Set<int> switchingHours = {};
    for (final seg in widget.segments) {
      if (seg.startHour > 0 && seg.startHour < 24) {
        switchingHours.add(seg.startHour);
      }
      if (seg.endHour > 0 && seg.endHour < 24) {
        switchingHours.add(seg.endHour);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. 置頂季節標章列
        Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: widget.badgeColor.withValues(
                  alpha: widget.showLiveMarker ? 0.95 : 0.78,
                ),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: widget.showLiveMarker
                      ? Colors.white.withValues(alpha: 0.65)
                      : Colors.white.withValues(alpha: 0.14),
                ),
              ),
              child: Text(
                widget.badgeText,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.4,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              widget.seasonPeriodNote,
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const Spacer(),
            if (widget.showLiveMarker)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: _kAccentTeal.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: _kAccentTeal.withValues(alpha: 0.35)),
                ),
                child: const Text(
                  '當季適用',
                  style: TextStyle(
                    color: _kAccentTeal,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),

        // 2. 100% 滿版長條（含各區段正上方置中金額列 ＋ 中間純淨時段色塊 ＋ 下方小時尺）
        LayoutBuilder(
          builder: (context, constraints) {
            final double barWidth = constraints.maxWidth;
            final double markerX =
                (widget.timeFraction * barWidth).clamp(1.5, barWidth - 1.5);

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // (A) 各時段區間正上方對齊單價列（全區段統一 11px 等寬粗體，例如 $2.06 / $4.69 / $7.13）
                SizedBox(
                  height: priceRowHeight,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 240),
                    child: SizedBox.expand(
                      key: ValueKey('price_$sig'),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: widget.segments.map((seg) {
                          final double centerRatio =
                              ((seg.startHour + seg.endHour) / 2.0) / 24.0;
                          final double centerX = centerRatio * barWidth;
                          const double boxW = 54.0;
                          final double leftPos = (centerX - boxW / 2)
                              .clamp(0.0, (barWidth - boxW).clamp(0.0, barWidth));

                          return Positioned(
                            left: leftPos,
                            width: boxW,
                            top: 0,
                            child: Text(
                              '\$${seg.rate.toStringAsFixed(2)}',
                              textAlign: TextAlign.center,
                              softWrap: false,
                              overflow: TextOverflow.visible,
                              style: TextStyle(
                                color: seg.chipAccentColor,
                                fontSize: 11.2,
                                fontWeight: FontWeight.w800,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ),

                // (B) 中間圓角電價色塊長條（內部乾淨顯示 離峰 / 半尖峰 / 尖峰）
                SizedBox(
                  height: barHeight,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: AnimatedBuilder(
                            animation: _curve,
                            builder: (context, _) {
                              final List<_AnimBarSlot> slots = _currentSlots();
                              return Stack(
                                children: [
                                  for (int i = 0; i < _kMaxSlots; i++)
                                    if (slots[i].endHour - slots[i].startHour > 0.02)
                                      Positioned(
                                        left: (slots[i].startHour / 24.0) * barWidth,
                                        width: ((slots[i].endHour - slots[i].startHour) /
                                                    24.0) *
                                                barWidth +
                                            0.6,
                                        top: 0,
                                        bottom: 0,
                                        child: ColoredBox(color: slots[i].color),
                                      ),
                                  for (int i = 0; i < _kMaxSlots - 1; i++)
                                    if (slots[i].endHour > 0.1 && slots[i].endHour < 23.9)
                                      Positioned(
                                        left: (slots[i].endHour / 24.0) * barWidth - 0.5,
                                        width: 1.1,
                                        top: 0,
                                        bottom: 0,
                                        child: ColoredBox(
                                          color: Colors.black.withValues(alpha: 0.28),
                                        ),
                                      ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),

                      Positioned.fill(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 240),
                          child: SizedBox.expand(
                            key: ValueKey('tier_$sig'),
                            child: Stack(
                              children: widget.segments.map((seg) {
                                final double left = (seg.startHour / 24.0) * barWidth;
                                final double width =
                                    ((seg.endHour - seg.startHour) / 24.0) * barWidth;
                                return Positioned(
                                  left: left,
                                  width: width,
                                  top: 0,
                                  bottom: 0,
                                  child: Center(
                                    child: Text(
                                      seg.tierLabel,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: seg.innerTextColor,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.3,
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                      ),

                      // 目前時間座落點指針
                      if (widget.showLiveMarker) ...[
                        Positioned(
                          left: markerX - 1.25,
                          top: -2,
                          bottom: -2,
                          child: Container(
                            width: 2.5,
                            decoration: BoxDecoration(
                              color: widget.isViewingTodayTab
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.70),
                              borderRadius: BorderRadius.circular(2),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.85),
                                  blurRadius: 3,
                                  spreadRadius: 0.5,
                                ),
                                if (widget.isViewingTodayTab)
                                  BoxShadow(
                                    color: _kAccentTeal.withValues(alpha: 0.90),
                                    blurRadius: 6,
                                    spreadRadius: 0.8,
                                  ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          left: markerX - 4.0,
                          top: -4,
                          child: CustomPaint(
                            size: const Size(8, 4.5),
                            painter: _TrianglePointerPainter(
                              color: widget.isViewingTodayTab
                                  ? _kAccentTeal
                                  : Colors.white70,
                              pointDown: true,
                            ),
                          ),
                        ),
                        Positioned(
                          left: markerX - 4.0,
                          bottom: -4,
                          child: CustomPaint(
                            size: const Size(8, 4.5),
                            painter: _TrianglePointerPainter(
                              color: widget.isViewingTodayTab
                                  ? _kAccentTeal
                                  : Colors.white70,
                              pointDown: false,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // (C) 下方 24 小時逐時刻度尺
                const SizedBox(height: 3),
                SizedBox(
                  height: rulerHeight,
                  child: CustomPaint(
                    painter: _HourlyRulerPainter(
                      switchingHours: switchingHours,
                      isWideSpace: barWidth >= 420,
                    ),
                  ),
                ),

                // (D) 當季不重複費率膠囊摘要列（清楚標示 元/度 單位，視覺整齊不擁擠）
                const SizedBox(height: 6),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: Align(
                    key: ValueKey('chips_$sig'),
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: uniqueTiers.map((t) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: _kInputFillBg.withValues(alpha: 0.90),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: t.chipAccentColor.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 6.5,
                                height: 6.5,
                                decoration: BoxDecoration(
                                  color: t.barColor,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                '${t.tierLabel} ${t.rate.toStringAsFixed(2)} 元/度',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.88),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class ElectricityTariffScreen extends StatefulWidget {
  final String deviceDbId;
  final bool isRootOrOwner;
  const ElectricityTariffScreen({
    super.key,
    required this.deviceDbId,
    required this.isRootOrOwner,
  });

  @override
  State<ElectricityTariffScreen> createState() =>
      _ElectricityTariffScreenState();
}

class _ElectricityTariffScreenState extends State<ElectricityTariffScreen> {
  static const List<String> _tariffOptions = [
    '一般累進表燈(住商)',
    '簡易型(二段式)',
    '簡易型(三段式)',
    '標準型(二段式)',
    '標準型(三段式)',
  ];

  String _selectedTariff = '一般累進表燈(住商)';
  double _customRate = 3.5;
  final TextEditingController _rateController = TextEditingController();

  int _selectedDayTab = 0;
  DateTime _now = DateTime.now();
  Timer? _clockTimer;

  bool _isLoading = true;
  bool _isSaving = false;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _selectedDayTab = _todayDayTabFor(_selectedTariff);
    _fetchCurrentTariff();
    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      final DateTime current = DateTime.now();
      if (current.minute != _now.minute && mounted) {
        setState(() => _now = current);
      }
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _rateController.dispose();
    super.dispose();
  }

  int _todayDayTabFor(String tariff) {
    final int wd = DateTime.now().weekday;
    if (tariff.startsWith('標準型')) {
      if (wd <= 5) return 0;
      if (wd == 6) return 1;
      return 2;
    }
    if (tariff.startsWith('簡易型')) {
      return wd <= 5 ? 0 : 1;
    }
    return 0;
  }

  List<String> _dayTabLabelsFor(String tariff) {
    if (tariff.startsWith('標準型')) return const ['週一~五', '週六', '週日'];
    if (tariff.startsWith('簡易型')) return const ['週一~五', '週六、日'];
    return const [];
  }

  Future<void> _fetchCurrentTariff() async {
    try {
      if (widget.deviceDbId.isEmpty) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final data = await _supabase
          .from('devices')
          .select('electricity_tariff, custom_tariff_rate')
          .eq('id', widget.deviceDbId)
          .maybeSingle();

      if (mounted) {
        setState(() {
          if (data != null) {
            final String fetched =
                (data['electricity_tariff'] ?? '一般累進表燈(住商)').toString();
            _selectedTariff = _tariffOptions.contains(fetched)
                ? fetched
                : '一般累進表燈(住商)';
            _customRate =
                double.tryParse((data['custom_tariff_rate'] ?? 3.5).toString()) ??
                    3.5;
          }
          _selectedDayTab = _todayDayTabFor(_selectedTariff);
          _rateController.text = _customRate.toString();
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        _showSettingsSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _saveTariffToSupabase() async {
    if (widget.deviceDbId.isEmpty) return;
    setState(() => _isSaving = true);

    try {
      final JsonMap updateData = {'electricity_tariff': _selectedTariff};
      if (_selectedTariff == '一般累進表燈(住商)') {
        updateData['custom_tariff_rate'] =
            double.tryParse(_rateController.text.trim()) ?? 3.5;
      }

      final List updated = await _supabase
          .from('devices')
          .update(updateData)
          .eq('id', widget.deviceDbId)
          .select('id');
      if (updated.isEmpty) throw Exception('RLS_BLOCKED');
      await logUserAction('更改電價方案', details: '變更為「$_selectedTariff」');

      if (mounted) {
        _showSettingsSnackBar(context, '設定完成');
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        _showSettingsSnackBar(
          context,
          _getFriendlyErrorMsg(e),
          bgColor: Colors.redAccent,
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  List<_TariffSegment> _getSegments({
    required String tariff,
    required bool isSummer,
    required int dayTab,
  }) {
    if (tariff == '一般累進表燈(住商)') {
      final double liveRate =
          double.tryParse(_rateController.text.trim()) ?? _customRate;
      return [
        _TariffSegment(
          startHour: 0,
          endHour: 24,
          tier: _TariffTier.flat,
          rate: liveRate,
        ),
      ];
    }

    if (tariff == '簡易型(二段式)') {
      if (dayTab == 1) {
        return [
          _TariffSegment(
            startHour: 0,
            endHour: 24,
            tier: _TariffTier.offPeak,
            rate: isSummer ? 2.06 : 1.99,
          ),
        ];
      }
      return isSummer
          ? const [
              _TariffSegment(startHour: 0, endHour: 9, tier: _TariffTier.offPeak, rate: 2.06),
              _TariffSegment(startHour: 9, endHour: 24, tier: _TariffTier.peak, rate: 5.16),
            ]
          : const [
              _TariffSegment(startHour: 0, endHour: 6, tier: _TariffTier.offPeak, rate: 1.99),
              _TariffSegment(startHour: 6, endHour: 11, tier: _TariffTier.peak, rate: 4.93),
              _TariffSegment(startHour: 11, endHour: 14, tier: _TariffTier.offPeak, rate: 1.99),
              _TariffSegment(startHour: 14, endHour: 24, tier: _TariffTier.peak, rate: 4.93),
            ];
    }

    if (tariff == '簡易型(三段式)') {
      if (dayTab == 1) {
        return [
          _TariffSegment(
            startHour: 0,
            endHour: 24,
            tier: _TariffTier.offPeak,
            rate: isSummer ? 2.06 : 1.99,
          ),
        ];
      }
      return isSummer
          ? const [
              _TariffSegment(startHour: 0, endHour: 9, tier: _TariffTier.offPeak, rate: 2.06),
              _TariffSegment(startHour: 9, endHour: 16, tier: _TariffTier.halfPeak, rate: 4.69),
              _TariffSegment(startHour: 16, endHour: 24, tier: _TariffTier.peak, rate: 7.13),
            ]
          : const [
              _TariffSegment(startHour: 0, endHour: 6, tier: _TariffTier.offPeak, rate: 1.99),
              _TariffSegment(startHour: 6, endHour: 11, tier: _TariffTier.halfPeak, rate: 4.48),
              _TariffSegment(startHour: 11, endHour: 14, tier: _TariffTier.offPeak, rate: 1.99),
              _TariffSegment(startHour: 14, endHour: 24, tier: _TariffTier.halfPeak, rate: 4.48),
            ];
    }

    if (tariff == '標準型(二段式)') {
      if (dayTab == 2) {
        return [
          _TariffSegment(
            startHour: 0,
            endHour: 24,
            tier: _TariffTier.offPeak,
            rate: isSummer ? 2.27 : 2.15,
          ),
        ];
      }
      if (dayTab == 1) {
        return isSummer
            ? const [
                _TariffSegment(startHour: 0, endHour: 9, tier: _TariffTier.offPeak, rate: 2.27),
                _TariffSegment(startHour: 9, endHour: 24, tier: _TariffTier.halfPeak, rate: 2.76),
              ]
            : const [
                _TariffSegment(startHour: 0, endHour: 6, tier: _TariffTier.offPeak, rate: 2.15),
                _TariffSegment(startHour: 6, endHour: 11, tier: _TariffTier.halfPeak, rate: 2.65),
                _TariffSegment(startHour: 11, endHour: 14, tier: _TariffTier.offPeak, rate: 2.15),
                _TariffSegment(startHour: 14, endHour: 24, tier: _TariffTier.halfPeak, rate: 2.65),
              ];
      }
      return isSummer
          ? const [
              _TariffSegment(startHour: 0, endHour: 9, tier: _TariffTier.offPeak, rate: 2.27),
              _TariffSegment(startHour: 9, endHour: 24, tier: _TariffTier.peak, rate: 5.54),
            ]
          : const [
              _TariffSegment(startHour: 0, endHour: 6, tier: _TariffTier.offPeak, rate: 2.15),
              _TariffSegment(startHour: 6, endHour: 11, tier: _TariffTier.peak, rate: 5.39),
              _TariffSegment(startHour: 11, endHour: 14, tier: _TariffTier.offPeak, rate: 2.15),
              _TariffSegment(startHour: 14, endHour: 24, tier: _TariffTier.peak, rate: 5.39),
            ];
    }

    // 標準型(三段式)
    if (dayTab == 2) {
      return [
        _TariffSegment(
          startHour: 0,
          endHour: 24,
          tier: _TariffTier.offPeak,
          rate: isSummer ? 2.23 : 2.12,
        ),
      ];
    }
    if (dayTab == 1) {
      return isSummer
          ? const [
              _TariffSegment(startHour: 0, endHour: 9, tier: _TariffTier.offPeak, rate: 2.23),
              _TariffSegment(startHour: 9, endHour: 24, tier: _TariffTier.halfPeak, rate: 2.50),
            ]
          : const [
              _TariffSegment(startHour: 0, endHour: 6, tier: _TariffTier.offPeak, rate: 2.12),
              _TariffSegment(startHour: 6, endHour: 11, tier: _TariffTier.halfPeak, rate: 2.40),
              _TariffSegment(startHour: 11, endHour: 14, tier: _TariffTier.offPeak, rate: 2.12),
              _TariffSegment(startHour: 14, endHour: 24, tier: _TariffTier.halfPeak, rate: 2.40),
            ];
    }
    return isSummer
        ? const [
            _TariffSegment(startHour: 0, endHour: 9, tier: _TariffTier.offPeak, rate: 2.23),
            _TariffSegment(startHour: 9, endHour: 16, tier: _TariffTier.halfPeak, rate: 5.02),
            _TariffSegment(startHour: 16, endHour: 24, tier: _TariffTier.peak, rate: 8.12),
          ]
        : const [
            _TariffSegment(startHour: 0, endHour: 6, tier: _TariffTier.offPeak, rate: 2.12),
            _TariffSegment(startHour: 6, endHour: 11, tier: _TariffTier.halfPeak, rate: 4.86),
            _TariffSegment(startHour: 11, endHour: 14, tier: _TariffTier.offPeak, rate: 2.12),
            _TariffSegment(startHour: 14, endHour: 24, tier: _TariffTier.halfPeak, rate: 4.86),
          ];
  }

  InputDecoration _darkInputDecoration({
    required String label,
    required IconData icon,
    String? hint,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: const TextStyle(color: _kAccentTeal, fontSize: 13),
      hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
      filled: true,
      fillColor: _kInputFillBg,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      prefixIcon: Icon(icon, color: _kAccentTeal, size: 20),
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

  Widget _buildTariffDetailNotice(String option) {
    final bool isProgressive = option == '一般累進表燈(住商)';
    final bool isSummerNow = _now.month >= 6 && _now.month <= 9;
    final int todayTab = _todayDayTabFor(option);
    final List<String> dayTabs = _dayTabLabelsFor(option);
    final int activeTab =
        dayTabs.isEmpty ? 0 : _selectedDayTab.clamp(0, dayTabs.length - 1);
    final bool isViewingTodayTab = activeTab == todayTab;

    final List<_TariffSegment> realNowSegments = _getSegments(
      tariff: option,
      isSummer: isSummerNow,
      dayTab: todayTab,
    );
    final _TariffSegment currentActiveSeg = realNowSegments.firstWhere(
      (s) => _now.hour >= s.startHour && _now.hour < s.endHour,
      orElse: () => realNowSegments.first,
    );

    final double timeFraction =
        ((_now.hour * 60 + _now.minute) / 1440.0).clamp(0.0, 1.0);
    final String nowDateTimeStr =
        '${_now.month.toString().padLeft(2, '0')}/${_now.day.toString().padLeft(2, '0')} '
        '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}';

    Color statusColor = _kAccentTeal;
    if (currentActiveSeg.tier == _TariffTier.peak) {
      statusColor = _kAccentRed;
    } else if (currentActiveSeg.tier == _TariffTier.halfPeak) {
      statusColor = _kAccentAmber;
    } else if (currentActiveSeg.tier == _TariffTier.offPeak) {
      statusColor = const Color(0xFFCBD5E1);
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: _obsidianCardDecoration(radius: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. 精簡標頭列
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 3.5,
                    height: 15,
                    decoration: BoxDecoration(
                      color: _kAccentTeal,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    '時段費率總覽',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
              if (dayTabs.isNotEmpty)
                Container(
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(
                    color: _kInputFillBg,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.10),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(dayTabs.length, (idx) {
                      final bool isSelected = activeTab == idx;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _selectedDayTab = idx),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeOutCubic,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? _kAccentTeal
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(6.5),
                          ),
                          child: Text(
                            dayTabs[idx],
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: isSelected
                                  ? const Color(0xFF0A0E14)
                                  : Colors.white60,
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 12),

          // 2. 目前日期時間與即時適用單價列
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: _kInputFillBg.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6.5,
                      height: 6.5,
                      decoration: BoxDecoration(
                        color: const Color(0xFF4ADE80),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF4ADE80).withValues(alpha: 0.6),
                            blurRadius: 5,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '目前日期時間：$nowDateTimeStr',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white70,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: Text(
                    '${currentActiveSeg.tierLabel}  ${currentActiveSeg.rate.toStringAsFixed(2)} 元/度',
                    key: ValueKey(
                      '${currentActiveSeg.tierLabel}_${currentActiveSeg.rate}',
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: statusColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // 3. 100% 滿版圓角電價長條區（含單價標註）
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              child: isProgressive
                  ? Column(
                      key: const ValueKey('progressive_mode'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _AnimatedTariffTimelineRow(
                          badgeText: '全年',
                          seasonPeriodNote: '01/01 – 12/31',
                          badgeColor: _kPrimaryBtnTeal,
                          segments: _getSegments(
                            tariff: option,
                            isSummer: true,
                            dayTab: 0,
                          ),
                          showLiveMarker: true,
                          isViewingTodayTab: true,
                          timeFraction: timeFraction,
                        ),
                        const SizedBox(height: 10),
                        Divider(
                          height: 1,
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          '依台電累進段數計費，全天 24 小時無尖離峰時段區分（單位：時）',
                          style: TextStyle(fontSize: 11, color: Colors.white38),
                        ),
                      ],
                    )
                  : Column(
                      key: const ValueKey('tou_mode'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _AnimatedTariffTimelineRow(
                          badgeText: '夏月',
                          seasonPeriodNote: '06/01 – 09/30',
                          badgeColor: const Color(0xFFEA580C),
                          segments: _getSegments(
                            tariff: option,
                            isSummer: true,
                            dayTab: activeTab,
                          ),
                          showLiveMarker: isSummerNow,
                          isViewingTodayTab: isViewingTodayTab,
                          timeFraction: timeFraction,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Divider(
                            height: 1,
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                        _AnimatedTariffTimelineRow(
                          badgeText: '非夏月',
                          seasonPeriodNote: '10/01 – 05/31',
                          badgeColor: const Color(0xFF3B82F6),
                          segments: _getSegments(
                            tariff: option,
                            isSummer: false,
                            dayTab: activeTab,
                          ),
                          showLiveMarker: !isSummerNow,
                          isViewingTodayTab: isViewingTodayTab,
                          timeFraction: timeFraction,
                        ),
                        const SizedBox(height: 10),
                        Divider(
                          height: 1,
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                        const SizedBox(height: 10),
                        const Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '國定假日及離峰日全日以離峰電價計費',
                              style: TextStyle(fontSize: 11, color: Colors.white38),
                            ),
                            Text(
                              '單位：時 (00–24)',
                              style: TextStyle(fontSize: 10.5, color: Colors.white38),
                            ),
                          ],
                        ),
                      ],
                    ),
            ),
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
        appBar: _buildObsidianAppBar(context, '電價方案'),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_kBgTop, _kBgBottom],
            ),
          ),
          child: _isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: _kAccentTeal),
                )
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            decoration: _obsidianCardDecoration(radius: 16),
                            padding: const EdgeInsets.all(16),
                            child: AnimatedSize(
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.topCenter,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  DropdownButtonFormField<String>(
                                    initialValue: _selectedTariff,
                                    dropdownColor: const Color(0xFF1E2631),
                                    iconEnabledColor: _kAccentTeal,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    decoration: _darkInputDecoration(
                                      label: '台電電價方案',
                                      icon: Icons.price_change_outlined,
                                    ),
                                    items: _tariffOptions
                                        .map(
                                          (option) => DropdownMenuItem<String>(
                                            value: option,
                                            child: Text(
                                              option,
                                              style: const TextStyle(
                                                fontSize: 14,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                    onChanged: (val) {
                                      if (val != null) {
                                        setState(() {
                                          _selectedTariff = val;
                                          _selectedDayTab = _todayDayTabFor(val);
                                        });
                                      }
                                    },
                                  ),
                                  if (_selectedTariff == '一般累進表燈(住商)') ...[
                                    const SizedBox(height: 14),
                                    TextField(
                                      controller: _rateController,
                                      onChanged: (_) => setState(() {}),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      cursorColor: _kAccentTeal,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      decoration: _darkInputDecoration(
                                        label: '當期每度平均單價 (元/度)',
                                        hint: '預設 3.5 元/度',
                                        icon: Icons.attach_money_rounded,
                                      ),
                                    ),
                                    const Padding(
                                      padding: EdgeInsets.only(top: 10.0, left: 2.0),
                                      child: Text(
                                        '可填寫近期電費單之每度平均單價，供系統估算發電效益（預設 3.5 元/度）。',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Colors.white38,
                                          height: 1.4,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          _buildTariffDetailNotice(_selectedTariff),
                          const SizedBox(height: 16),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _kPrimaryBtnTeal,
                              disabledBackgroundColor: Colors.white12,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              elevation: 0,
                            ),
                            onPressed: _isSaving
                                ? null
                                : (widget.isRootOrOwner
                                    ? _saveTariffToSupabase
                                    : () => _showSettingsSnackBar(
                                          context,
                                          '權限不足，無法執行此功能',
                                          bgColor: Colors.orange.shade800,
                                        )),
                            child: Text(
                              _isSaving ? '儲存中...' : '儲存設定',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          const SizedBox(height: 24),
                        ],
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
// 4. 惡劣天氣預測設定 (WeatherForecastScreen)
// ==========================================
class _CwaPeriodSlot {
  final DateTime start;
  final DateTime end;
  final String wx;
  final String pop;
  final String minT;
  final String maxT;

  const _CwaPeriodSlot({
    required this.start,
    required this.end,
    required this.wx,
    required this.pop,
    required this.minT,
    required this.maxT,
  });
}

class WeatherForecastScreen extends StatefulWidget {
  final String deviceDbId;
  final bool isRootOrOwner;
  const WeatherForecastScreen({super.key, required this.deviceDbId, required this.isRootOrOwner});

  @override
  State<WeatherForecastScreen> createState() => _WeatherForecastScreenState();
}

class _WeatherForecastScreenState extends State<WeatherForecastScreen> {
  static const double _kWeatherCardOpacity = 0.72;
  static const double _kWeatherCardBorderOpacity = 0.16;
  static const double _kTopSpacingWide = 16.0;
  static const double _kTopSpacingCompact = 20.0;

  bool _isLoadingWeather = true;
  bool _isEnablingBackup = false;
  String _currentAddress = '讀取中...';
  ForecastList _forecastList = [];
  bool _isStormBackupMode = false;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _fetchAddressAnd3HourForecast();
  }

  Future<void> _updateBackupProtectionToggle(bool enabled) async {
    setState(() => GlobalState.isBackupProtectionEnabled = enabled);

    try {
      final user = _supabase.auth.currentUser;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('backup_protection_enabled', enabled);

      if (user != null) {
        await _supabase
            .from('profiles')
            .update({'backup_protection_enabled': enabled})
            .eq('id', user.id);
      }

      await logUserAction('更改天氣備援預測', details: '將預測提醒改為: ${enabled ? "開啟" : "關閉"}');
    } catch (e) {
      debugPrint('更新備援開關狀態失敗: $e');
    }
  }

  Future<void> _enableStormBackupMode() async {
    if (widget.deviceDbId.isEmpty || _isEnablingBackup) return;

    // 第一道防線：前端權限守門
    if (!widget.isRootOrOwner) {
      _showSettingsSnackBar(context, '權限不足，無法執行此功能', bgColor: Colors.orange.shade800);
      return;
    }

    setState(() => _isEnablingBackup = true);

    try {
      // 第二道防線：先寫入資料庫驗證 RLS 權限，並同時取回設備序號 sn
      // 若非設備擁有者（或無寫入授權），updated 會是空陣列並立即拋出例外，不會往下發送硬體指令！
      final List updated = await _supabase
          .from('devices')
          .update({'is_storm_backup_mode': true})
          .eq('id', widget.deviceDbId)
          .select('sn');

      if (updated.isEmpty) {
        throw Exception('RLS_BLOCKED');
      }

      final String sn = (updated.first['sn'] ?? '').toString();
      if (sn.isEmpty) {
        throw Exception('DEVICE_CMD_FAILED');
      }

      // 第三步：確認資料庫授權通過後，才實際派發指令給逆變器
      final response = await _supabase.functions.invoke(
        'send-device-command',
        body: {
          'sn': sn,
          'commands': [
            '^S011DST0,06,09\r',
            '^S019TOU0,0,1,0000,0000\r',
            '^S019TOU0,1,1,0000,0000\r',
          ],
        },
      );

      if (response.status != 200) {
        // 若硬體指令派發失敗，將資料庫的備援狀態回滾為 false，保持狀態一致
        await _supabase
            .from('devices')
            .update({'is_storm_backup_mode': false})
            .eq('id', widget.deviceDbId);
        throw Exception('DEVICE_CMD_FAILED');
      }

      await logUserAction('開啟備援模式', details: '針對設備 $sn 啟動惡劣天氣備援模式');

      if (mounted) {
        setState(() => _isStormBackupMode = true);
        _showSettingsSnackBar(context, '已開啟「惡劣天氣備援模式」', bgColor: Colors.redAccent);
      }
    } catch (e) {
      if (mounted) {
        _showSettingsSnackBar(context, _getFriendlyErrorMsg(e), bgColor: Colors.redAccent);
      }
    } finally {
      if (mounted) setState(() => _isEnablingBackup = false);
    }
  }

  // 具備跨平台安全 Header、8 秒逾時與自動退避重試的氣象署預報請求輔助方法
  Future<http.Response?> _getCwaForecastWithRetry(
    http.Client client,
    Uri uri, {
    int maxAttempts = 2,
  }) async {
    final Map<String, String> headers = {
      'Accept': 'application/json',
      if (!kIsWeb) 'User-Agent': 'FTESSHome/1.1',
    };

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final http.Response res = await client
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 8));
        if (res.statusCode == 200 && res.body.isNotEmpty) {
          return res;
        }
        debugPrint('⚠️ [WeatherForecast] CWA 回應狀態碼異常 (${res.statusCode})，第 $attempt 次嘗試');
      } catch (e) {
        debugPrint('⚠️ [WeatherForecast] CWA 第 $attempt 次連線異常: $e');
      }

      if (attempt < maxAttempts) {
        await Future.delayed(Duration(milliseconds: 800 * attempt));
      }
    }
    return null;
  }

  Future<void> _fetchAddressAnd3HourForecast() async {
    if (mounted) setState(() => _isLoadingWeather = true);

    if (widget.deviceDbId.isEmpty) {
      if (mounted) {
        setState(() {
          _currentAddress = '未選擇設備';
          _forecastList = [];
          _isLoadingWeather = false;
        });
      }
      return;
    }

    // ─── 第 1 階段：獨立讀取 Supabase 安裝區域與備援狀態 ───
    JsonMap? data;
    try {
      data = await _supabase
          .from('devices')
          .select('address, is_storm_backup_mode')
          .eq('id', widget.deviceDbId)
          .maybeSingle();
    } catch (dbErr) {
      debugPrint('⚠️ 讀取設備區域失敗: $dbErr');
      if (mounted) setState(() => _isLoadingWeather = false);
      return;
    }

    final String rawAddr = (data?['address'] ?? '').toString().trim();
    final bool stormMode = data?['is_storm_backup_mode'] ?? false;
    final bool isAddrUnset = rawAddr.isEmpty ||
        rawAddr == '尚未設定' ||
        rawAddr == '未設定安裝區域' ||
        rawAddr == '未設定安裝地址';

    if (isAddrUnset) {
      if (mounted) {
        setState(() {
          _isStormBackupMode = stormMode;
          _currentAddress = '尚未設定安裝區域';
          _forecastList = [];
          _isLoadingWeather = false;
        });
      }
      return;
    }

    // 🎯 讀到地址後立即更新畫面，確保即使氣象署伺服器異常也不會影響地址與備援開關狀態顯示
    if (mounted) {
      setState(() {
        _isStormBackupMode = stormMode;
        _currentAddress = rawAddr;
      });
    }

    // ─── 第 2 階段：請求中央氣象署 36 小時預報（含自動重試與快取保留保護） ───
    final String city = rawAddr.length >= 3 ? rawAddr.substring(0, 3) : rawAddr;
    final String cwaCityName = city.replaceAll('台', '臺');
    final Uri uri = Uri.parse(
      'https://opendata.cwa.gov.tw/api/v1/rest/datastore/F-C0032-001?Authorization=$cwaApiKey&locationName=$cwaCityName',
    );

    final http.Client client = http.Client();
    try {
      final http.Response? response = await _getCwaForecastWithRetry(client, uri, maxAttempts: 2);

      if (response != null) {
        final jsonResult = jsonDecode(response.body);
        final List locationList = (jsonResult['records']?['location'] as List?) ?? [];

        if (locationList.isNotEmpty) {
          final List weatherElements = locationList.first['weatherElement'] as List;
          List timeSeriesWx = [];
          List timeSeriesPoP = [];
          List timeSeriesMinT = [];
          List timeSeriesMaxT = [];

          for (final element in weatherElements) {
            final String name = element['elementName'];
            if (name == 'Wx') timeSeriesWx = element['time'];
            if (name == 'PoP') timeSeriesPoP = element['time'];
            if (name == 'MinT') timeSeriesMinT = element['time'];
            if (name == 'MaxT') timeSeriesMaxT = element['time'];
          }

          final List<_CwaPeriodSlot> slots = [];
          for (int j = 0; j < timeSeriesWx.length; j++) {
            slots.add(_CwaPeriodSlot(
              start: DateTime.parse(timeSeriesWx[j]['startTime']).subtract(const Duration(seconds: 1)),
              end: DateTime.parse(timeSeriesWx[j]['endTime']),
              wx: timeSeriesWx[j]['parameter']['parameterName'] ?? '',
              pop: j < timeSeriesPoP.length ? (timeSeriesPoP[j]['parameter']['parameterName'] ?? '0') : '0',
              minT: j < timeSeriesMinT.length ? (timeSeriesMinT[j]['parameter']['parameterName'] ?? '25') : '25',
              maxT: j < timeSeriesMaxT.length ? (timeSeriesMaxT[j]['parameter']['parameterName'] ?? '30') : '30',
            ));
          }

          final ForecastList tempList = [];
          final DateTime now = DateTime.now();

          for (int i = 0; i < 24; i++) {
            final DateTime targetTime = now.add(Duration(hours: i));
            final String hourLabel = '${targetTime.hour.toString().padLeft(2, '0')}:00';

            String wx = '晴時多雲';
            String pop = '0';
            String minT = '25';
            String maxT = '30';

            for (final slot in slots) {
              if (targetTime.isAfter(slot.start) && targetTime.isBefore(slot.end)) {
                wx = slot.wx;
                pop = slot.pop;
                minT = slot.minT;
                maxT = slot.maxT;
                break;
              }
            }

            tempList.add({
              'time': hourLabel,
              'wx': wx,
              'pop': '$pop%',
              'temp': '$minT~$maxT°C',
            });
          }

          if (mounted) {
            setState(() {
              _forecastList = tempList;
              _isLoadingWeather = false;
            });
          }
          return;
        }
      }

      // 若重試 2 次仍無回應：保留先前已載入的預報列表（不強制清空），僅關閉載入轉圈
      if (mounted) setState(() => _isLoadingWeather = false);
    } catch (e) {
      debugPrint('⚠️ 解析天氣預報失敗: $e');
      if (mounted) setState(() => _isLoadingWeather = false);
    } finally {
      client.close();
    }
  }

  IconData _getWeatherIcon(String wx) {
    if (wx.contains('雷')) return Icons.thunderstorm_rounded;
    if (wx.contains('雨')) return Icons.umbrella_rounded;
    if (wx.contains('雲') || wx.contains('陰')) return Icons.cloud_rounded;
    return Icons.wb_sunny_rounded;
  }

  Color _getWeatherIconColor(String wx) {
    if (wx.contains('雷')) return const Color(0xFFC084FC);
    if (wx.contains('雨')) return const Color(0xFF38BDF8);
    if (wx.contains('雲') || wx.contains('陰')) return const Color(0xFF94A3B8);
    return _kAccentAmber;
  }

  void _confirmEnableStormBackup() {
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
              side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 1.2),
            ),
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: _kAccentRed, size: 22),
                SizedBox(width: 8),
                Text('開啟備援模式', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
              ],
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: const Text(
                '確定要開啟「惡劣天氣備援模式」嗎？\n系統將暫停 TOU 排程並立即為電池充電保持滿電狀態。',
                style: TextStyle(fontSize: 13, color: Colors.white70, height: 1.5),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消', style: TextStyle(color: Colors.white54)),
              ),
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  _enableStormBackupMode();
                },
                child: const Text('確定開啟', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildWeatherGlassCard({required Widget child}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          decoration: BoxDecoration(
            color: _kDarkCardBg.withValues(alpha: _kWeatherCardOpacity),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: Colors.white.withValues(alpha: _kWeatherCardBorderOpacity),
              width: 1.2,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 16.0),
          child: Material(
            type: MaterialType.transparency,
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isWide = context.useWideLayout;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        extendBody: true,
        backgroundColor: Colors.black,
        appBar: _buildObsidianAppBar(context, '惡劣天氣提醒', transparent: true),
        body: SizedBox.expand(
          child: Stack(
            children: [
              Positioned.fill(
                child: Image.asset('assets/weather_full_bg.png', fit: BoxFit.cover),
              ),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        _kBgTop.withValues(alpha: 0.55),
                        _kBgBottom.withValues(alpha: 0.90),
                      ],
                    ),
                  ),
                ),
              ),
              SafeArea(
                bottom: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 12.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(height: isWide ? _kTopSpacingWide : _kTopSpacingCompact),

                      // ─── 第一張卡片：惡劣天氣提醒與備援模式開關 ───
                      _buildWeatherGlassCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              title: const Text('惡劣天氣提醒', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
                              subtitle: Text(
                                GlobalState.isBackupProtectionEnabled ? '已開啟自動預警推播' : '已關閉預警推播',
                                style: const TextStyle(fontSize: 12, color: Colors.white60),
                              ),
                              activeThumbColor: Colors.black,
                              activeTrackColor: _kAccentTeal,
                              inactiveThumbColor: Colors.white60,
                              inactiveTrackColor: Colors.white12,
                              value: GlobalState.isBackupProtectionEnabled,
                              onChanged: _updateBackupProtectionToggle,
                            ),
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                color: _kAccentAmber.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: _kAccentAmber.withValues(alpha: 0.30)),
                              ),
                              child: const Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(Icons.gpp_good_rounded, color: _kAccentAmber, size: 18),
                                  SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '啟用「惡劣天氣備援模式」，系統將暫停時間電價(TOU)排程並開始對電池進行充電，盡可能將電池維持在高儲備量狀態。',
                                      style: TextStyle(fontSize: 11.5, color: Colors.white, height: 1.45, fontWeight: FontWeight.w500),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.red.shade600,
                                  disabledBackgroundColor: Colors.white.withValues(alpha: 0.12),
                                  foregroundColor: Colors.white,
                                  disabledForegroundColor: Colors.white54,
                                  padding: const EdgeInsets.symmetric(vertical: 13),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                  elevation: 0,
                                ),
                                onPressed: (_isStormBackupMode || _isEnablingBackup)
                                    ? null
                                    : (widget.isRootOrOwner
                                        ? _confirmEnableStormBackup
                                        : () => _showSettingsSnackBar(
                                              context,
                                              '權限不足，無法執行此功能',
                                              bgColor: Colors.orange.shade800,
                                            )),
                                child: Text(
                                  _isEnablingBackup
                                      ? '派發指令中...'
                                      : (_isStormBackupMode ? '⚡ 已開啟「惡劣天氣備援模式」' : '開啟「惡劣天氣備援模式」'),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),

                      // ─── 第二張卡片：未來 24 小時天氣預測 ───
                      _buildWeatherGlassCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('📍 未來 24 小時天氣預測', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
                                IconButton(
                                  icon: const Icon(Icons.refresh_rounded, color: _kAccentTeal, size: 20),
                                  constraints: const BoxConstraints(),
                                  padding: EdgeInsets.zero,
                                  onPressed: _fetchAddressAnd3HourForecast,
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '設備安裝區域：$_currentAddress',
                              style: const TextStyle(fontSize: 12, color: Colors.white60, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 14),
                            _isLoadingWeather
                                ? const Center(
                                    child: Padding(
                                      padding: EdgeInsets.all(20.0),
                                      child: CircularProgressIndicator(color: _kAccentTeal),
                                    ),
                                  )
                                : _forecastList.isEmpty
                                    ? Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(20),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(alpha: 0.25),
                                          borderRadius: BorderRadius.circular(12),
                                        ),
                                        child: Text(
                                          _currentAddress == '尚未設定安裝區域'
                                              ? '尚未設定設備安裝區域，請先至「設備資訊」設定'
                                              : '中央氣象署連線繁忙，請點擊右上角重新整理再試',
                                          style: const TextStyle(color: Colors.white54, fontSize: 13),
                                          textAlign: TextAlign.center,
                                        ),
                                      )
                                    : SizedBox(
                                        height: 112,
                                        child: ListView.builder(
                                          scrollDirection: Axis.horizontal,
                                          itemCount: _forecastList.length,
                                          itemBuilder: (context, index) {
                                            final item = _forecastList[index];
                                            final String wx = item['wx'] ?? '';

                                            return Container(
                                              width: 80,
                                              margin: const EdgeInsets.only(right: 8),
                                              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                                              decoration: BoxDecoration(
                                                color: Colors.black.withValues(alpha: 0.26),
                                                borderRadius: BorderRadius.circular(12),
                                                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                                              ),
                                              child: Column(
                                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                                children: [
                                                  Text(
                                                    item['time'] ?? '',
                                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.white70),
                                                  ),
                                                  Icon(_getWeatherIcon(wx), color: _getWeatherIconColor(wx), size: 26),
                                                  Row(
                                                    mainAxisAlignment: MainAxisAlignment.center,
                                                    children: [
                                                      const Icon(Icons.water_drop_rounded, size: 10, color: Color(0xFF38BDF8)),
                                                      const SizedBox(width: 2),
                                                      Text(
                                                        item['pop'] ?? '0%',
                                                        style: const TextStyle(fontSize: 10, color: Color(0xFF38BDF8), fontWeight: FontWeight.w600),
                                                      ),
                                                    ],
                                                  ),
                                                  Text(
                                                    item['temp'] ?? '',
                                                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 11.5),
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
                      // ─── 底部極簡天氣資訊來源標示（方案 A）───
                      Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.cloud_done_outlined,
                              size: 13.5,
                              color: Colors.white.withValues(alpha: 0.40),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '天氣資訊來源：交通部中央氣象署開放資料平臺',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.white.withValues(alpha: 0.40),
                                letterSpacing: 0.3,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 28),
                    ],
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