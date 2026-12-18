import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/audit_logger.dart';

// 🎯 單層 typedef 別名，徹底避免複製貼上時雙層角括號遺失
typedef JsonRecord = Map<String, dynamic>;
typedef JsonRecordList = List<JsonRecord>;
typedef JsonRecordLookup = Map<String, JsonRecord>;
typedef AuthSubscription = StreamSubscription<AuthState>;

// 曜石黑手機版專屬色票
const Color _kBgTop = Color(0xFF0A0E14);
const Color _kBgBottom = Color(0xFF030406);
const Color _kAppBarBg = Color(0xFF0F141C);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kInputFillBg = Color(0xFF141A23);
const Color _kAccentTeal = Color(0xFF2DD4BF);
const Color _kPrimaryBtnTeal = Color(0xFF0D9488);
const Color _kAccentGreen = Color(0xFF4ADE80);
const Color _kAccentAmber = Color(0xFFFBBF24);
const Color _kAccentBlue = Color(0xFF60A5FA);
const Color _kAccentRed = Color(0xFFF87171);
const Color _kAccentPurple = Color(0xFFC084FC);
const Color _kAccentSky = Color(0xFF38BDF8);

// 網頁版深色毛玻璃彈窗共用色票（對齊 web_admin_screen.dart）
const Color _kGlassDialogBg = Color(0xFF141B24);
const Color _kGlassSurfaceBg = Color(0xFF1A232E);
const Color _kGlassInputBg = Color(0xFF0D131A);
const Color _kGlassTableHeaderBg = Color(0xFF1E2836);
const Color _kGlassRowEvenBg = Color(0xFF131A23);
const Color _kGlassRowOddBg = Color(0xFF18212D);
const Color _kGlassMutedText = Color(0xFF94A3B8);

// 🛡️ 統一判斷例外是否屬於「登入逾期 / 憑證失效 / 未授權」
bool _isAuthExpiredError(Object error) {
  final String msg = error.toString().toLowerCase();
  return msg.contains('jwt') ||
      msg.contains('401') ||
      msg.contains('unauthorized') ||
      msg.contains('not authenticated') ||
      msg.contains('permission denied') ||
      msg.contains('invalid claim') ||
      msg.contains('refresh_token') ||
      msg.contains('session');
}

// 🛡️ 判斷是否為退到背景瞬間的暫時性網路中斷（靜默刷新時不顯示紅框）
bool _isTransientSocketError(Object error) {
  final String msg = error.toString().toLowerCase();
  return msg.contains('socketexception') ||
      msg.contains('connection abort') ||
      msg.contains('software caused connection abort') ||
      msg.contains('clientexception') ||
      msg.contains('failed host lookup');
}

// ==========================================
// 📊 網路連線與通訊品質智慧評估模型（手機版 & 網頁版共用）
// ==========================================
enum _LinkQualityTier {
  excellent, // 優良：長連線 ≥30 分鐘且收發應答率 ≥90%
  good, // 穩定：連線正常觀察中 (5~30 分鐘或應答率 75%~89%)
  unstable, // 不穩 / 剛重連：未滿 5 分鐘、應答率偏低或佇列堆積
  serialIssue, // 串口異常：DTU 網路在線但逆變器無回傳 (發多收零)
  offline, // 離線：未連上 EMQX Broker
}

class _DtuLinkAssessment {
  final _LinkQualityTier tier;
  final String badgeLabel;
  final String detailReason;
  final String uptimeShort;
  final String connectedAtFull;
  final int recvCount;
  final int sendCount;
  final int? replyRatePercent;

  const _DtuLinkAssessment({
    required this.tier,
    required this.badgeLabel,
    required this.detailReason,
    required this.uptimeShort,
    required this.connectedAtFull,
    required this.recvCount,
    required this.sendCount,
    this.replyRatePercent,
  });

  Color get darkColor {
    switch (tier) {
      case _LinkQualityTier.excellent:
        return _kAccentGreen;
      case _LinkQualityTier.good:
        return _kAccentTeal;
      case _LinkQualityTier.unstable:
        return _kAccentAmber;
      case _LinkQualityTier.serialIssue:
        return _kAccentPurple;
      case _LinkQualityTier.offline:
        return _kAccentRed;
    }
  }

  IconData get signalIcon {
    switch (tier) {
      case _LinkQualityTier.excellent:
        return Icons.signal_cellular_alt_rounded;
      case _LinkQualityTier.good:
        return Icons.signal_cellular_alt_2_bar_rounded;
      case _LinkQualityTier.unstable:
        return Icons.signal_cellular_alt_1_bar_rounded;
      case _LinkQualityTier.serialIssue:
        return Icons.cable_rounded;
      case _LinkQualityTier.offline:
        return Icons.signal_cellular_off_rounded;
    }
  }
}

int _toSafeInt(dynamic val) {
  if (val == null) return 0;
  if (val is int) return val;
  if (val is num) return val.toInt();
  return int.tryParse(val.toString()) ?? 0;
}

String _formatDateTimeFull(dynamic raw) {
  if (raw == null) return '--';
  final DateTime? dt = DateTime.tryParse(raw.toString())?.toLocal();
  if (dt == null) return raw.toString();
  return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')} '
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
}

_DtuLinkAssessment _evaluateDtuLinkQuality(JsonRecord? client) {
  final bool online = client != null && (client['connected'] ?? true) == true;
  if (!online) {
    return const _DtuLinkAssessment(
      tier: _LinkQualityTier.offline,
      badgeLabel: '離線',
      detailReason: '目前未與 EMQX Broker 建立連線',
      uptimeShort: '未連線',
      connectedAtFull: '--',
      recvCount: 0,
      sendCount: 0,
    );
  }

  final DateTime? connectedDt =
      DateTime.tryParse((client['connected_at'] ?? '').toString())?.toLocal();
  final Duration uptime = connectedDt != null
      ? DateTime.now().difference(connectedDt)
      : Duration.zero;
  final int uptimeMins = uptime.isNegative ? 0 : uptime.inMinutes;

  String uptimeText = '--';
  if (connectedDt != null) {
    if (uptime.isNegative || uptime.inSeconds < 60) {
      uptimeText = '${uptime.isNegative ? 0 : uptime.inSeconds}秒';
    } else if (uptime.inDays > 0) {
      uptimeText = '${uptime.inDays}天${uptime.inHours % 24}時';
    } else if (uptime.inHours > 0) {
      uptimeText = '${uptime.inHours}時${uptime.inMinutes % 60}分';
    } else {
      uptimeText = '${uptime.inMinutes}分';
    }
  }

  final int recv = _toSafeInt(client['recv_msg'] ?? client['recv_cnt']);
  final int send = _toSafeInt(client['send_msg'] ?? client['send_cnt']);
  final int mqueue = _toSafeInt(client['mqueue_len']);
  final int inflight = _toSafeInt(client['inflight_cnt']);

  final double? ratio = send > 0 ? (recv / send) : null;
  final int? ratePct =
      ratio != null ? (ratio * 100).round().clamp(0, 100) : null;

  // 1. 判定 RS232 串口無回應：雲端已發送 >= 8 筆輪詢，但回傳率低於 30%
  if (send >= 8 && ratio != null && ratio < 0.30) {
    return _DtuLinkAssessment(
      tier: _LinkQualityTier.serialIssue,
      badgeLabel: '串口異常',
      detailReason:
          'DTU 網路在線，但逆變器無回傳資料 (應答率 ${ratePct ?? 0}%)，請檢查 RS232 排線或鮑率',
      uptimeShort: uptimeText,
      connectedAtFull: _formatDateTimeFull(client['connected_at']),
      recvCount: recv,
      sendCount: send,
      replyRatePercent: ratePct,
    );
  }

  // 2. 判定佇列壅塞或應答率偏低 (< 75%)
  if (mqueue > 5 ||
      inflight > 5 ||
      (send >= 8 && ratio != null && ratio < 0.75)) {
    return _DtuLinkAssessment(
      tier: _LinkQualityTier.unstable,
      badgeLabel: '不穩',
      detailReason:
          '封包應答率偏低 (${ratePct ?? 100}%) 或有訊息堆積，現場網路可能存在延遲或掉包',
      uptimeShort: uptimeText,
      connectedAtFull: _formatDateTimeFull(client['connected_at']),
      recvCount: recv,
      sendCount: send,
      replyRatePercent: ratePct,
    );
  }

  // 3. 剛連線未滿 5 分鐘（剛上電或剛發生瞬斷重連）
  if (uptimeMins < 5) {
    return _DtuLinkAssessment(
      tier: _LinkQualityTier.unstable,
      badgeLabel: '剛重連',
      detailReason: '連線未滿 5 分鐘 ($uptimeText)，若頻繁出現代表現場網路有瞬斷重連現象',
      uptimeShort: uptimeText,
      connectedAtFull: _formatDateTimeFull(client['connected_at']),
      recvCount: recv,
      sendCount: send,
      replyRatePercent: ratePct,
    );
  }

  // 4. 持續連線 >= 30 分鐘且收發對稱 (>= 90%) -> 優良
  if (uptimeMins >= 30 && (ratio == null || ratio >= 0.90)) {
    return _DtuLinkAssessment(
      tier: _LinkQualityTier.excellent,
      badgeLabel: '優良',
      detailReason:
          '已穩定連線 $uptimeText${ratePct != null ? "，封包應答率 $ratePct%" : ""}',
      uptimeShort: uptimeText,
      connectedAtFull: _formatDateTimeFull(client['connected_at']),
      recvCount: recv,
      sendCount: send,
      replyRatePercent: ratePct,
    );
  }

  // 5. 其餘正常連線狀態 (5~30 分鐘或應答率 75%~89%) -> 穩定
  return _DtuLinkAssessment(
    tier: _LinkQualityTier.good,
    badgeLabel: '穩定',
    detailReason:
        '連線正常 ($uptimeText)${ratePct != null ? "，封包應答率 $ratePct%" : ""}',
    uptimeShort: uptimeText,
    connectedAtFull: _formatDateTimeFull(client['connected_at']),
    recvCount: recv,
    sendCount: send,
    replyRatePercent: ratePct,
  );
}

// ==========================================
// 📱 1. 手機版（窄版單欄 & 寬版雙欄自適應）曜石黑極簡監控頁
//    支援「系統管理員(root)」與「系統管理員」存取
// ==========================================
class DtuConnectionStatusScreen extends StatefulWidget {
  final String? initialSearchSn;

  const DtuConnectionStatusScreen({
    super.key,
    this.initialSearchSn,
  });

  @override
  State<DtuConnectionStatusScreen> createState() =>
      _DtuConnectionStatusScreenState();
}

class _DtuConnectionStatusScreenState extends State<DtuConnectionStatusScreen>
    with WidgetsBindingObserver {
  late final TextEditingController _searchController;

  bool _isCheckingRole = true;
  bool _isVerifiedRoot = false;
  bool _isLoading = true;
  bool _autoRefresh = false;
  bool _isClosingOnSignOut = false;
  bool _isAppInForeground = true;

  String? _errorMessage;
  String _lastUpdatedStr = '--';
  Timer? _refreshTimer;
  Timer? _resumeDelayTimer;
  AuthSubscription? _authSubscription;

  String _filterTab = 'all_devices';
  String? _kickingClientId;

  JsonRecordList _registeredDevices = [];
  JsonRecordLookup _emqxClientsById = {};
  JsonRecordList _unmatchedClients = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _searchController = TextEditingController(
      text: widget.initialSearchSn?.trim() ?? '',
    );
    _listenAuthState();
    _verifyRootAndLoad();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _authSubscription?.cancel();
    _refreshTimer?.cancel();
    _resumeDelayTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _listenAuthState() {
    _authSubscription = Supabase.instance.client.auth.onAuthStateChange.listen(
      (AuthState data) {
        if (data.event == AuthChangeEvent.signedOut || data.session == null) {
          _closeOnSessionExpired();
        }
      },
    );
  }

  void _closeOnSessionExpired() {
    if (_isClosingOnSignOut || !mounted) return;
    _isClosingOnSignOut = true;
    _refreshTimer?.cancel();
    _resumeDelayTimer?.cancel();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final NavigatorState nav = Navigator.of(context);
      if (nav.canPop()) {
        nav.pop();
      }
    });
  }

  bool _hasActiveSession() {
    final SupabaseClient supabase = Supabase.instance.client;
    return supabase.auth.currentSession != null &&
        supabase.auth.currentUser != null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _isAppInForeground = false;
      _refreshTimer?.cancel();
      _resumeDelayTimer?.cancel();
    } else if (state == AppLifecycleState.resumed) {
      _isAppInForeground = true;
      if (!_hasActiveSession()) {
        _closeOnSessionExpired();
        return;
      }
      _resumeDelayTimer?.cancel();
      _resumeDelayTimer = Timer(const Duration(milliseconds: 1200), () {
        if (!mounted || !_isAppInForeground) return;
        if (!_hasActiveSession()) {
          _closeOnSessionExpired();
          return;
        }
        if (_isVerifiedRoot) {
          _fetchStatusData(silent: true);
          if (_autoRefresh) {
            _startPeriodicTimer();
          }
        }
      });
    }
  }

  void _startPeriodicTimer() {
    _refreshTimer?.cancel();
    if (!_autoRefresh || !_isVerifiedRoot || !_isAppInForeground) return;
    _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && !_isLoading && _isAppInForeground) {
        _fetchStatusData(silent: true);
      }
    });
  }

  Future<void> _verifyRootAndLoad() async {
    if (!_hasActiveSession()) {
      _closeOnSessionExpired();
      return;
    }

    try {
      final User? user = Supabase.instance.client.auth.currentUser;
      if (user == null) {
        _closeOnSessionExpired();
        return;
      }

      final JsonRecord? profile = await Supabase.instance.client
          .from('profiles')
          .select('role')
          .eq('id', user.id)
          .maybeSingle();

      final String role = (profile?['role'] ?? '').toString();
      final bool isAdmin = role.contains('系統管理員') || role == 'admin';

      if (!mounted) return;
      setState(() {
        _isCheckingRole = false;
        _isVerifiedRoot = isAdmin;
      });

      if (isAdmin) {
        await _fetchStatusData();
      } else {
        setState(() => _isLoading = false);
      }
    } catch (e) {
      if (!_hasActiveSession() || _isAuthExpiredError(e)) {
        _closeOnSessionExpired();
        return;
      }
      if (mounted) {
        setState(() {
          _isCheckingRole = false;
          _isVerifiedRoot = false;
          _isLoading = false;
          _errorMessage = '權限驗證失敗，請檢查網路連線';
        });
      }
    }
  }

  void _toggleAutoRefresh(bool enabled) {
    _refreshTimer?.cancel();
    setState(() => _autoRefresh = enabled);
    if (enabled && _isVerifiedRoot) {
      _startPeriodicTimer();
    }
  }

  Future<void> _fetchStatusData({bool silent = false}) async {
    if (!_isVerifiedRoot || _isClosingOnSignOut) return;

    if (!_hasActiveSession()) {
      _closeOnSessionExpired();
      return;
    }

    if (!silent && mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final SupabaseClient supabase = Supabase.instance.client;

      final List<dynamic> results = await Future.wait([
        supabase.rpc('get_all_devices_admin'),
        supabase.functions.invoke(
          'emqx-client-status',
          body: {'action': 'list'},
        ),
      ]);

      final List<dynamic> rawDevices = results[0] as List<dynamic>;
      final FunctionResponse fnRes = results[1] as FunctionResponse;
      final dynamic fnData = fnRes.data is String
          ? jsonDecode(fnRes.data as String)
          : fnRes.data;

      if (fnRes.status == 401 || fnRes.status == 403) {
        _closeOnSessionExpired();
        return;
      }

      if (fnRes.status != 200 ||
          fnData is! Map ||
          fnData['success'] != true) {
        throw Exception(
          fnData is Map ? (fnData['message'] ?? 'EMQX API 讀取失敗') : 'EMQX 服務無回應',
        );
      }

      final List<dynamic> rawClients =
          (fnData['clients'] as List<dynamic>?) ?? [];
      final JsonRecordLookup clientMap = {};
      for (final dynamic item in rawClients) {
        if (item is Map) {
          final JsonRecord m = JsonRecord.from(item);
          final String cid = (m['clientid'] ?? '').toString();
          if (cid.isNotEmpty) {
            clientMap[cid] = m;
          }
        }
      }

      final JsonRecordList devices = rawDevices
          .map((dynamic e) => JsonRecord.from(e as Map))
          .toList();
      final Set<String> registeredSns = devices
          .map((JsonRecord d) => (d['sn'] ?? '').toString())
          .where((String s) => s.isNotEmpty)
          .toSet();

      final JsonRecordList others = clientMap.values
          .where(
            (JsonRecord c) =>
                !registeredSns.contains((c['clientid'] ?? '').toString()),
          )
          .toList();

      final DateTime now = DateTime.now();
      final String timeStr =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

      if (mounted) {
        setState(() {
          _registeredDevices = devices;
          _emqxClientsById = clientMap;
          _unmatchedClients = others;
          _lastUpdatedStr = timeStr;
          _errorMessage = null;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('手機版讀取 EMQX 狀態失敗: $e');
      if (!_hasActiveSession() || _isAuthExpiredError(e)) {
        _closeOnSessionExpired();
        return;
      }
      if (silent &&
          (!_isAppInForeground || _isTransientSocketError(e)) &&
          _registeredDevices.isNotEmpty) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      if (mounted) {
        setState(() {
          _errorMessage = e.toString().replaceAll('Exception: ', '');
          _isLoading = false;
        });
      }
    }
  }

  void _showDarkSnackBar(String msg, {Color bgColor = _kPrimaryBtnTeal}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            msg,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          backgroundColor: bgColor,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _kickClient(String clientId) async {
    if (!_isVerifiedRoot) return;
    if (!_hasActiveSession()) {
      _closeOnSessionExpired();
      return;
    }

    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: _kGlassDialogBg.withValues(alpha: 0.95),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: _kAccentRed.withValues(alpha: 0.45),
              width: 1.2,
            ),
          ),
          title: const Row(
            children: [
              Icon(Icons.link_off_rounded, color: _kAccentRed, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  '重置連線確認',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            '確定中斷「$clientId」並讓設備自動重連？',
            style: const TextStyle(
              fontSize: 13,
              height: 1.45,
              color: Colors.white70,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(
                '確定重連',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;
    if (!_hasActiveSession()) {
      _closeOnSessionExpired();
      return;
    }

    setState(() => _kickingClientId = clientId);
    try {
      final FunctionResponse res =
          await Supabase.instance.client.functions.invoke(
        'emqx-client-status',
        body: {'action': 'kick', 'clientid': clientId},
      );
      if (res.status == 401 || res.status == 403) {
        _closeOnSessionExpired();
        return;
      }
      final dynamic data = res.data is String
          ? jsonDecode(res.data as String)
          : res.data;
      if (res.status != 200 || data['success'] != true) {
        throw Exception(data['message'] ?? '踢除失敗');
      }

      await logUserAction(
        '踢除MQTT連線',
        details: '管理員於手機App重置了 Client ($clientId) 連線',
      );
      _showDarkSnackBar('${data['message']}');
      await Future.delayed(const Duration(milliseconds: 800));
      await _fetchStatusData(silent: true);
    } catch (e) {
      if (!_hasActiveSession() || _isAuthExpiredError(e)) {
        _closeOnSessionExpired();
        return;
      }
      _showDarkSnackBar('操作失敗: $e', bgColor: Colors.redAccent);
    } finally {
      if (mounted) setState(() => _kickingClientId = null);
    }
  }

  BoxDecoration _darkCardDecoration({Color? borderColor}) {
    return BoxDecoration(
      color: _kDarkCardBg.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
        color: borderColor ?? Colors.white.withValues(alpha: 0.12),
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.28),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    );
  }

  Widget _buildDarkFilterChip({
    required String tabKey,
    required String label,
    required int count,
    required Color activeColor,
  }) {
    final bool isSelected = _filterTab == tabKey;
    return Padding(
      padding: const EdgeInsets.only(right: 6.0),
      child: ChoiceChip(
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
        label: Text(
          '$label ($count)',
          maxLines: 1,
          style: TextStyle(
            color: isSelected ? Colors.black : Colors.white70,
            fontWeight: FontWeight.bold,
            fontSize: 11.5,
          ),
        ),
        selected: isSelected,
        selectedColor: activeColor,
        backgroundColor: _kDarkCardBg.withValues(alpha: 0.8),
        showCheckmark: false,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: isSelected
                ? activeColor
                : Colors.white.withValues(alpha: 0.14),
          ),
        ),
        onSelected: (_) => setState(() => _filterTab = tabKey),
      ),
    );
  }

  Widget _buildDarkSearchField() {
    return TextField(
      controller: _searchController,
      onChanged: (_) => setState(() {}),
      style: const TextStyle(color: Colors.white, fontSize: 13),
      cursorColor: _kAccentTeal,
      decoration: InputDecoration(
        hintText: '搜尋序號、名稱、IP...',
        hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
        prefixIcon: const Icon(
          Icons.search_rounded,
          color: _kAccentTeal,
          size: 18,
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 36,
          minHeight: 34,
        ),
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.clear_rounded,
                  size: 16,
                  color: Colors.white54,
                ),
                onPressed: () {
                  _searchController.clear();
                  setState(() {});
                },
              )
            : null,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 9,
          horizontal: 12,
        ),
        filled: true,
        fillColor: _kInputFillBg,
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(
            color: Colors.white.withValues(alpha: 0.14),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: const BorderSide(
            color: _kAccentTeal,
            width: 1.3,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int totalRegistered = _registeredDevices.length;
    final int onlineRegistered = _registeredDevices.where((JsonRecord d) {
      final String sn = (d['sn'] ?? '').toString();
      final JsonRecord? client = _emqxClientsById[sn];
      return client != null && (client['connected'] ?? true) == true;
    }).length;
    final int offlineRegistered = totalRegistered - onlineRegistered;
    final int otherCount = _unmatchedClients.length;

    final String query = _searchController.text.trim().toLowerCase();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.light,
          titleSpacing: 4,
          title: Row(
            children: [
              const Text(
                'DTU 連線狀況',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (_isVerifiedRoot && _lastUpdatedStr != '--') ...[
                const SizedBox(width: 8),
                Text(
                  _lastUpdatedStr,
                  style: const TextStyle(
                    color: Colors.white38,
                    fontSize: 11,
                    fontWeight: FontWeight.normal,
                  ),
                ),
              ],
            ],
          ),
          backgroundColor: _kAppBarBg.withValues(alpha: 0.94),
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
            if (_isVerifiedRoot) ...[
              Tooltip(
                message: _autoRefresh ? '已開啟 15 秒自動刷新' : '開啟 15 秒自動刷新',
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _toggleAutoRefresh(!_autoRefresh),
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _autoRefresh
                          ? _kAccentTeal.withValues(alpha: 0.18)
                          : Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _autoRefresh ? _kAccentTeal : Colors.white24,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.autorenew_rounded,
                          size: 13.5,
                          color: _autoRefresh ? _kAccentTeal : Colors.white54,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '15秒',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: _autoRefresh ? _kAccentTeal : Colors.white54,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: '刷新',
                visualDensity: VisualDensity.compact,
                icon: _isLoading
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
                onPressed: _isLoading ? null : () => _fetchStatusData(),
              ),
              const SizedBox(width: 6),
            ],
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
                            decoration: _darkCardDecoration(
                              borderColor: _kAccentRed.withValues(alpha: 0.45),
                            ),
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
                                  '僅限系統管理員存取',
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
                          constraints: const BoxConstraints(maxWidth: 1040),
                          child: LayoutBuilder(
                            builder: (
                              BuildContext context,
                              BoxConstraints constraints,
                            ) {
                              final bool isWideScreen =
                                  constraints.maxWidth >= 700;

                              final List<Widget> filterChips = [
                                _buildDarkFilterChip(
                                  tabKey: 'all_devices',
                                  label: '全部',
                                  count: totalRegistered,
                                  activeColor: _kAccentTeal,
                                ),
                                _buildDarkFilterChip(
                                  tabKey: 'online_devices',
                                  label: '在線',
                                  count: onlineRegistered,
                                  activeColor: _kAccentGreen,
                                ),
                                _buildDarkFilterChip(
                                  tabKey: 'offline_devices',
                                  label: '離線',
                                  count: offlineRegistered,
                                  activeColor: _kAccentRed,
                                ),
                                _buildDarkFilterChip(
                                  tabKey: 'other_clients',
                                  label: '其他',
                                  count: otherCount,
                                  activeColor: _kAccentBlue,
                                ),
                              ];

                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (isWideScreen)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        12,
                                        16,
                                        8,
                                      ),
                                      child: Row(
                                        children: [
                                          ...filterChips,
                                          const Spacer(),
                                          SizedBox(
                                            width: 260,
                                            child: _buildDarkSearchField(),
                                          ),
                                        ],
                                      ),
                                    )
                                  else ...[
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        10,
                                        16,
                                        6,
                                      ),
                                      child: _buildDarkSearchField(),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 2,
                                      ),
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: Row(children: filterChips),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                  ],
                                  if (_errorMessage != null)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 4,
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _kAccentRed.withValues(
                                            alpha: 0.12,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: _kAccentRed.withValues(
                                              alpha: 0.4,
                                            ),
                                          ),
                                        ),
                                        child: Text(
                                          '讀取異常：$_errorMessage',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Color(0xFFFCA5A5),
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Expanded(
                                    child: RefreshIndicator(
                                      color: _kAccentTeal,
                                      backgroundColor: _kDarkCardBg,
                                      onRefresh: () =>
                                          _fetchStatusData(silent: true),
                                      child: _isLoading
                                          ? const Center(
                                              child: CircularProgressIndicator(
                                                color: _kAccentTeal,
                                              ),
                                            )
                                          : _filterTab == 'other_clients'
                                              ? _buildMobileOtherClientsList(
                                                  query,
                                                  isWideScreen,
                                                )
                                              : _buildMobileRegisteredList(
                                                  query,
                                                  isWideScreen,
                                                ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileRegisteredList(String query, bool isWideScreen) {
    final JsonRecordList filtered = _registeredDevices.where((JsonRecord d) {
      final String sn = (d['sn'] ?? '').toString();
      final JsonRecord? client = _emqxClientsById[sn];
      final bool isEmqxOnline =
          client != null && (client['connected'] ?? true) == true;

      if (_filterTab == 'online_devices' && !isEmqxOnline) return false;
      if (_filterTab == 'offline_devices' && isEmqxOnline) return false;

      if (query.isEmpty) return true;
      final String name = (d['name'] ?? '').toString().toLowerCase();
      final String dtuSn = (d['dtu_sn'] ?? '').toString().toLowerCase();
      final String owner = (d['owner_email'] ?? '').toString().toLowerCase();
      final String ip = (client?['ip_address'] ?? '').toString().toLowerCase();
      return sn.toLowerCase().contains(query) ||
          name.contains(query) ||
          dtuSn.contains(query) ||
          owner.contains(query) ||
          ip.contains(query);
    }).toList();

    filtered.sort((JsonRecord a, JsonRecord b) {
      final bool aOnline =
          _emqxClientsById.containsKey((a['sn'] ?? '').toString());
      final bool bOnline =
          _emqxClientsById.containsKey((b['sn'] ?? '').toString());
      if (aOnline != bOnline) return aOnline ? -1 : 1;
      return (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
    });

    if (filtered.isEmpty) {
      return ListView(
        children: const [
          SizedBox(height: 120),
          Center(
            child: Text(
              '無符合條件的設備',
              style: TextStyle(color: Colors.white38, fontSize: 13.5),
            ),
          ),
        ],
      );
    }

    if (isWideScreen) {
      return GridView.builder(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 500,
          mainAxisExtent: 174,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        itemCount: filtered.length,
        itemBuilder: (BuildContext context, int index) {
          return _buildMobileDeviceStatusCard(filtered[index]);
        },
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (BuildContext context, int index) {
        return _buildMobileDeviceStatusCard(filtered[index]);
      },
    );
  }

  Widget _buildMobileDeviceStatusCard(JsonRecord d) {
    final String sn = (d['sn'] ?? '').toString();
    final String dtuSn = (d['dtu_sn'] ?? '--').toString();
    final String devName = (d['name'] ?? '未命名設備').toString();
    final String ownerEmail = (d['owner_email'] ?? '--').toString();
    final bool dbOnline = d['is_online'] == true;

    final JsonRecord? client = _emqxClientsById[sn];
    final bool emqxOnline =
        client != null && (client['connected'] ?? true) == true;
    final _DtuLinkAssessment quality = _evaluateDtuLinkQuality(client);

    final String ipAddr = client != null
        ? '${client['ip_address'] ?? '--'}:${client['port'] ?? ''}'
        : '--';
    final String keepAlive =
        client != null ? '${client['keepalive'] ?? '--'}s' : '--';
    final String rateSuffix = quality.replyRatePercent != null
        ? ' (${quality.replyRatePercent}%)'
        : '';

    final Color qColor = quality.darkColor;
    final bool isKicking = _kickingClientId == sn;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: _darkCardDecoration(
        borderColor: emqxOnline
            ? qColor.withValues(alpha: 0.30)
            : Colors.white.withValues(alpha: 0.10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 7.5,
                height: 7.5,
                decoration: BoxDecoration(
                  color: qColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  devName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (emqxOnline != dbOnline)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: _kAccentAmber.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: _kAccentAmber.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      dbOnline ? 'DB:在線' : 'DB:離線',
                      maxLines: 1,
                      style: const TextStyle(
                        color: _kAccentAmber,
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              Tooltip(
                message: quality.detailReason,
                triggerMode: TooltipTriggerMode.tap,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: qColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: qColor.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(quality.signalIcon, size: 12, color: qColor),
                      const SizedBox(width: 4),
                      Text(
                        emqxOnline ? quality.badgeLabel : '離線',
                        maxLines: 1,
                        style: TextStyle(
                          color: qColor,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _buildDarkMetaRow(
            Icons.qr_code_rounded,
            '$sn  ·  $dtuSn',
            Colors.white70,
            monospace: true,
          ),
          const SizedBox(height: 3),
          _buildDarkMetaRow(
            Icons.person_outline_rounded,
            ownerEmail,
            _kAccentAmber,
          ),
          const SizedBox(height: 3),
          _buildDarkMetaRow(
            Icons.public_rounded,
            emqxOnline ? '$ipAddr  (心跳 $keepAlive)' : '未連線',
            emqxOnline ? _kAccentTeal : Colors.white38,
            monospace: emqxOnline,
          ),
          const SizedBox(height: 7),
          Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Tooltip(
                  message: emqxOnline
                      ? '連線建立: ${quality.connectedAtFull}'
                      : '',
                  triggerMode: TooltipTriggerMode.tap,
                  child: Text(
                    emqxOnline
                        ? '已連 ${quality.uptimeShort}  ·  收 ${quality.recvCount} / 發 ${quality.sendCount}$rateSuffix'
                        : '--',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: emqxOnline ? Colors.white70 : Colors.white38,
                      fontSize: 11,
                      fontWeight:
                          emqxOnline ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ),
              ),
              if (emqxOnline) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _kAccentRed,
                    side: BorderSide(
                      color: _kAccentRed.withValues(alpha: 0.55),
                    ),
                    backgroundColor: _kAccentRed.withValues(alpha: 0.06),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  onPressed: isKicking ? null : () => _kickClient(sn),
                  child: isKicking
                      ? const SizedBox(
                          width: 11,
                          height: 11,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: _kAccentRed,
                          ),
                        )
                      : const Text(
                          '重連',
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDarkMetaRow(
    IconData icon,
    String text,
    Color color, {
    bool monospace = false,
  }) {
    return Row(
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontFamily: monospace ? 'Courier' : null,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileOtherClientsList(String query, bool isWideScreen) {
    final JsonRecordList filtered = _unmatchedClients.where((JsonRecord c) {
      if (query.isEmpty) return true;
      final String cid = (c['clientid'] ?? '').toString().toLowerCase();
      final String ip = (c['ip_address'] ?? '').toString().toLowerCase();
      return cid.contains(query) || ip.contains(query);
    }).toList();

    if (filtered.isEmpty) {
      return ListView(
        children: const [
          SizedBox(height: 120),
          Center(
            child: Text(
              '無外部連線',
              style: TextStyle(color: Colors.white38, fontSize: 13.5),
            ),
          ),
        ],
      );
    }

    Widget buildOtherCard(JsonRecord c) {
      final String cid = (c['clientid'] ?? '').toString();
      final String ip = '${c['ip_address'] ?? '--'}:${c['port'] ?? ''}';
      final _DtuLinkAssessment q = _evaluateDtuLinkQuality(c);
      final bool isKicking = _kickingClientId == cid;

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: _darkCardDecoration(
          borderColor: _kAccentBlue.withValues(alpha: 0.28),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.devices_other_rounded,
              color: _kAccentBlue,
              size: 19,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    cid,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'Courier',
                      fontWeight: FontWeight.bold,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$ip  ·  已連 ${q.uptimeShort}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: _kAccentRed,
                side: BorderSide(color: _kAccentRed.withValues(alpha: 0.55)),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              onPressed: isKicking ? null : () => _kickClient(cid),
              child: const Text(
                '斷線',
                maxLines: 1,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      );
    }

    if (isWideScreen) {
      return GridView.builder(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 500,
          mainAxisExtent: 74,
          crossAxisSpacing: 12,
          mainAxisSpacing: 10,
        ),
        itemCount: filtered.length,
        itemBuilder: (BuildContext context, int index) =>
            buildOtherCard(filtered[index]),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (BuildContext context, int index) =>
          buildOtherCard(filtered[index]),
    );
  }
}

// ==========================================
// 🖥️ 2. 網頁版管理後台深色毛玻璃監控彈窗 (DtuConnectionStatusDialog)
// ==========================================
class DtuConnectionStatusDialog extends StatefulWidget {
  const DtuConnectionStatusDialog({super.key});

  @override
  State<DtuConnectionStatusDialog> createState() =>
      _DtuConnectionStatusDialogState();
}

class _DtuConnectionStatusDialogState extends State<DtuConnectionStatusDialog>
    with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();

  bool _isLoading = true;
  bool _autoRefresh = false;
  bool _isClosingOnSignOut = false;
  bool _isAppInForeground = true;

  String? _errorMessage;
  String _lastUpdatedStr = '--';
  Timer? _refreshTimer;
  Timer? _resumeDelayTimer;
  AuthSubscription? _authSubscription;

  String _filterTab = 'all_devices';
  String? _kickingClientId;

  JsonRecordList _registeredDevices = [];
  JsonRecordLookup _emqxClientsById = {};
  JsonRecordList _unmatchedClients = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenAuthState();
    _fetchStatusData();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _authSubscription?.cancel();
    _refreshTimer?.cancel();
    _resumeDelayTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _listenAuthState() {
    _authSubscription = Supabase.instance.client.auth.onAuthStateChange.listen(
      (AuthState data) {
        if (data.event == AuthChangeEvent.signedOut || data.session == null) {
          _closeOnSessionExpired();
        }
      },
    );
  }

  void _closeOnSessionExpired() {
    if (_isClosingOnSignOut || !mounted) return;
    _isClosingOnSignOut = true;
    _refreshTimer?.cancel();
    _resumeDelayTimer?.cancel();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final NavigatorState rootNav = Navigator.of(context, rootNavigator: true);
      if (rootNav.canPop()) {
        rootNav.pop();
      }
    });
  }

  bool _hasActiveSession() {
    final SupabaseClient supabase = Supabase.instance.client;
    return supabase.auth.currentSession != null &&
        supabase.auth.currentUser != null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _isAppInForeground = false;
      _refreshTimer?.cancel();
      _resumeDelayTimer?.cancel();
    } else if (state == AppLifecycleState.resumed) {
      _isAppInForeground = true;
      if (!_hasActiveSession()) {
        _closeOnSessionExpired();
        return;
      }
      _resumeDelayTimer?.cancel();
      _resumeDelayTimer = Timer(const Duration(milliseconds: 1000), () {
        if (!mounted || !_isAppInForeground) return;
        if (!_hasActiveSession()) {
          _closeOnSessionExpired();
          return;
        }
        _fetchStatusData(silent: true);
        if (_autoRefresh) {
          _startPeriodicTimer();
        }
      });
    }
  }

  void _startPeriodicTimer() {
    _refreshTimer?.cancel();
    if (!_autoRefresh || !_isAppInForeground) return;
    _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && !_isLoading && _isAppInForeground) {
        _fetchStatusData(silent: true);
      }
    });
  }

  void _toggleAutoRefresh(bool enabled) {
    _refreshTimer?.cancel();
    setState(() => _autoRefresh = enabled);
    if (enabled) {
      _startPeriodicTimer();
    }
  }

  Future<void> _fetchStatusData({bool silent = false}) async {
    if (_isClosingOnSignOut) return;

    if (!_hasActiveSession()) {
      _closeOnSessionExpired();
      return;
    }

    if (!silent && mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final SupabaseClient supabase = Supabase.instance.client;

      final List<dynamic> results = await Future.wait([
        supabase.rpc('get_all_devices_admin'),
        supabase.functions.invoke(
          'emqx-client-status',
          body: {'action': 'list'},
        ),
      ]);

      final List<dynamic> rawDevices = results[0] as List<dynamic>;
      final FunctionResponse fnRes = results[1] as FunctionResponse;
      final dynamic fnData = fnRes.data is String
          ? jsonDecode(fnRes.data as String)
          : fnRes.data;

      if (fnRes.status == 401 || fnRes.status == 403) {
        _closeOnSessionExpired();
        return;
      }

      if (fnRes.status != 200 ||
          fnData is! Map ||
          fnData['success'] != true) {
        throw Exception(
          fnData is Map ? (fnData['message'] ?? 'EMQX API 讀取失敗') : 'EMQX 服務無回應',
        );
      }

      final List<dynamic> rawClients =
          (fnData['clients'] as List<dynamic>?) ?? [];
      final JsonRecordLookup clientMap = {};
      for (final dynamic item in rawClients) {
        if (item is Map) {
          final JsonRecord m = JsonRecord.from(item);
          final String cid = (m['clientid'] ?? '').toString();
          if (cid.isNotEmpty) {
            clientMap[cid] = m;
          }
        }
      }

      final JsonRecordList devices = rawDevices
          .map((dynamic e) => JsonRecord.from(e as Map))
          .toList();
      final Set<String> registeredSns = devices
          .map((JsonRecord d) => (d['sn'] ?? '').toString())
          .where((String s) => s.isNotEmpty)
          .toSet();

      final JsonRecordList others = clientMap.values
          .where(
            (JsonRecord c) =>
                !registeredSns.contains((c['clientid'] ?? '').toString()),
          )
          .toList();

      final DateTime now = DateTime.now();
      final String timeStr =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

      if (mounted) {
        setState(() {
          _registeredDevices = devices;
          _emqxClientsById = clientMap;
          _unmatchedClients = others;
          _lastUpdatedStr = timeStr;
          _errorMessage = null;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('讀取 EMQX Client 狀態失敗: $e');
      if (!_hasActiveSession() || _isAuthExpiredError(e)) {
        _closeOnSessionExpired();
        return;
      }
      if (silent &&
          (!_isAppInForeground || _isTransientSocketError(e)) &&
          _registeredDevices.isNotEmpty) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      if (mounted) {
        setState(() {
          _errorMessage = e.toString().replaceAll('Exception: ', '');
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _kickClient(String clientId) async {
    if (!_hasActiveSession()) {
      _closeOnSessionExpired();
      return;
    }

    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: _kGlassDialogBg.withValues(alpha: 0.95),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: _kAccentRed.withValues(alpha: 0.45),
              width: 1.1,
            ),
          ),
          title: const Row(
            children: [
              Icon(Icons.link_off_rounded, color: _kAccentRed, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  '重置連線確認',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            '確定中斷「$clientId」並讓設備自動重連？',
            style: const TextStyle(
              fontSize: 13.5,
              height: 1.5,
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
                backgroundColor: Colors.redAccent,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(
                '確定重連',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;
    if (!_hasActiveSession()) {
      _closeOnSessionExpired();
      return;
    }

    setState(() => _kickingClientId = clientId);
    try {
      final FunctionResponse res =
          await Supabase.instance.client.functions.invoke(
        'emqx-client-status',
        body: {'action': 'kick', 'clientid': clientId},
      );
      if (res.status == 401 || res.status == 403) {
        _closeOnSessionExpired();
        return;
      }
      final dynamic data = res.data is String
          ? jsonDecode(res.data as String)
          : res.data;
      if (res.status != 200 || data['success'] != true) {
        throw Exception(data['message'] ?? '踢除失敗');
      }

      await logUserAction(
        '踢除MQTT連線',
        details: '管理員於網頁後台重置了 Client ($clientId) 連線',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ ${data['message']}'),
            backgroundColor: Colors.teal,
          ),
        );
      }
      await Future.delayed(const Duration(milliseconds: 800));
      await _fetchStatusData(silent: true);
    } catch (e) {
      if (!_hasActiveSession() || _isAuthExpiredError(e)) {
        _closeOnSessionExpired();
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('操作失敗: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _kickingClientId = null);
    }
  }

  Widget _buildSummaryChip({
    required String tabKey,
    required String label,
    required int count,
    required Color activeColor,
  }) {
    final bool isSelected = _filterTab == tabKey;
    return ChoiceChip(
      visualDensity: VisualDensity.compact,
      label: Text(
        '$label ($count)',
        style: TextStyle(
          color: isSelected ? Colors.white : Colors.white70,
          fontWeight: FontWeight.bold,
          fontSize: 12,
        ),
      ),
      selected: isSelected,
      selectedColor: activeColor.withValues(alpha: 0.28),
      backgroundColor: _kGlassSurfaceBg,
      showCheckmark: false,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: isSelected
              ? activeColor.withValues(alpha: 0.75)
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
      onSelected: (_) => setState(() => _filterTab = tabKey),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int totalRegistered = _registeredDevices.length;
    final int onlineRegistered = _registeredDevices.where((JsonRecord d) {
      final String sn = (d['sn'] ?? '').toString();
      final JsonRecord? client = _emqxClientsById[sn];
      return client != null && (client['connected'] ?? true) == true;
    }).length;
    final int offlineRegistered = totalRegistered - onlineRegistered;
    final int otherCount = _unmatchedClients.length;

    final String query = _searchController.text.trim().toLowerCase();

    // 將第 1963~1975 行替換如下（並刪除該 build 方法最底部多出的一組 ")," 閉合括號）：
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1060, maxHeight: 620),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
                padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ─── 1. 標題列 ───
                    Row(
                      children: [
                        const Icon(
                          Icons.hub_rounded,
                          color: _kAccentSky,
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'DTU 連線狀況',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 17,
                            color: Colors.white,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '更新 $_lastUpdatedStr',
                          style: const TextStyle(
                            fontSize: 12,
                            color: _kGlassMutedText,
                          ),
                        ),
                        const SizedBox(width: 10),
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _toggleAutoRefresh(!_autoRefresh),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: _autoRefresh
                                  ? _kAccentSky.withValues(alpha: 0.18)
                                  : _kGlassSurfaceBg,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: _autoRefresh
                                    ? _kAccentSky.withValues(alpha: 0.65)
                                    : Colors.white.withValues(alpha: 0.14),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.autorenew_rounded,
                                  size: 14,
                                  color: _autoRefresh
                                      ? _kAccentSky
                                      : Colors.white54,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '15秒自動刷新',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: _autoRefresh
                                        ? _kAccentSky
                                        : Colors.white70,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0284C7),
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
                          onPressed:
                              _isLoading ? null : () => _fetchStatusData(),
                          icon: _isLoading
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
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white54,
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // ─── 2. 篩選膠囊 + 搜尋框 ───
                    Row(
                      children: [
                        Wrap(
                          spacing: 6,
                          children: [
                            _buildSummaryChip(
                              tabKey: 'all_devices',
                              label: '全部',
                              count: totalRegistered,
                              activeColor: _kAccentSky,
                            ),
                            _buildSummaryChip(
                              tabKey: 'online_devices',
                              label: '在線',
                              count: onlineRegistered,
                              activeColor: _kAccentGreen,
                            ),
                            _buildSummaryChip(
                              tabKey: 'offline_devices',
                              label: '離線',
                              count: offlineRegistered,
                              activeColor: _kAccentRed,
                            ),
                            _buildSummaryChip(
                              tabKey: 'other_clients',
                              label: '其他連線',
                              count: otherCount,
                              activeColor: const Color(0xFF818CF8),
                            ),
                          ],
                        ),
                        const Spacer(),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: _searchController,
                            onChanged: (_) => setState(() {}),
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Colors.white,
                            ),
                            cursorColor: _kAccentSky,
                            decoration: InputDecoration(
                              hintText: '搜尋序號、名稱、IP...',
                              hintStyle: const TextStyle(
                                fontSize: 12,
                                color: Colors.white38,
                              ),
                              prefixIcon: const Icon(
                                Icons.search_rounded,
                                color: _kAccentSky,
                                size: 18,
                              ),
                              suffixIcon: _searchController.text.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(
                                        Icons.clear_rounded,
                                        size: 15,
                                        color: Colors.white54,
                                      ),
                                      onPressed: () {
                                        _searchController.clear();
                                        setState(() {});
                                      },
                                    )
                                  : null,
                              filled: true,
                              fillColor: _kGlassInputBg.withValues(alpha: 0.85),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 9,
                                horizontal: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(
                                  color: _kAccentSky,
                                  width: 1.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    if (_errorMessage != null)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: _kAccentRed.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _kAccentRed.withValues(alpha: 0.40),
                          ),
                        ),
                        child: Text(
                          '連線讀取失敗：$_errorMessage',
                          style: const TextStyle(
                            color: Color(0xFFFCA5A5),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),

                    // ─── 3. 資料表格區 ───
                    Expanded(
                      child: _isLoading
                          ? const Center(
                              child: CircularProgressIndicator(
                                color: _kAccentSky,
                              ),
                            )
                          : _filterTab == 'other_clients'
                              ? _buildOtherClientsList(query)
                              : _buildRegisteredDevicesList(query),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    );
  }

  Widget _buildRegisteredDevicesList(String query) {
    final JsonRecordList filtered = _registeredDevices.where((JsonRecord d) {
      final String sn = (d['sn'] ?? '').toString();
      final JsonRecord? client = _emqxClientsById[sn];
      final bool isEmqxOnline =
          client != null && (client['connected'] ?? true) == true;

      if (_filterTab == 'online_devices' && !isEmqxOnline) return false;
      if (_filterTab == 'offline_devices' && isEmqxOnline) return false;

      if (query.isEmpty) return true;
      final String name = (d['name'] ?? '').toString().toLowerCase();
      final String dtuSn = (d['dtu_sn'] ?? '').toString().toLowerCase();
      final String owner = (d['owner_email'] ?? '').toString().toLowerCase();
      final String ip = (client?['ip_address'] ?? '').toString().toLowerCase();
      return sn.toLowerCase().contains(query) ||
          name.contains(query) ||
          dtuSn.contains(query) ||
          owner.contains(query) ||
          ip.contains(query);
    }).toList();

    filtered.sort((JsonRecord a, JsonRecord b) {
      final bool aOnline = _emqxClientsById.containsKey(
        (a['sn'] ?? '').toString(),
      );
      final bool bOnline = _emqxClientsById.containsKey(
        (b['sn'] ?? '').toString(),
      );
      if (aOnline != bOnline) return aOnline ? -1 : 1;
      return (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
    });

    if (filtered.isEmpty) {
      return const Center(
        child: Text(
          '無符合條件的設備',
          style: TextStyle(color: Colors.white38, fontSize: 13.5),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Column(
          children: [
            Container(
              color: _kGlassTableHeaderBg,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: const Row(
                children: [
                  SizedBox(
                    width: 104,
                    child: Text(
                      '狀態 / 品質',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
                      '設備 / 擁有者',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
                      '逆變器 SN / DTU SN',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
                      '來源 IP / 心跳',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
                      '連線時長 / 收發封包',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
            Expanded(
              child: ListView.separated(
                itemCount: filtered.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
                itemBuilder: (BuildContext context, int index) {
                  final JsonRecord d = filtered[index];
                  final String sn = (d['sn'] ?? '').toString();
                  final String dtuSn = (d['dtu_sn'] ?? '--').toString();
                  final String devName = (d['name'] ?? '未命名設備').toString();
                  final String ownerEmail =
                      (d['owner_email'] ?? '--').toString();
                  final bool dbOnline = d['is_online'] == true;

                  final JsonRecord? client = _emqxClientsById[sn];
                  final bool emqxOnline =
                      client != null && (client['connected'] ?? true) == true;
                  final _DtuLinkAssessment quality =
                      _evaluateDtuLinkQuality(client);

                  final String ipAddr = client != null
                      ? '${client['ip_address'] ?? '--'}:${client['port'] ?? ''}'
                      : '--';
                  final String keepAlive = client != null
                      ? '心跳 ${client['keepalive'] ?? '--'}s'
                      : '--';

                  final Color qColor = quality.darkColor;
                  final String rateStr = quality.replyRatePercent != null
                      ? ' (${quality.replyRatePercent}%)'
                      : '';
                  final bool isKicking = _kickingClientId == sn;

                  return Container(
                    color: index.isEven ? _kGlassRowEvenBg : _kGlassRowOddBg,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 104,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Tooltip(
                                message: quality.detailReason,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: qColor.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: qColor.withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        quality.signalIcon,
                                        size: 13.5,
                                        color: qColor,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        emqxOnline
                                            ? quality.badgeLabel
                                            : '離線',
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: qColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (emqxOnline != dbOnline)
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    dbOnline ? 'DB:在線' : 'DB:離線',
                                    maxLines: 1,
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: _kAccentAmber,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  devName,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                SelectableText(
                                  ownerEmail,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: _kGlassMutedText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  sn,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontFamily: 'Courier',
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12.5,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                SelectableText(
                                  dtuSn,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontFamily: 'Courier',
                                    fontSize: 11,
                                    color: _kGlassMutedText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  ipAddr,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontFamily: 'Courier',
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: emqxOnline
                                        ? _kAccentTeal
                                        : Colors.white38,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  keepAlive,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: _kGlassMutedText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Tooltip(
                                  message: emqxOnline
                                      ? '建立時間: ${quality.connectedAtFull}'
                                      : '',
                                  child: Text(
                                    emqxOnline
                                        ? '已連線 ${quality.uptimeShort}'
                                        : '未連線',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: emqxOnline
                                          ? Colors.white
                                          : Colors.white38,
                                      fontWeight: emqxOnline
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ),
                                if (emqxOnline) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    '收 ${quality.recvCount} / 發 ${quality.sendCount}$rateStr',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: qColor,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 68,
                          child: Center(
                            child: emqxOnline
                                ? OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: _kAccentRed,
                                      side: BorderSide(
                                        color: _kAccentRed.withValues(
                                          alpha: 0.48,
                                        ),
                                      ),
                                      backgroundColor:
                                          _kAccentRed.withValues(alpha: 0.08),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 5,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                    onPressed: isKicking
                                        ? null
                                        : () => _kickClient(sn),
                                    child: isKicking
                                        ? const SizedBox(
                                            width: 12,
                                            height: 12,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: _kAccentRed,
                                            ),
                                          )
                                        : const Text(
                                            '重連',
                                            maxLines: 1,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                  )
                                : const Text(
                                    '--',
                                    style: TextStyle(color: Colors.white24),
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
    );
  }

  Widget _buildOtherClientsList(String query) {
    final JsonRecordList filtered = _unmatchedClients.where((JsonRecord c) {
      if (query.isEmpty) return true;
      final String cid = (c['clientid'] ?? '').toString().toLowerCase();
      final String ip = (c['ip_address'] ?? '').toString().toLowerCase();
      return cid.contains(query) || ip.contains(query);
    }).toList();

    if (filtered.isEmpty) {
      return const Center(
        child: Text(
          '無其他外部連線',
          style: TextStyle(color: Colors.white38, fontSize: 13.5),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Column(
          children: [
            Container(
              color: _kGlassTableHeaderBg,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: const Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: Text(
                      '外部 Client ID',
                      maxLines: 1,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        color: _kGlassMutedText,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 4,
                    child: Text(
                      '來源 IP / 連線時長',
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
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
            Expanded(
              child: ListView.separated(
                itemCount: filtered.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
                itemBuilder: (BuildContext context, int index) {
                  final JsonRecord c = filtered[index];
                  final String cid = (c['clientid'] ?? '').toString();
                  final String ip =
                      '${c['ip_address'] ?? '--'}:${c['port'] ?? ''}';
                  final _DtuLinkAssessment q = _evaluateDtuLinkQuality(c);
                  final bool isKicking = _kickingClientId == cid;

                  return Container(
                    color: index.isEven ? _kGlassRowEvenBg : _kGlassRowOddBg,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 4,
                          child: Row(
                            children: [
                              const Icon(
                                Icons.devices_other_rounded,
                                color: Color(0xFF818CF8),
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: SelectableText(
                                  cid,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontFamily: 'Courier',
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12.5,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Text(
                            '$ip   ·   已連線 ${q.uptimeShort}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontFamily: 'Courier',
                              fontSize: 12,
                              color: _kGlassMutedText,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 68,
                          child: Center(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _kAccentRed,
                                side: BorderSide(
                                  color: _kAccentRed.withValues(alpha: 0.48),
                                ),
                                backgroundColor:
                                    _kAccentRed.withValues(alpha: 0.08),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(6),
                                ),
                              ),
                              onPressed:
                                  isKicking ? null : () => _kickClient(cid),
                              child: const Text(
                                '斷線',
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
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
    );
  }
}