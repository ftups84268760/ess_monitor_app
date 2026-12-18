import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/constants.dart';
import '../utils/audit_logger.dart';
import '../widgets/weather_renderer.dart';
import 'dashboard/inner_dashboard.dart';
import 'w410s_provisioning_screen.dart';

typedef JsonMap = Map<String, dynamic>;
typedef JsonMapList = List<JsonMap>;
typedef StringListMap = Map<String, List<String>>;
typedef IntLookupMap = Map<String, int>; // 👈 新增這行單層別名

// ==========================================
// 🎨 共用 Tesla 曜石黑高質感色票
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

void _showDeviceListSnackBar(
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

BoxDecoration _obsidianCardDecoration({
  double radius = 16,
  Color? borderColor,
  Color? glowColor,
}) {
  return BoxDecoration(
    color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: borderColor ?? Colors.white.withValues(alpha: _kCardBorderOpacity),
      width: borderColor != null ? 1.2 : 1.0,
    ),
    boxShadow: [
      BoxShadow(
        color: glowColor ?? Colors.black.withValues(alpha: 0.35),
        blurRadius: glowColor != null ? 16 : 12,
        offset: const Offset(0, 4),
      ),
    ],
  );
}

// 🎯 全域狀態橋樑：在寬窄螢幕切換時完整記住目前的機台與所在的分頁索引
class GlobalDeviceState {
  static String? deviceId;
  static bool isOnline = false;
  static String customName = '';
  static String sn = '';
  static int dashboardTabIndex = 0; // 0總覽 / 1分析 / 2數據 / 3告警

  static final ValueNotifier<WeatherCondition?> activeWeatherNotifier =
      ValueNotifier<WeatherCondition?>(null);

  static void setDevice(String? id, bool online, String name, String deviceSn, {int tabIndex = 0}) {
    deviceId = id;
    isOnline = online;
    customName = name;
    sn = deviceSn;
    dashboardTabIndex = tabIndex;
  }

  static void clear() {
    deviceId = null;
    dashboardTabIndex = 0;
  }
}

// ==========================================
// 📱 設備列表主畫面 (DeviceListScreen)
// ==========================================
class DeviceListScreen extends StatefulWidget {
  final Function(String, bool, String, String) onSelectedInverterChanged;
  final String accountType;

  const DeviceListScreen({
    super.key,
    required this.onSelectedInverterChanged,
    required this.accountType,
  });

  @override
  State<DeviceListScreen> createState() => _DeviceListScreenState();
}

class _DeviceListScreenState extends State<DeviceListScreen> with WidgetsBindingObserver {
  static final RegExp _numericFaultRegex = RegExp(r'^[0-9]+$');

  bool _isAscending = true;
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _nameInputController = TextEditingController();

  RealtimeChannel? _realtimeChannel;
  RealtimeChannel? _profileChannel;
  RealtimeChannel? _alarmChannel;
  RealtimeChannel? _telemetryTestChannel;
  RealtimeChannel? _telemetryInvPsChannel;
  StreamSubscription<AuthState>? _authStateSubscription;
  Timer? _alarmDebounceTimer;
  Timer? _telemetryDebounceTimer; // 👈 新增：遙測批次防抖計時器
  final IntLookupMap _pendingSocUpdates = {}; // 👈 新增：待合併的 SOC 更新
  final IntLookupMap _pendingPowerDirUpdates = {}; // 👈 新增：待合併的充放電方向更新
  Set<String> _knownSnSet = {}; // 👈 新增：O(1) 序號快速查表
  String _subscribedTelemetrySnKey = ''; // 👈 新增：避免無謂重建遙測訂閱

  String _filterMode = '全部';
  String _localAccountType = '';

  bool _isLoading = true;
  bool _isFetching = false;
  bool _hasPendingReload = false;     // 👈 新增：記錄查詢期間是否有新的重載請求
  bool _pendingReloadSilent = true;   // 👈 新增：記錄排隊中的重載是否需顯示轉圈
  String? _verifiedRoleUserId;        // 👈 新增：記錄已向雲端核實過角色的 User ID
  JsonMapList _devices = [];

  SupabaseClient get _supabase => Supabase.instance.client;
  bool get _isAdmin =>
      _localAccountType == '系統管理員' ||
      _localAccountType == 'admin' ||
      _localAccountType == '系統管理員(root)';

  @override
  void initState() {
    super.initState();
    _localAccountType = widget.accountType;

    WidgetsBinding.instance.addObserver(this);
    _setupAllSubscriptions();
    _fetchData();

    _authStateSubscription = _supabase.auth.onAuthStateChange.listen((data) {
      final AuthChangeEvent event = data.event;
      if ((event == AuthChangeEvent.initialSession || event == AuthChangeEvent.signedIn) && mounted) {
        _setupAllSubscriptions();
        _reloadDeviceList(isSilent: _devices.isNotEmpty);
      } else if (event == AuthChangeEvent.signedOut) {
        _verifiedRoleUserId = null;
      }
    });
  }

  @override
  void didUpdateWidget(DeviceListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountType != widget.accountType && widget.accountType.isNotEmpty) {
      setState(() => _localAccountType = widget.accountType);
      _reloadDeviceList(isSilent: _devices.isNotEmpty);
    }
  }

  void _setupAllSubscriptions() {
    _setupRealtimeSubscription();
    _setupProfileSubscription();
    _setupAlarmRealtimeSubscription();
    if (_knownSnSet.isNotEmpty) {
      _syncTelemetryRealtimeSubscriptions(forceResubscribe: true);
    }
  }

  void _unsubscribeAllChannels() {
    _realtimeChannel?.unsubscribe();
    _profileChannel?.unsubscribe();
    _alarmChannel?.unsubscribe();
    _telemetryTestChannel?.unsubscribe();
    _telemetryInvPsChannel?.unsubscribe();

    _realtimeChannel = null;
    _profileChannel = null;
    _alarmChannel = null;
    _telemetryTestChannel = null;
    _telemetryInvPsChannel = null;
    _subscribedTelemetrySnKey = '';
  }

  // 🎯 告警狀態異動時採防抖局部刷新，不打斷畫面捲動也不出現全螢幕 Loading
  void _setupAlarmRealtimeSubscription() {
    _alarmChannel?.unsubscribe();

    _alarmChannel = _supabase
        .channel('public:device_alarms_list')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'device_alarms',
          callback: (_) {
            if (!mounted) return;
            _alarmDebounceTimer?.cancel();
            _alarmDebounceTimer = Timer(const Duration(milliseconds: 600), _refreshActiveFaultsOnly);
          },
        )
        .subscribe();
  }

  Future<void> _refreshActiveFaultsOnly() async {
    if (!mounted || _devices.isEmpty) return;
    final List<String> snList = _devices
        .map((d) => (d['sn'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toList();
    if (snList.isEmpty) return;

    try {
      final List faultRes = await _supabase
          .from('device_alarms')
          .select('device_id, alarm_code')
          .eq('is_active', true)
          .inFilter('device_id', snList);

      final StringListMap deviceFaultCodes = _parseFaultCodesMap(faultRes);
      if (!mounted) return;

      setState(() {
        for (final d in _devices) {
          final String sn = (d['sn'] ?? '').toString();
          d['has_active_fault'] = deviceFaultCodes.containsKey(sn);
          d['fault_codes'] = deviceFaultCodes[sn] ?? <String>[];
        }
      });
    } catch (e) {
      debugPrint('局部更新設備故障碼失敗: $e');
    }
  }

  StringListMap _parseFaultCodesMap(List faultRes) {
    final StringListMap map = {};
    for (final row in faultRes) {
      final String sn = (row['device_id'] ?? '').toString();
      final String code = (row['alarm_code'] ?? '').toString();
      if (_numericFaultRegex.hasMatch(code)) {
        final List<String> list = map.putIfAbsent(sn, () => <String>[]);
        if (!list.contains(code)) list.add(code);
      }
    }
    return map;
  }

  void _setupProfileSubscription() {
    final user = _supabase.auth.currentUser;
    if (user == null) return;

    _profileChannel?.unsubscribe();

    _profileChannel = _supabase
        .channel('public:profiles:device_list_${user.id}')
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'profiles',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'id', value: user.id),
          callback: (payload) {
            if (!mounted) return;
            final String newRole = (payload.newRecord['role'] ?? '一般使用者').toString();
            if (_localAccountType != newRole) {
              setState(() => _localAccountType = newRole);
              _reloadDeviceList();
            }
          },
        )
        .subscribe();
  }

  void _setupRealtimeSubscription() {
    final user = _supabase.auth.currentUser;
    if (user == null) return;

    _realtimeChannel?.unsubscribe();
    _realtimeChannel = _supabase
        .channel('public:devices')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'devices',
          callback: (payload) {
            if (!mounted) return;
            if (payload.eventType == PostgresChangeEvent.update) {
              final newRecord = payload.newRecord;
              if (newRecord.isEmpty) return;
              final int index = _devices.indexWhere((d) => d['id'].toString() == newRecord['id'].toString());
              if (index != -1) {
                setState(() {
                  final bool currentFault = _devices[index]['has_active_fault'] ?? false;
                  final List<String> currentCodes =
                      List<String>.from((_devices[index]['fault_codes'] as List?) ?? const <String>[]);
                  final int? currentSoc = _devices[index]['battery_soc'] as int?;
                  final int? currentPwrDir = _devices[index]['battery_power_dir'] as int?;

                  _devices[index] = JsonMap.from({..._devices[index], ...newRecord});
                  _devices[index]['has_active_fault'] = currentFault;
                  _devices[index]['fault_codes'] = currentCodes;
                  _devices[index]['battery_soc'] = currentSoc;
                  _devices[index]['battery_power_dir'] = currentPwrDir;
                });
              }
            } else if (payload.eventType == PostgresChangeEvent.insert ||
                payload.eventType == PostgresChangeEvent.delete) {
              _reloadDeviceList(isSilent: true);
            }
          },
        )
        .subscribe();
  }

  // 🎯 依目前畫面上的機台序號動態建立精準過濾訂閱（上限 80 台內走雲端 inFilter，超過則退回全表 + 本地 O(1) 攔截）
  void _syncTelemetryRealtimeSubscriptions({bool forceResubscribe = false}) {
    final user = _supabase.auth.currentUser;
    if (user == null) return;

    final List<String> sortedSns = _knownSnSet.toList()..sort();
    if (sortedSns.isEmpty) {
      _telemetryTestChannel?.unsubscribe();
      _telemetryInvPsChannel?.unsubscribe();
      _telemetryTestChannel = null;
      _telemetryInvPsChannel = null;
      _subscribedTelemetrySnKey = '';
      return;
    }

    final bool useServerInFilter = sortedSns.length <= 80;
    final String nextKey = useServerInFilter ? 'in:${sortedSns.join(",")}' : 'all';

    if (!forceResubscribe &&
        _subscribedTelemetrySnKey == nextKey &&
        _telemetryTestChannel != null &&
        _telemetryInvPsChannel != null) {
      return;
    }
    _subscribedTelemetrySnKey = nextKey;

    final PostgresChangeFilter? snFilter = useServerInFilter
        ? PostgresChangeFilter(
            type: PostgresChangeFilterType.inFilter,
            column: 'device_id',
            value: sortedSns,
          )
        : null;

    _telemetryTestChannel?.unsubscribe();
    _telemetryTestChannel = _supabase
        .channel('public:telemetry_test_list')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'telemetry_test',
          filter: snFilter,
          callback: (payload) {
            if (!mounted) return;
            final String sn = (payload.newRecord['device_id'] ?? '').toString();
            if (sn.isEmpty || !_knownSnSet.contains(sn)) return;
            final int? soc = int.tryParse((payload.newRecord['battery_capacity'] ?? '').toString());
            if (soc == null) return;

            _pendingSocUpdates[sn] = soc;
            _scheduleTelemetryBatchFlush();
          },
        )
        .subscribe();

    _telemetryInvPsChannel?.unsubscribe();
    _telemetryInvPsChannel = _supabase
        .channel('public:telemetry_inv_ps_list')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'telemetry_inv_ps',
          filter: snFilter,
          callback: (payload) {
            if (!mounted) return;
            final String sn = (payload.newRecord['device_id'] ?? '').toString();
            if (sn.isEmpty || !_knownSnSet.contains(sn)) return;
            final int? powerDir = int.tryParse((payload.newRecord['battery_power_direction'] ?? '').toString());
            if (powerDir == null) return;

            _pendingPowerDirUpdates[sn] = powerDir;
            _scheduleTelemetryBatchFlush();
          },
        )
        .subscribe();
  }

  // 🎯 800ms 批次合併重繪：無論同時湧入幾十筆遙測封包，每 800ms 最多只觸發 1 次 setState
  void _scheduleTelemetryBatchFlush() {
    if (_telemetryDebounceTimer?.isActive ?? false) return;
    _telemetryDebounceTimer = Timer(const Duration(milliseconds: 800), () {
      if (!mounted) {
        _pendingSocUpdates.clear();
        _pendingPowerDirUpdates.clear();
        return;
      }
      if (_pendingSocUpdates.isEmpty && _pendingPowerDirUpdates.isEmpty) return;

      bool hasChanged = false;
      for (final d in _devices) {
        final String sn = (d['sn'] ?? '').toString();
        if (sn.isEmpty) continue;

        final int? nextSoc = _pendingSocUpdates[sn];
        if (nextSoc != null && d['battery_soc'] != nextSoc) {
          d['battery_soc'] = nextSoc;
          hasChanged = true;
        }

        final int? nextDir = _pendingPowerDirUpdates[sn];
        if (nextDir != null && d['battery_power_dir'] != nextDir) {
          d['battery_power_dir'] = nextDir;
          hasChanged = true;
        }
      }

      _pendingSocUpdates.clear();
      _pendingPowerDirUpdates.clear();

      if (hasChanged && mounted) {
        setState(() {});
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        _setupAllSubscriptions();
        _reloadDeviceList(isSilent: true);
      });
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _alarmDebounceTimer?.cancel();
      _telemetryDebounceTimer?.cancel();
      _pendingSocUpdates.clear();
      _pendingPowerDirUpdates.clear();
      _unsubscribeAllChannels();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _alarmDebounceTimer?.cancel();
    _telemetryDebounceTimer?.cancel();
    _authStateSubscription?.cancel();
    _unsubscribeAllChannels();
    _searchController.dispose();
    _nameInputController.dispose();
    super.dispose();
  }

  Future<void> _reloadDeviceList({bool isSilent = false}) async {
    await _fetchData(isSilent: isSilent);
  }

  Future<void> _fetchData({bool isSilent = false}) async {
    if (_isFetching) {
      _hasPendingReload = true;
      if (!isSilent) _pendingReloadSilent = false;
      return;
    }
    _isFetching = true;

    if (!isSilent && mounted) setState(() => _isLoading = true);
    try {
      final JsonMapList data = await _fetchUserDevicesFromDatabase();
      if (mounted) {
        _knownSnSet = data
            .map((d) => (d['sn'] ?? '').toString())
            .where((s) => s.isNotEmpty)
            .toSet();
        setState(() {
          _devices = data;
          _isLoading = false;
        });
        _syncTelemetryRealtimeSubscriptions();
      }
    } finally {
      _isFetching = false;
      if (_hasPendingReload && mounted) {
        final bool nextSilent = _pendingReloadSilent;
        _hasPendingReload = false;
        _pendingReloadSilent = true;
        _fetchData(isSilent: nextSilent);
      }
    }
  }

  // 🎯 單次 RPC 批次取得所有機台最新 SOC 與充放電方向；若後端尚未部署 RPC 則自動平滑退回逐台查詢
  Future<void> _populateLatestBatteryStatus(JsonMapList devices, List<String> snList) async {
    try {
      final dynamic batchRes = await _supabase.rpc(
        'get_latest_battery_status_batch',
        params: {'p_sn_list': snList},
      );
      if (batchRes is List) {
        final IntLookupMap socBySn = {};
        final IntLookupMap dirBySn = {};
        for (final dynamic raw in batchRes) {
          if (raw is! Map) continue;
          final String sn = (raw['device_id'] ?? '').toString();
          if (sn.isEmpty) continue;
          final int? soc = int.tryParse((raw['battery_soc'] ?? '').toString());
          final int? dir = int.tryParse((raw['battery_power_dir'] ?? '').toString());
          if (soc != null) socBySn[sn] = soc;
          if (dir != null) dirBySn[sn] = dir;
        }
        for (final d in devices) {
          final String sn = (d['sn'] ?? '').toString();
          if (socBySn.containsKey(sn)) d['battery_soc'] = socBySn[sn];
          if (dirBySn.containsKey(sn)) d['battery_power_dir'] = dirBySn[sn];
        }
        return;
      }
    } catch (e) {
      debugPrint('批次電池狀態 RPC 尚未啟用或失敗，自動回退逐台查詢: $e');
    }

    // Fallback：相容尚未部署 get_latest_battery_status_batch 的環境
    await Future.wait(
      devices.map((d) async {
        final String sn = (d['sn'] ?? '').toString();
        if (sn.isEmpty) return;
        try {
          final pair = await Future.wait<dynamic>([
            _supabase
                .from('telemetry_test')
                .select('battery_capacity')
                .eq('device_id', sn)
                .order('created_at', ascending: false)
                .limit(1)
                .maybeSingle(),
            _supabase
                .from('telemetry_inv_ps')
                .select('battery_power_direction')
                .eq('device_id', sn)
                .order('created_at', ascending: false)
                .limit(1)
                .maybeSingle(),
          ]);

          final testRes = pair[0] as Map?;
          final invPsRes = pair[1] as Map?;
          if (testRes != null) {
            d['battery_soc'] = int.tryParse(testRes['battery_capacity'].toString());
          }
          if (invPsRes != null) {
            d['battery_power_dir'] = int.tryParse(invPsRes['battery_power_direction'].toString());
          }
        } catch (e) {
          debugPrint('抓取設備 $sn 電池狀態失敗: $e');
        }
      }),
    );
  }

  Future<JsonMapList> _fetchUserDevicesFromDatabase() async {
    final user = _supabase.auth.currentUser;
    if (user == null) return [];

    try {
      if (!_isAdmin && _verifiedRoleUserId != user.id) {
        final profileData = await _supabase
            .from('profiles')
            .select('role')
            .eq('id', user.id)
            .maybeSingle();

        if (profileData != null) {
          _verifiedRoleUserId = user.id;
          final String dbRole = (profileData['role'] ?? '').toString();
          if (dbRole.isNotEmpty && dbRole != _localAccountType) {
            if (mounted) {
              setState(() => _localAccountType = dbRole);
            } else {
              _localAccountType = dbRole;
            }
          }
        }
      }

      final List response = _isAdmin
          ? await _supabase.rpc('get_all_devices_admin')
          : await _supabase.rpc('get_accessible_devices');

      final JsonMapList devices = response.map((item) => JsonMap.from(item as Map)).toList();
      if (devices.isEmpty) return devices;

      final List<String> snList = devices
          .map((d) => (d['sn'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList();

      if (snList.isNotEmpty) {
        // 🎯 2N 次查詢壓縮為「1 次故障碼查詢 + 1 次電池狀態批次 RPC」併發執行
        final faultFuture = _supabase
            .from('device_alarms')
            .select('device_id, alarm_code')
            .eq('is_active', true)
            .inFilter('device_id', snList);

        final results = await Future.wait<dynamic>([
          faultFuture,
          _populateLatestBatteryStatus(devices, snList),
        ]);
        final StringListMap deviceFaultCodes = _parseFaultCodesMap(results[0] as List);

        for (final d in devices) {
          final String sn = (d['sn'] ?? '').toString();
          d['has_active_fault'] = deviceFaultCodes.containsKey(sn);
          d['fault_codes'] = deviceFaultCodes[sn] ?? <String>[];
        }
      }

      return devices;
    } catch (e) {
      debugPrint('抓取設備列表失敗: $e');
      return [];
    }
  }

  Future<void> _toggleSharedPushNotification(String deviceId, bool currentValue) async {
    final user = _supabase.auth.currentUser;
    if (user == null) return;

    try {
      final List response = await _supabase
          .from('device_shares')
          .update({'allow_notifications': !currentValue})
          .eq('device_id', int.parse(deviceId))
          .eq('shared_to_user_id', user.id)
          .select();

      if (response.isEmpty) {
        throw Exception('找不到對應的分享授權紀錄，或無權限修改');
      }

      _reloadDeviceList(isSilent: true);
      if (mounted) {
        _showDeviceListSnackBar(
          context,
          !currentValue ? '已開啟該設備的推播通知' : '已關閉推播通知',
          bgColor: !currentValue ? _kPrimaryBtnTeal : const Color(0xFF334155),
        );
      }
    } catch (e) {
      debugPrint('切換推播失敗: $e');
      if (mounted) {
        _showDeviceListSnackBar(context, '設定失敗，請確認網路狀態後重試', bgColor: Colors.redAccent);
      }
    }
  }

  void _showManageSharesModal(dynamic deviceId, String deviceName) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (_) => ManageSharesBottomSheet(
        deviceDbId: deviceId.toString(),
        deviceName: deviceName,
      ),
    );
  }

  void _editDeviceNameDialog(dynamic deviceId, String currentName) {
    _nameInputController.text = currentName;
    showDialog(
      context: context,
      builder: (dialogCtx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.16), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.edit_rounded, color: _kAccentTeal, size: 20),
              SizedBox(width: 8),
              Text('修改逆變器名稱', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
            ],
          ),
          content: TextField(
            controller: _nameInputController,
            style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w600),
            cursorColor: _kAccentTeal,
            decoration: InputDecoration(
              hintText: '請輸入自訂設備名稱',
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
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () async {
                final String newName = _nameInputController.text.trim();
                if (newName.isEmpty) return;

                Navigator.pop(dialogCtx);

                try {
                  final List res = await _supabase
                      .from('devices')
                      .update({'name': newName})
                      .eq('id', deviceId)
                      .select('id');
                  if (res.isEmpty) throw Exception('RLS_BLOCKED');

                  await logUserAction('更改設備名稱', details: '將設備改名為: $newName');
                  if (mounted) _showDeviceListSnackBar(context, '設備名稱已更新');
                } catch (e) {
                  debugPrint('🔒 [設備改名失敗]: $e');
                  if (mounted) {
                    final bool isBlocked = e.toString().contains('RLS_BLOCKED') ||
                        e.toString().contains('42501') ||
                        e.toString().contains('permission denied');
                    _showDeviceListSnackBar(
                      context,
                      isBlocked ? '權限不足：無法修改非本人擁有之設備名稱' : '修改名稱失敗，請檢查網路連線',
                      bgColor: Colors.redAccent,
                    );
                  }
                }
              },
              child: const Text('儲存修改', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmAndDeleteDevice(dynamic deviceId, String devName) async {
    final bool? confirm = await showDialog<bool>(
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
              Icon(Icons.warning_amber_rounded, color: _kAccentRed, size: 22),
              SizedBox(width: 8),
              Text('移除設備確認', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Text(
            '確定要永久移除「$devName」嗎？\n此操作將解除您與該設備的綁定。',
            style: const TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              child: const Text('確定移除', style: TextStyle(color: _kAccentRed, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;

    try {
      final List res = await _supabase
          .from('devices')
          .delete()
          .eq('id', deviceId)
          .select('id');
      if (res.isEmpty) throw Exception('RLS_BLOCKED');

      await logUserAction('刪除設備', details: '使用者移除了設備紀錄: $devName');
      _reloadDeviceList(isSilent: true);
      if (mounted) _showDeviceListSnackBar(context, '設備已成功移除');
    } catch (e) {
      debugPrint('🔒 [移除設備失敗]: $e');
      if (mounted) {
        final bool isBlocked = e.toString().contains('RLS_BLOCKED') ||
            e.toString().contains('42501') ||
            e.toString().contains('permission denied');
        _showDeviceListSnackBar(
          context,
          isBlocked ? '權限不足：無法移除非本人擁有之設備' : '刪除設備失敗，請檢查雲端連線',
          bgColor: Colors.redAccent,
        );
      }
    }
  }

  Widget _buildFilterChip(String mode, int count) {
    final bool isSelected = _filterMode == mode;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4.0),
        child: ChoiceChip(
          label: SizedBox(
            width: double.infinity,
            child: Text(
              '$mode ($count)',
              textAlign: TextAlign.center,
              maxLines: 1, // 👈 補上這行：限制單行顯示
              overflow: TextOverflow.ellipsis, // 👈 補上這行：超出寬度時自動省略不換行
              style: TextStyle(
                color: isSelected ? Colors.black : Colors.white70,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                fontSize: 12.5,
              ),
            ),
          ),
          selected: isSelected,
          selectedColor: _kAccentTeal,
          backgroundColor: _kDarkCardBg.withValues(alpha: 0.7),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: isSelected ? _kAccentTeal : Colors.white.withValues(alpha: 0.14),
            ),
          ),
          showCheckmark: false,
          onSelected: (bool selected) {
            if (selected) setState(() => _filterMode = mode);
          },
        ),
      ),
    );
  }

  Widget _buildDynamicBatteryIcon(int? soc, bool isCharging) {
    if (soc == null) {
      return const Icon(Icons.battery_unknown_rounded, color: Colors.white38, size: 16);
    }

    Color batteryColor = _kAccentTeal;
    if (soc <= 20) {
      batteryColor = _kAccentRed;
    } else if (soc <= 50) {
      batteryColor = _kAccentAmber;
    }
    final Color activeColor = isCharging ? _kAccentAmber : batteryColor;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 22,
          height: 11,
          padding: const EdgeInsets.all(1.2),
          decoration: BoxDecoration(
            border: Border.all(color: isCharging ? _kAccentAmber : Colors.white54, width: 1.1),
            borderRadius: BorderRadius.circular(2.5),
          ),
          child: Stack(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 17.6 * (soc.clamp(0, 100) / 100.0),
                  decoration: BoxDecoration(
                    color: activeColor,
                    borderRadius: BorderRadius.circular(1.0),
                  ),
                ),
              ),
              if (isCharging)
                const Center(
                  child: Icon(Icons.bolt_rounded, size: 9, color: Colors.black),
                ),
            ],
          ),
        ),
        Container(
          width: 2.0,
          height: 4.5,
          decoration: BoxDecoration(
            color: isCharging ? _kAccentAmber : Colors.white54,
            borderRadius: const BorderRadius.horizontal(right: Radius.circular(2)),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final String currentUserId = _supabase.auth.currentUser?.id ?? '';
    final int totalCount = _devices.length;
    final int onlineCount = _devices.where((d) => d['is_online'] == true).length;
    final int offlineCount = totalCount - onlineCount;

    // 🎯 偵測 iPhone Duo 收折/展開態的右側系統懸浮膠囊邊距 (時間 + Wi-Fi 區)
    final bool isWideScreen = context.useWideLayout;
    final double sysRightInset = MediaQuery.viewPaddingOf(context).right;
    final double padRight = MediaQuery.paddingOf(context).right;
    final double effectiveRightInset =
        sysRightInset > padRight ? sysRightInset : padRight;
    final bool hasFoldedCornerCapsule =
        !isWideScreen && effectiveRightInset > 0;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.light,
          centerTitle: false,
          title: const Text(
            '設備列表',
            style: TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          backgroundColor: _kAppBarBg.withValues(alpha: 0.92),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          actions: [
            IconButton(
              icon: const Icon(Icons.add_circle_outline_rounded, color: _kAccentTeal),
              tooltip: '新增註冊設備',
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const W410sProvisioningScreen()),
                );
                _reloadDeviceList();
              },
            ),
            IconButton(
              icon: const Icon(Icons.get_app_rounded, color: _kAccentTeal),
              tooltip: '輸入驗證碼接收設備',
              onPressed: () => showReceiveDeviceDialog(context, () => _reloadDeviceList()),
            ),
            IconButton(
              icon: Icon(
                _isAscending ? Icons.sort_by_alpha_rounded : Icons.sort_rounded,
                color: _kAccentTeal,
              ),
              tooltip: '切換名稱排序',
              onPressed: () => setState(() => _isAscending = !_isAscending),
            ),
            // 🎯 右側若存在系統狀態膠囊區，自動內縮按鈕群避免重疊
            SizedBox(width: hasFoldedCornerCapsule ? effectiveRightInset + 4.0 : 4.0),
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
            top: false,
            bottom: false,
            // 🎯 自動避開左右硬體安全區（讓搜尋欄右側與「已離線」膠囊不再被右上角時間/Wi-Fi 壓住）
            left: true,
            right: true,
            child: Column(
              children: [
                // 1. 曜石黑搜尋列
                Padding(
                  padding: const EdgeInsets.fromLTRB(16.0, 12.0, 16.0, 8.0),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(fontSize: 13.5, color: Colors.white),
                    cursorColor: _kAccentTeal,
                    decoration: InputDecoration(
                      hintText: _isAdmin
                          ? '搜尋逆變器名稱、序號、地點或擁有者信箱...'
                          : '搜尋逆變器名稱、序號、安裝地點...',
                      hintStyle: const TextStyle(color: Colors.white38, fontSize: 12.5),
                      prefixIcon: const Icon(Icons.search_rounded, color: _kAccentTeal, size: 20),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 17, color: Colors.white54),
                              onPressed: () {
                                _searchController.clear();
                                setState(() {});
                              },
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                      filled: true,
                      fillColor: _kInputFillBg,
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: _kAccentTeal, width: 1.3),
                      ),
                    ),
                  ),
                ),

                // 2. 連線狀態篩選列
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: Row(
                    children: [
                      _buildFilterChip('全部', totalCount),
                      _buildFilterChip('已連線', onlineCount),
                      _buildFilterChip('已離線', offlineCount),
                    ],
                  ),
                ),
                const SizedBox(height: 6),

              // 3. 設備卡片網格
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () => _reloadDeviceList(),
                  color: _kAccentTeal,
                  backgroundColor: const Color(0xFF1E2631),
                  child: _isLoading
                      ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
                      : Builder(
                          builder: (context) {
                            final String query = _searchController.text.trim().toLowerCase();
                            final JsonMapList displayList = _devices.where((device) {
                              final bool online = device['is_online'] ?? true;
                              if (_filterMode == '已連線' && !online) return false;
                              if (_filterMode == '已離線' && online) return false;
                              if (query.isEmpty) return true;

                              final String name = (device['name'] ?? '').toString().toLowerCase();
                              final String sn = (device['sn'] ?? '').toString().toLowerCase();
                              final String address = (device['address'] ?? '').toString().toLowerCase();
                              bool isMatch = name.contains(query) || sn.contains(query) || address.contains(query);

                              if (_isAdmin) {
                                final String ownerEmail = (device['owner_email'] ?? '').toString().toLowerCase();
                                isMatch = isMatch || ownerEmail.contains(query);
                              }
                              return isMatch;
                            }).toList();

                            displayList.sort((a, b) => _isAscending
                                ? (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString())
                                : (b['name'] ?? '').toString().compareTo((a['name'] ?? '').toString()));

                            if (displayList.isEmpty) {
                              return ListView(
                                children: [
                                  const SizedBox(height: 110),
                                  Center(
                                    child: Column(
                                      children: [
                                        Icon(Icons.search_off_rounded, color: Colors.white.withValues(alpha: 0.25), size: 44),
                                        const SizedBox(height: 12),
                                        const Text('查無符合條件的設備。', style: TextStyle(color: Colors.white54, fontSize: 13)),
                                      ],
                                    ),
                                  ),
                                ],
                              );
                            }

                            return GridView.builder(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 450,
                                mainAxisExtent: 240,
                                crossAxisSpacing: 16,
                                mainAxisSpacing: 16,
                              ),
                              itemCount: displayList.length,
                              itemBuilder: (context, index) {
                                final device = displayList[index];
                                final bool online = device['is_online'] ?? true;
                                final bool hasFault = device['has_active_fault'] == true;
                                final String deviceId = device['id'].toString();
                                final bool isOwner = device['user_id'] == currentUserId;
                                final String devName = (device['name'] ?? '未命名設備').toString();
                                final String devSn = (device['sn'] ?? '').toString();
                                final String rawAddr = (device['address'] ?? '尚未設定').toString();
                                final bool isAddrUnset = rawAddr.isEmpty || rawAddr == '尚未設定' || rawAddr == '未設定安裝地址';

                                final int? soc = device['battery_soc'] as int?;
                                final int? powerDir = device['battery_power_dir'] as int?;
                                final bool isCharging = powerDir == 1;

                                Color statusColor = _kAccentGreen;
                                Color? cardBorderColor;
                                if (!online) {
                                  statusColor = _kAccentRed;
                                } else if (hasFault) {
                                  statusColor = _kAccentAmber;
                                  cardBorderColor = _kAccentAmber.withValues(alpha: 0.40);
                                }

                                return Container(
                                  key: ValueKey(deviceId),
                                  decoration: _obsidianCardDecoration(
                                    radius: 16,
                                    borderColor: cardBorderColor,
                                  ),
                                  child: Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(16),
                                      onTap: () async {
                                        GlobalDeviceState.setDevice(deviceId, online, devName, devSn, tabIndex: 0);

                                        if (context.isWebLayout) {
                                          widget.onSelectedInverterChanged(deviceId, online, devName, devSn);
                                        } else {
                                          widget.onSelectedInverterChanged(deviceId, online, devName, devSn);
                                          await Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) => InnerDashboardNavigation(
                                                customInverterName: devName,
                                                isInverterOnline: online,
                                                deviceDbId: deviceId,
                                                inverterSn: devSn,
                                                accountType: _localAccountType,
                                                isPushedFullScreen: true,
                                              ),
                                            ),
                                          );
                                          GlobalDeviceState.clear();
                                          _reloadDeviceList(isSilent: true);
                                        }
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.all(16.0),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            // 頂部：設備圖示 + 名稱 + 狀態呼吸燈
                                            Row(
                                              children: [
                                                // ✅ 修改後：放大外框至 46x46，並透過 scale 消除 PNG 本身的透明留白
                                                Container(
                                                  width: 46,  // 👈 1. 調整白色圓角底框大小 (原為 40)
                                                  height: 46, // 👈 同上
                                                  decoration: BoxDecoration(
                                                    color: Colors.white.withValues(alpha: 0.94),
                                                    borderRadius: BorderRadius.circular(11),
                                                    border: Border.all(
                                                      color: statusColor.withValues(alpha: 0.55),
                                                      width: 1.5,
                                                    ),
                                                  ),
                                                  child: ClipRRect(
                                                    borderRadius: BorderRadius.circular(9.5),
                                                    child: Transform.scale(
                                                      scale: 1.55, // 👈 2. 調整逆變器本體縮放倍率 (建議範圍 1.35 ~ 1.80)
                                                      child: Image.asset(
                                                        'assets/images/inverter_icon.png',
                                                        fit: BoxFit.contain,
                                                        cacheWidth: 180, // 👈 新增：限制解碼像素尺寸，省下多卡片原圖 RAM 占用
                                                        errorBuilder: (_, _, _) => const Icon(
                                                          Icons.developer_board_rounded,
                                                          color: _kPrimaryBtnTeal,
                                                          size: 24,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: Text(
                                                    devName,
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontWeight: FontWeight.bold,
                                                      fontSize: 15.5,
                                                    ),
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                Container(
                                                  width: 9.5,
                                                  height: 9.5,
                                                  decoration: BoxDecoration(
                                                    color: statusColor,
                                                    shape: BoxShape.circle,
                                                    boxShadow: [
                                                      BoxShadow(
                                                        color: statusColor.withValues(alpha: 0.6),
                                                        blurRadius: 5,
                                                        spreadRadius: 1,
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 12),

                                            // 中段：SN / DTU / 擁有者 / 地址明細
                                            _buildInfoLine(Icons.qr_code_rounded, 'INV: $devSn', Colors.white60),
                                            const SizedBox(height: 4),
                                            _buildInfoLine(Icons.wifi_rounded, 'DTU: ${device['dtu_sn'] ?? ''}', Colors.white60),
                                            if (_isAdmin) ...[
                                              const SizedBox(height: 4),
                                              _buildInfoLine(
                                                Icons.person_pin_circle_rounded,
                                                '擁有者: ${device['owner_email'] ?? device['user_id'] ?? '未知'}',
                                                _kAccentAmber,
                                                bold: true,
                                              ),
                                            ],
                                            const SizedBox(height: 4),
                                            _buildInfoLine(
                                              Icons.location_on_outlined,
                                              isAddrUnset ? '尚未設定安裝區域' : rawAddr,
                                              isAddrUnset ? _kAccentAmber : _kAccentTeal,
                                              bold: true,
                                            ),

                                            const Spacer(),

                                            // 底部：電池電量 / 故障標籤 + 操作圖示群
                                            Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              crossAxisAlignment: CrossAxisAlignment.end,
                                              children: [
                                                Flexible(
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      if (soc != null)
                                                        Container(
                                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                          decoration: BoxDecoration(
                                                            color: (isCharging ? _kAccentAmber : _kAccentTeal).withValues(alpha: 0.12),
                                                            borderRadius: BorderRadius.circular(6),
                                                            border: Border.all(
                                                              color: (isCharging ? _kAccentAmber : _kAccentTeal).withValues(alpha: 0.35),
                                                            ),
                                                          ),
                                                          child: Row(
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              _buildDynamicBatteryIcon(soc, isCharging),
                                                              const SizedBox(width: 6),
                                                              Text(
                                                                '$soc%',
                                                                style: TextStyle(
                                                                  fontSize: 12,
                                                                  fontWeight: FontWeight.bold,
                                                                  color: isCharging ? _kAccentAmber : _kAccentTeal,
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      if (hasFault &&
                                                          device['fault_codes'] is List &&
                                                          (device['fault_codes'] as List).isNotEmpty)
                                                        Flexible(
                                                          child: Padding(
                                                            padding: EdgeInsets.only(left: soc != null ? 6.0 : 0.0),
                                                            child: Container(
                                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                              decoration: BoxDecoration(
                                                                color: _kAccentRed.withValues(alpha: 0.14),
                                                                borderRadius: BorderRadius.circular(6),
                                                                border: Border.all(color: _kAccentRed.withValues(alpha: 0.45)),
                                                              ),
                                                              child: Row(
                                                                mainAxisSize: MainAxisSize.min,
                                                                children: [
                                                                  const Icon(Icons.error_outline_rounded, size: 13, color: _kAccentRed),
                                                                  const SizedBox(width: 4),
                                                                  Flexible(
                                                                    child: Text(
                                                                      'Err: ${(device['fault_codes'] as List).join(', ')}',
                                                                      overflow: TextOverflow.ellipsis,
                                                                      style: const TextStyle(
                                                                        fontSize: 11.5,
                                                                        fontWeight: FontWeight.bold,
                                                                        color: _kAccentRed,
                                                                      ),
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
                                                if (isOwner)
                                                  Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      _buildCardActionIcon(
                                                        icon: Icons.share_rounded,
                                                        color: _kAccentTeal,
                                                        onTap: () => _showManageSharesModal(deviceId, devName),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      _buildCardActionIcon(
                                                        icon: Icons.edit_rounded,
                                                        color: Colors.white54,
                                                        onTap: () => _editDeviceNameDialog(deviceId, devName),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      _buildCardActionIcon(
                                                        icon: Icons.delete_outline_rounded,
                                                        color: _kAccentRed,
                                                        onTap: () => _confirmAndDeleteDevice(deviceId, devName),
                                                      ),
                                                    ],
                                                  )
                                                else if (device['allow_notifications'] != null)
                                                  IconButton(
                                                    icon: Icon(
                                                      device['allow_notifications'] == true
                                                          ? Icons.notifications_active_rounded
                                                          : Icons.notifications_off_outlined,
                                                      color: device['allow_notifications'] == true
                                                          ? _kAccentTeal
                                                          : Colors.white38,
                                                      size: 20,
                                                    ),
                                                    constraints: const BoxConstraints(),
                                                    padding: const EdgeInsets.all(4),
                                                    onPressed: () => _toggleSharedPushNotification(
                                                      deviceId,
                                                      device['allow_notifications'] == true,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                ),
              ), // 結束 Expanded
            ],
          ), // 結束 Column
        ), // 👈 新增這行：結束 SafeArea
      ), // 結束 DecoratedBox
    ), // 結束 Scaffold
  ); // 結束 AnnotatedRegion
  }

  Widget _buildInfoLine(IconData icon, String text, Color color, {bool bold = false}) {
    return Row(
      children: [
        Icon(icon, size: 13.5, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: bold ? FontWeight.w600 : FontWeight.w500,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _buildCardActionIcon({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(6.0),
        child: Icon(icon, size: 18, color: color),
      ),
    );
  }
}

// ==========================================
// 👥 管理分享授權底部彈窗 (ManageSharesBottomSheet)
// ==========================================
class ManageSharesBottomSheet extends StatefulWidget {
  final String deviceDbId;
  final String deviceName;

  const ManageSharesBottomSheet({
    super.key,
    required this.deviceDbId,
    required this.deviceName,
  });

  @override
  State<ManageSharesBottomSheet> createState() => _ManageSharesBottomSheetState();
}

class _ManageSharesBottomSheetState extends State<ManageSharesBottomSheet> {
  bool _isLoading = true;
  bool _isAdding = false;
  JsonMapList _sharedUsers = [];
  final TextEditingController _emailController = TextEditingController();

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _fetchSharedUsers();
  }

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _fetchSharedUsers() async {
    setState(() => _isLoading = true);
    try {
      final List response = await _supabase.rpc(
        'get_device_shared_users',
        params: {'target_device_id': int.parse(widget.deviceDbId)},
      );
      if (mounted) {
        setState(() {
          _sharedUsers = response.map((e) => JsonMap.from(e as Map)).toList();
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('取得分享清單失敗: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _addShare() async {
    final String email = _emailController.text.trim();
    if (email.isEmpty) return;

    setState(() => _isAdding = true);
    try {
      final response = await _supabase.rpc(
        'share_device_by_email',
        params: {
          'target_email': email,
          'target_device_id': int.parse(widget.deviceDbId),
        },
      );

      if (!mounted) return;

      if (response['success'] == true) {
        _emailController.clear();
        FocusScope.of(context).unfocus();
        _showDeviceListSnackBar(context, response['message'].toString());
        await _fetchSharedUsers();
      } else {
        _showDeviceListSnackBar(context, response['message'].toString(), bgColor: Colors.redAccent);
      }
    } catch (e) {
      debugPrint('分享設備異常: $e');
      if (mounted) {
        _showDeviceListSnackBar(context, '系統連線異常，請稍後再試', bgColor: Colors.redAccent);
      }
    } finally {
      if (mounted) setState(() => _isAdding = false);
    }
  }

  Future<void> _removeShare(dynamic shareId, String email) async {
    final bool? confirm = await showDialog<bool>(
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
          title: const Text('移除授權確認', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: _kAccentRed)),
          content: Text(
            '確定要取消分享給 $email 嗎？\n對方將立即失去檢視此設備的權限。',
            style: const TextStyle(color: Colors.white70, height: 1.5, fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('確定移除', style: TextStyle(color: _kAccentRed, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;

    setState(() => _isLoading = true);
    try {
      await _supabase.from('device_shares').delete().eq('id', shareId);
      if (mounted) _showDeviceListSnackBar(context, '已成功收回權限');
      await _fetchSharedUsers();
    } catch (e) {
      debugPrint('刪除權限失敗: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: EdgeInsets.only(
            top: 12,
            left: 16,
            right: 16,
            bottom: MediaQuery.viewInsetsOf(context).bottom + 20,
          ),
          height: MediaQuery.sizeOf(context).height * 0.85,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF121822), _kBgBottom],
            ),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.16), width: 1.2)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.24),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      '管理「${widget.deviceName}」分享授權',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white60),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _emailController,
                      keyboardType: TextInputType.emailAddress,
                      style: const TextStyle(fontSize: 13.5, color: Colors.white),
                      cursorColor: _kAccentTeal,
                      decoration: InputDecoration(
                        hintText: '請輸入欲分享設備的帳號 (電子信箱)',
                        hintStyle: const TextStyle(fontSize: 12.5, color: Colors.white38),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        filled: true,
                        fillColor: _kInputFillBg,
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: _kAccentTeal, width: 1.3),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _kPrimaryBtnTeal,
                      disabledBackgroundColor: Colors.white12,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
                      elevation: 0,
                    ),
                    onPressed: _isAdding ? null : _addShare,
                    child: _isAdding
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : const Text('新增', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18.0),
                child: Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
              ),
              const Text('已授權的帳號', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: Colors.white70)),
              const SizedBox(height: 12),
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
                    : _sharedUsers.isEmpty
                        ? const Center(child: Text('目前尚未分享給任何帳號', style: TextStyle(color: Colors.white38, fontSize: 13)))
                        : ListView.builder(
                            itemCount: _sharedUsers.length,
                            itemBuilder: (context, index) {
                              final share = _sharedUsers[index];
                              return Container(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  decoration: _obsidianCardDecoration(radius: 14),
                                  child: Material(
                                  type: MaterialType.transparency,
                                  child: ListTile(
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                  leading: CircleAvatar(
                                    backgroundColor: _kAccentTeal.withValues(alpha: 0.15),
                                    child: const Icon(Icons.person_rounded, color: _kAccentTeal),
                                  ),
                                  title: Text(
                                    (share['nickname'] ?? '').toString(),
                                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white),
                                  ),
                                  subtitle: Text(
                                    (share['email'] ?? '').toString(),
                                    style: const TextStyle(fontSize: 12, color: Colors.white60),
                                  ),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.remove_circle_outline_rounded, color: _kAccentRed),
                                    onPressed: () => _removeShare(share['share_id'], (share['email'] ?? '').toString()),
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
    );
  }
}

// ==========================================
// 📥 輸入 6 位數驗證碼接收設備對話框
// ==========================================
Future<void> showReceiveDeviceDialog(BuildContext context, VoidCallback onSuccessRefresh) async {
  final TextEditingController codeController = TextEditingController();
  bool isProcessing = false;

  await showDialog(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (dialogContext) => StatefulBuilder(
      builder: (stateContext, setState) {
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
                Icon(Icons.get_app_rounded, color: _kAccentTeal),
                SizedBox(width: 8),
                Text('接收設備', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white)),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '請輸入原設備擁有者提供給您的 6 位數接收碼。',
                  style: TextStyle(fontSize: 13, color: Colors.white70),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: codeController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, letterSpacing: 8, color: _kAccentTeal),
                  cursorColor: _kAccentTeal,
                  decoration: const InputDecoration(
                    counterText: '',
                    enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                    focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: _kAccentTeal)),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isProcessing ? null : () => Navigator.pop(dialogContext),
                child: const Text('取消', style: TextStyle(color: Colors.white54)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kAccentTeal,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  elevation: 0,
                ),
                onPressed: isProcessing
                    ? null
                    : () async {
                        final String code = codeController.text.trim();
                        if (code.length != 6) return;

                        setState(() => isProcessing = true);

                        try {
                          final response = await Supabase.instance.client.rpc(
                            'accept_device_transfer',
                            params: {'p_code': code},
                          );

                          if (!dialogContext.mounted) return;

                          if (response['success'] == true) {
                            await logUserAction('接收設備', details: '輸入驗證碼接收了轉移的設備');
                            if (!dialogContext.mounted) return;
                            Navigator.pop(dialogContext);

                            if (context.mounted) {
                              _showDeviceListSnackBar(context, response['message'].toString());
                            }
                            onSuccessRefresh();
                          } else {
                            if (context.mounted) {
                              _showDeviceListSnackBar(context, response['message'].toString(), bgColor: Colors.redAccent);
                            }
                            setState(() => isProcessing = false);
                          }
                        } catch (e) {
                          debugPrint('接收設備發生異常: $e');
                          if (dialogContext.mounted) {
                            if (context.mounted) {
                              _showDeviceListSnackBar(context, '系統連線異常，請稍後再試', bgColor: Colors.redAccent);
                            }
                            setState(() => isProcessing = false);
                          }
                        }
                      },
                child: isProcessing
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.black87, strokeWidth: 2))
                    : const Text('確認接收', style: TextStyle(color: Colors.black87, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );
      },
    ),
  );

  // 等待退場淡出動畫結束後再安全釋放控制器
  Future.delayed(const Duration(milliseconds: 350), codeController.dispose);
}