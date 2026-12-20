import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/constants.dart';
import '../../widgets/chart_painters.dart';
import '../../widgets/weather_renderer.dart';
import '../device_info_settings_screen.dart';
import '../settings_screens.dart';
import '../tou_settings_screen.dart';
import '../device_list_screen.dart';

// 🎯 單層 typedef 別名，徹底避免複製貼上時雙層角括號遺失
typedef _JsonMap = Map<String, dynamic>;
typedef _JsonMapList = List<_JsonMap>;
typedef _StringList = List<String>;
typedef _ConnectivityList = List<ConnectivityResult>;
typedef _DoublePair = List<double>;
typedef _QuadPoints = List<double>;
typedef _IsoPoint = List<double>;
typedef _IsoPolygon = List<_IsoPoint>;

class HomeScreen extends StatefulWidget {
  final String timeString;
  final String lunarString;
  final String deviceDbId;
  final String customInverterName;
  final bool isDeviceOnline;
  final String accountType;
  final String inverterSn;
  final ValueChanged<bool>? onDarkEnvChanged;

  const HomeScreen({
    super.key,
    required this.timeString,
    required this.lunarString,
    required this.deviceDbId,
    required this.customInverterName,
    required this.isDeviceOnline,
    required this.accountType,
    required this.inverterSn,
    this.onDarkEnvChanged,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // ==========================================
  // 🎨 功能選單與卡片透明度統一控制區 (0.0 全透明 ~ 1.0 不透明)
  // ==========================================
  static const Color _kDarkCardBg = Color(0xFF1E2631);
  static const Color _kAccentTeal = Color(0xFF2DD4BF);
  static const Color _kAccentGreen = Color(0xFF4ADE80);
  static const double _kPanelOpacity = 0.78;
  static const double _kCardOpacity = 0.75;
  static const double _kCardExpandedOpacity = 0.45;
  static const double _kCardBorderOpacity = 0.14;

  bool? _lastNotifiedDarkEnv;

  int? batterySoc;
  double? pvPower;
  double? gridPower;
  double? loadPower;
  double? todaySolar;
  double? todayLoad;
  double? todayGrid;
  double? _historicalSolar;

  double? get _cumulativeSolar =>
      (_historicalSolar != null || todaySolar != null)
          ? ((_historicalSolar ?? 0.0) + (todaySolar ?? 0.0))
          : null;

  int dcAcPowerDir = 0;
  int linePowerDir = 0;
  int batteryPowerDir = 0;

  _JsonMap? _touSettings;
  String _lastUpdateTime = '--/--/-- --:--:--';
  String _rawTariffMode = '一般累進表燈(住商)';
  double _customTariffRate = 3.5;
  bool _isStormBackupMode = false;

  _JsonMapList _savingsData = [];
  double _todayTotalSavings = 0.0;
  bool _hasLoadedInitialSavings = false; // 👈 新增：避免每次刷天氣都無條件重算收益 RPC
  _JsonMapList _batteries = [];
  bool _isLoadingBatteries = true;

  bool _isFetchingTelemetry = false;
  bool _isOnline = true;
  StreamSubscription<_ConnectivityList>? _connectivitySubscription;

  bool _hasCheckedFirstTimeSetup = false;
  bool _isTouPanelVisible = false;

  bool get _isAllDataNull =>
      pvPower == null &&
      gridPower == null &&
      loadPower == null &&
      batterySoc == null;
  int get _effectiveDcAcDir =>
      (!widget.isDeviceOnline || _isAllDataNull) ? 0 : dcAcPowerDir;
  int get _effectiveLineDir =>
      (!widget.isDeviceOnline || _isAllDataNull) ? 0 : linePowerDir;
  int get _effectiveBatteryDir =>
      (!widget.isDeviceOnline || _isAllDataNull) ? 0 : batteryPowerDir;

  double get _effectiveLoadPower {
    if (!widget.isDeviceOnline) return 0.0;
    if (batterySoc == null && gridPower == null) return 0.0;
    return loadPower ?? 0.0;
  }

  late final AnimationController _energyAnimationController;
  Timer? _autoWeatherRefreshTimer;
  Timer? _telemetryTimer;
  Timer? _savingsTimer;

  RealtimeChannel? _psChannel;
  RealtimeChannel? _testChannel;

  String _locationDisplay = '讀取中...';
  String _weatherDisplay = '';
  int _currentWeatherCode = -1;
  bool _isTyphoonWarning = false;

  SupabaseClient get _supabase => Supabase.instance.client;

  bool get _isDarkWeather {
    final int hour = DateTime.now().hour;
    final bool isNightTime = hour >= 17 || hour < 6;
    final WeatherCondition condition =
        _getWeatherCondition(_currentWeatherCode);
    final bool isDarkWeatherCondition =
        condition == WeatherCondition.thunderstorm ||
            condition == WeatherCondition.typhoon ||
            condition == WeatherCondition.rainy ||
            condition == WeatherCondition.cloudy ||
            condition == WeatherCondition.snow;
    return isNightTime || isDarkWeatherCondition;
  }

  String _formatPower(double? watts) {
    if (watts == null) return '--';
    if (watts >= 1000) return '${(watts / 1000.0).toStringAsFixed(2)} kW';
    return '${watts.toStringAsFixed(0)} W';
  }

  String _formatTimestamp(String? raw) {
    if (raw == null || raw.isEmpty) return '--/--/-- --:--:--';
    try {
      final DateTime dt =
          DateTime.parse(raw).toLocal().subtract(const Duration(hours: 8));
      String two(int n) => n.toString().padLeft(2, '0');
      return '${dt.year}/${two(dt.month)}/${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
    } catch (_) {
      return raw;
    }
  }

  String _todayDateStr() {
    final DateTime now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  String _getDateHeaderString() {
    final DateTime now = DateTime.now();
    const List<String> weekdays = [
      '星期一',
      '星期二',
      '星期三',
      '星期四',
      '星期五',
      '星期六',
      '星期日'
    ];
    return '${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')} ${weekdays[now.weekday - 1]} (${widget.lunarString})';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _energyAnimationController = AnimationController(
      value: 0.0,
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    )..repeat();

    _fetchRealLocationAndWeather();
    _fetchTelemetryData(includeHistory: true);
    _fetchBatteries();
    _setupRealtimeSubscription();

    _startTimers();
    _initConnectivityListener();
  }

  void _startTimers() {
    _stopTimers();
    _autoWeatherRefreshTimer = Timer.periodic(
      const Duration(minutes: 20),
      (_) => _fetchRealLocationAndWeather(),
    );
    _telemetryTimer = Timer.periodic(
      const Duration(seconds: 180),
      (_) => _fetchTelemetryData(),
    );
    _savingsTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) => _fetchSavingsData(),
    );
  }

  void _stopTimers() {
    _autoWeatherRefreshTimer?.cancel();
    _telemetryTimer?.cancel();
    _savingsTimer?.cancel();
  }

  void _unsubscribeChannels() {
    _psChannel?.unsubscribe();
    _testChannel?.unsubscribe();
    _psChannel = null;
    _testChannel = null;
  }

  void _initConnectivityListener() {
    _connectivitySubscription =
        Connectivity().onConnectivityChanged.listen((_ConnectivityList result) {
      final bool hasNetwork = !result.contains(ConnectivityResult.none);
      if (!hasNetwork && _isOnline) {
        _isOnline = false;
        _stopTimers();
        debugPrint('⚠️ 首頁偵測到斷網，已暫停輪詢計時器');
      } else if (hasNetwork && !_isOnline) {
        _isOnline = true;
        debugPrint('🌐 首頁偵測到網路恢復，重啟輪詢');
        _fetchRealLocationAndWeather();
        _fetchTelemetryData();
        _startTimers();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      debugPrint('📱 畫面喚醒：重置網路鎖並重啟更新');
      _isFetchingTelemetry = false;
      _startTimers();

      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        _fetchRealLocationAndWeather();
        _fetchTelemetryData();
        _fetchBatteries();
        _setupRealtimeSubscription();
      });
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      debugPrint('📱 畫面鎖定/背景：暫停更新與中斷殭屍連線');
      _stopTimers();
      _unsubscribeChannels();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySubscription?.cancel();
    _stopTimers();
    _unsubscribeChannels();
    _energyAnimationController.dispose();
    super.dispose();
  }

  // 統一權限檢查輔助方法（消除原本 3 處重複查詢）
  Future<bool> _checkIsRootOrOwner() async {
    if (widget.accountType == '系統管理員(root)') return true;
    final user = _supabase.auth.currentUser;
    if (user == null || widget.deviceDbId.isEmpty) return false;
    try {
      final data = await _supabase
          .from('devices')
          .select('user_id')
          .eq('id', widget.deviceDbId)
          .maybeSingle();
      return data != null && data['user_id'] == user.id;
    } catch (_) {
      return false;
    }
  }

  Future<void> _fetchBatteries() async {
    if (widget.inverterSn.isEmpty) return;
    if (mounted) setState(() => _isLoadingBatteries = true);
    try {
      final batData = await _supabase
          .from('device_bat')
          .select('*')
          .eq('device_id', widget.inverterSn)
          .order('created_at', ascending: true);

      if (mounted) {
        setState(() {
          _batteries = _JsonMapList.from(batData);
          _isLoadingBatteries = false;
        });
      }
    } catch (e) {
      debugPrint('首頁讀取電池失敗: $e');
      if (mounted) setState(() => _isLoadingBatteries = false);
    }
  }

  Future<void> _checkAndShowFirstTimeSetup() async {
    if (_hasCheckedFirstTimeSetup || widget.deviceDbId.isEmpty) return;
    _hasCheckedFirstTimeSetup = true;

    final bool isRootOrOwner = await _checkIsRootOrOwner();
    if (!isRootOrOwner || !mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => FirstTimeSetupWizard(
        deviceDbId: widget.deviceDbId,
        inverterSn: widget.inverterSn,
        onSetupComplete: _fetchRealLocationAndWeather,
      ),
    );
  }

  void _resetLocationWeatherState() {
    if (!mounted) return;
    setState(() {
      _locationDisplay = '尚未設定';
      _weatherDisplay = '';
      _currentWeatherCode = -1;
      _isTyphoonWarning = false;
    });
  }

  // 具備 Header、8 秒逾時與自動重試的氣象署 API 請求輔助方法（避免 4G 網路瞬間斷線）
  Future<http.Response?> _getCwaWithRetry(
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
        if (res.statusCode == 200) return res;
      } catch (e) {
        debugPrint('⚠️ CWA API 第 $attempt 次連線異常 (${uri.pathSegments.last}): $e');
        if (attempt < maxAttempts) {
          await Future.delayed(const Duration(milliseconds: 800));
        }
      }
    }
    return null;
  }

  Future<void> _fetchRealLocationAndWeather() async {
    if (widget.deviceDbId.isEmpty) {
      _rawTariffMode = '一般累進表燈(住商)';
      _resetLocationWeatherState();
      return;
    }

    // ─── 第 1 階段：先從 Supabase 讀取設備地址與設定（獨立捕捉錯誤，不誤洗既有地址） ───
    _JsonMap? data;
    try {
      data = await _supabase
          .from('devices')
          .select(
            'address, electricity_tariff, tou_settings, is_storm_backup_mode, custom_tariff_rate',
          )
          .eq('id', widget.deviceDbId)
          .maybeSingle();
    } catch (dbError) {
      debugPrint('⚠️ 讀取設備地址失敗（保留當前畫面狀態）: $dbError');
      return;
    }

    if (data == null) return;

    final String rawAddress = (data['address'] ?? '').toString().trim();
    final bool isAddrEmpty = rawAddress.isEmpty ||
        rawAddress == '尚未設定' ||
        rawAddress == '未設定安裝地址' ||
        rawAddress == '未設定安裝區域';

    if (mounted) {
      final String nextTariff =
          (data['electricity_tariff'] ?? '一般累進表燈(住商)').toString();
      final double nextCustomRate =
          double.tryParse((data['custom_tariff_rate'] ?? 3.5).toString()) ?? 3.5;
      final bool tariffChanged =
          nextTariff != _rawTariffMode || nextCustomRate != _customTariffRate;

      setState(() {
        _rawTariffMode = nextTariff;
        _customTariffRate = nextCustomRate;
        _touSettings = data!['tou_settings'];
        _isStormBackupMode = data['is_storm_backup_mode'] ?? false;
      });

      if (!_hasLoadedInitialSavings || tariffChanged) {
        _hasLoadedInitialSavings = true;
        _fetchSavingsData();
      }
    }

    // 只有資料庫明確尚未填寫地址時，才顯示「設定地址」與初始精靈
    if (isAddrEmpty) {
      _checkAndShowFirstTimeSetup();
      _resetLocationWeatherState();
      return;
    }

    final String city =
        rawAddress.length >= 3 ? rawAddress.substring(0, 3) : rawAddress;
    final String district =
        rawAddress.length >= 3 ? rawAddress.substring(3) : '';
    final String cwaCityName = city.replaceAll('台', '臺');

    // 🎯 關鍵修正：讀到地址後立即渲染上畫面！即使後續氣象署維護或斷網也絕不退回「設定地址」
    if (mounted) {
      setState(() {
        _locationDisplay = '$city$district';
        if (_weatherDisplay.isEmpty) {
          _weatherDisplay = '天氣載入中...';
        }
      });
    }

    // ─── 第 2 階段：共用單一 Client 依序請求氣象署（複用 TLS 通道，消除 errno = 54） ───
    final Uri weatherUri = Uri.parse(
      'https://opendata.cwa.gov.tw/api/v1/rest/datastore/F-C0032-001?Authorization=$cwaApiKey&locationName=$cwaCityName',
    );
    final Uri alertUri = Uri.parse(
      'https://opendata.cwa.gov.tw/api/v1/rest/datastore/W-C0033-001?Authorization=$cwaApiKey',
    );

    final http.Client client = http.Client();
    try {
      final http.Response? weatherRes =
          await _getCwaWithRetry(client, weatherUri);
      final http.Response? alertRes =
          await _getCwaWithRetry(client, alertUri, maxAttempts: 1);

      if (weatherRes != null && weatherRes.body.isNotEmpty) {
        final jsonResult = jsonDecode(weatherRes.body);
        final List locationList =
            (jsonResult['records']?['location'] as List?) ?? [];

        if (locationList.isNotEmpty) {
          final List weatherElements =
              locationList.first['weatherElement'] as List;
          String wxText = '';
          String minTemp = '25';
          String maxTemp = '32';

          for (final element in weatherElements) {
            final String elementName = element['elementName'];
            final List timeSeries = element['time'];
            if (timeSeries.isNotEmpty) {
              final firstPeriod = timeSeries.first['parameter'];
              if (elementName == 'Wx') {
                wxText = firstPeriod['parameterName'] ?? '';
              } else if (elementName == 'MinT') {
                minTemp = firstPeriod['parameterName'] ?? '25';
              } else if (elementName == 'MaxT') {
                maxTemp = firstPeriod['parameterName'] ?? '32';
              }
            }
          }

          bool currentTyphoonWarning = false;
          if (alertRes != null && alertRes.body.isNotEmpty) {
            final alertJson = jsonDecode(alertRes.body);
            final hazards =
                alertJson['records']?['hazardConditions']?['hazards'] as List?;
            if (hazards != null) {
              for (final hazard in hazards) {
                final info = hazard['info'];
                if (info != null &&
                    (info['phenomena'] == '颱風' ||
                        info['significance'] == '颱風警報')) {
                  final locations =
                      info['affectedAreas']?['location'] as List?;
                  if (locations != null &&
                      locations.any(
                        (area) => area['locationName'] == cwaCityName,
                      )) {
                    currentTyphoonWarning = true;
                    break;
                  }
                }
              }
            }
          }

          if (mounted) {
            setState(() {
              _weatherDisplay = '$wxText $minTemp~$maxTemp°C';
              _currentWeatherCode = _parseCwaWxToCode(wxText);
              _isTyphoonWarning = currentTyphoonWarning;
            });
          }
          return;
        }
      }

      if (mounted && _weatherDisplay == '天氣載入中...') {
        setState(() => _weatherDisplay = '暫無即時天氣');
      }
    } catch (e) {
      debugPrint('⚠️ 解析氣象資料異常: $e');
      if (mounted && _weatherDisplay == '天氣載入中...') {
        setState(() => _weatherDisplay = '暫無即時天氣');
      }
    } finally {
      client.close();
    }
  }

  Future<void> _fetchSavingsData() async {
    if (widget.deviceDbId.isEmpty) return;
    try {
      final String dateStr = _todayDateStr();
      final response =
          await _supabase.rpc('calculate_hourly_solar_savings', params: {
        'target_device_id': widget.inverterSn,
        'tariff_type': _rawTariffMode,
        'start_time': '${dateStr}T00:00:00.000',
        'end_time': '${dateStr}T23:59:59.999',
      });

      if (mounted && response != null) {
        double total = 0.0;
        _JsonMapList parsedData = [];
        for (final row in (response as List)) {
          final double saved =
              double.tryParse(row['saved_twd'].toString()) ?? 0.0;
          total += saved;
          parsedData.add({
            'hour': row['hour_of_day'],
            'saved': saved,
            'period': row['tou_period']
          });
        }
        parsedData
            .sort((a, b) => (a['hour'] as int).compareTo(b['hour'] as int));
        setState(() {
          _savingsData = parsedData;
          _todayTotalSavings = total;
        });
      }
    } catch (e) {
      debugPrint('取得收益數據失敗: $e');
    }
  }

  // 合併初始與定時輪詢，並以 Future.wait 併發執行所有查詢
  Future<void> _fetchTelemetryData({bool includeHistory = false}) async {
    if (_isFetchingTelemetry) return;
    _isFetchingTelemetry = true;

    try {
      if (widget.deviceDbId.isEmpty || widget.inverterSn.isEmpty) return;
      final String sn = widget.inverterSn;
      final String dateStr = _todayDateStr();

      final results = await Future.wait<dynamic>([
        _supabase
            .from('devices')
            .select('is_storm_backup_mode')
            .eq('id', widget.deviceDbId)
            .maybeSingle(),
        _supabase
            .from('telemetry_inv_ps')
            .select(
              'solar1_input_power, solar2_input_power, ac_in_total_active_power, ac_out_total_active_power, battery_power_direction, created_at',
            )
            .eq('device_id', sn)
            .order('created_at', ascending: false)
            .limit(1),
        _supabase
            .from('daily_energy_stats')
            .select('today_solar_kwh, today_load_kwh, today_grid_kwh')
            .eq('device_id', sn)
            .eq('date', dateStr)
            .limit(1),
        _supabase
            .from('telemetry_test')
            .select(
              'battery_capacity, dc_ac_power_direction, line_power_direction, created_at',
            )
            .eq('device_id', sn)
            .order('created_at', ascending: false)
            .limit(1),
        if (includeHistory)
          _supabase
              .from('daily_energy_stats')
              .select('today_solar_kwh')
              .eq('device_id', sn)
              .neq('date', dateStr),
      ]);

      final devRes = results[0] as _JsonMap?;
      if (devRes == null) return;

      final List invPsRes = results[1] as List;
      final List dailyRes = results[2] as List;
      final List testRes = results[3] as List;

      if (mounted) {
        setState(() {
          _isStormBackupMode = devRes['is_storm_backup_mode'] ?? false;

          if (invPsRes.isNotEmpty) {
            _updatePsData(invPsRes.first);
          } else {
            pvPower = null;
            gridPower = null;
            loadPower = null;
          }

          if (dailyRes.isNotEmpty) {
            final dailyData = dailyRes.first;
            todaySolar =
                double.tryParse((dailyData['today_solar_kwh'] ?? 0).toString());
            todayLoad =
                double.tryParse((dailyData['today_load_kwh'] ?? 0).toString());
            todayGrid =
                double.tryParse((dailyData['today_grid_kwh'] ?? 0).toString());
          } else {
            todaySolar = null;
            todayLoad = null;
          }

          if (testRes.isNotEmpty) {
            _updateTestData(testRes.first, updateTime: invPsRes.isEmpty);
          } else {
            batterySoc = null;
          }

          if (includeHistory && results.length > 4) {
            final List histRes = results[4] as List;
            double histTotal = 0.0;
            for (final row in histRes) {
              histTotal +=
                  double.tryParse((row['today_solar_kwh'] ?? 0).toString()) ??
                      0.0;
            }
            _historicalSolar = histTotal;
          }
        });
      }
    } catch (e) {
      debugPrint('Telemetry Fetch Error: $e');
      if (mounted && !includeHistory) {
        setState(() {
          pvPower = null;
          gridPower = null;
          loadPower = null;
          todaySolar = null;
          todayLoad = null;
          batterySoc = null;
        });
      }
    } finally {
      _isFetchingTelemetry = false;
    }
  }

  Future<void> _setupRealtimeSubscription() async {
    if (widget.deviceDbId.isEmpty || widget.inverterSn.isEmpty) return;
    final String sn = widget.inverterSn;

    _unsubscribeChannels();

    _psChannel = _supabase.channel('ps_channel_$sn')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'telemetry_inv_ps',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'device_id',
          value: sn,
        ),
        callback: (payload) {
          debugPrint('⚡ 收到推播 (InvPs) ID: ${payload.newRecord['id']}');
          if (mounted) setState(() => _updatePsData(payload.newRecord));
        },
      ).subscribe((status, [error]) {
        debugPrint('📡 InvPs Realtime 狀態: $status');
        if (error != null) debugPrint('⚠️ InvPs Realtime 錯誤: $error');
      });

    _testChannel = _supabase.channel('test_channel_$sn')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'telemetry_test',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'device_id',
          value: sn,
        ),
        callback: (payload) {
          debugPrint('⚡ 收到推播 (Test) ID: ${payload.newRecord['id']}');
          if (mounted) setState(() => _updateTestData(payload.newRecord));
        },
      ).subscribe((status, [error]) {
        debugPrint('📡 Test Realtime 狀態: $status');
        if (error != null) debugPrint('⚠️ Test Realtime 錯誤: $error');
      });
  }

  void _updatePsData(_JsonMap data) {
    final double s1 =
        double.tryParse((data['solar1_input_power'] ?? 0).toString()) ?? 0.0;
    final double s2 =
        double.tryParse((data['solar2_input_power'] ?? 0).toString()) ?? 0.0;
    pvPower = s1 + s2;
    gridPower =
        double.tryParse((data['ac_in_total_active_power'] ?? 0).toString());
    loadPower =
        double.tryParse((data['ac_out_total_active_power'] ?? 0).toString());
    batteryPowerDir =
        int.tryParse((data['battery_power_direction'] ?? 0).toString()) ?? 0;
    if (data['created_at'] != null) {
      _lastUpdateTime = _formatTimestamp(data['created_at'].toString());
    }
  }

  void _updateTestData(_JsonMap data, {bool updateTime = true}) {
    batterySoc = int.tryParse((data['battery_capacity'] ?? 0).toString());
    dcAcPowerDir =
        int.tryParse((data['dc_ac_power_direction'] ?? 0).toString()) ?? 0;
    linePowerDir =
        int.tryParse((data['line_power_direction'] ?? 0).toString()) ?? 0;
    if (updateTime && data['created_at'] != null) {
      _lastUpdateTime = _formatTimestamp(data['created_at'].toString());
    }
    if (batterySoc != null) {
      _updateDesktopWidget();
    }
  }

  Future<void> _updateDesktopWidget() async {
    if (kIsWeb || batterySoc == null) return;
    try {
      await HomeWidget.setAppGroupId('group.com.flighttechnic.ftess');
      await HomeWidget.saveWidgetData<int>('battery_soc', batterySoc!);
      await HomeWidget.saveWidgetData<String>(
        'device_name',
        widget.customInverterName,
      );
      await HomeWidget.saveWidgetData<bool>(
        'is_charging',
        batteryPowerDir == 1,
      );
      await HomeWidget.updateWidget(
        iOSName: 'EssBatteryWidget',
        androidName: 'EssBatteryWidgetProvider',
      );
    } catch (e) {
      debugPrint('更新 Widget 失敗: $e');
    }
  }

  Future<void> _restoreTouMode() async {
    if (widget.deviceDbId.isEmpty) return;
    try {
      final settings = _touSettings ?? {};
      final bool isSeason = settings['isSeasonModeEnabled'] ?? false;
      final int startM = settings['summerStartMonth'] ?? 6;
      final int endM = settings['summerEndMonth'] ?? 9;
      final int month = DateTime.now().month;
      final bool inSummer = isSeason && (month >= startM && month <= endM);

      final slot0 = inSummer
          ? (settings['summerSlot0'] ?? {})
          : (settings['winterSlot0'] ?? {});
      final slot1 = inSummer
          ? (settings['summerSlot1'] ?? {})
          : (settings['winterSlot1'] ?? {});
      final int dstA = isSeason ? 1 : 0;
      final String bb = startM.toString().padLeft(2, '0');
      final String cc = endM.toString().padLeft(2, '0');

      String formatSlotCmd(int idx, _JsonMap slot) {
        final int st = slot['state'] ?? 0;
        final String s = (slot['start'] ?? '00:00').replaceAll(':', '');
        final String e = (slot['end'] ?? '00:00').replaceAll(':', '');
        return '^S019TOU$dstA,$idx,$st,$s,$e\r';
      }

      final response =
          await _supabase.functions.invoke('send-device-command', body: {
        'sn': widget.inverterSn,
        'commands': [
          '^S011DST$dstA,$bb,$cc\r',
          formatSlotCmd(0, slot0),
          formatSlotCmd(1, slot1),
        ],
      });

      if (response.status != 200) throw Exception('雲端派發給設備失敗');
      await _supabase
          .from('devices')
          .update({'is_storm_backup_mode': false}).eq('id', widget.deviceDbId);

      if (mounted) {
        setState(() => _isStormBackupMode = false);
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            const SnackBar(
              content: Text('已關閉「惡劣天氣備援模式」'),
              backgroundColor: Colors.teal,
            ),
          );
      }
    } catch (e) {
      debugPrint('解除備援模式失敗: $e');
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            const SnackBar(
              content: Text('系統連線異常，請檢查網路狀態後再試。'),
              backgroundColor: Colors.redAccent,
            ),
          );
      }
    }
  }

  Map<String, String> _getCurrentTariffDetails(String mode) {
    final DateTime now = DateTime.now();
    final bool isSummer = now.month >= 6 && now.month <= 9;
    final int wd = now.weekday;
    final int hour = now.hour;
    final bool isWeekday = wd <= 5;
    final bool isNonSummerActive = (hour >= 6 && hour < 11) || hour >= 14;

    String period = '離峰時段';
    String rate = '--';

    switch (mode) {
      case '簡易型(二段式)':
        if (isSummer) {
          period = (isWeekday && hour >= 9) ? '尖峰時段' : '離峰時段';
          rate = period == '尖峰時段' ? '5.16' : '2.06';
        } else {
          period = (isWeekday && isNonSummerActive) ? '尖峰時段' : '離峰時段';
          rate = period == '尖峰時段' ? '4.93' : '1.99';
        }
        break;
      case '簡易型(三段式)':
        if (isSummer) {
          if (isWeekday && hour >= 16) {
            period = '尖峰時段';
            rate = '7.13';
          } else if (isWeekday && hour >= 9) {
            period = '半尖峰時段';
            rate = '4.69';
          } else {
            rate = '2.06';
          }
        } else {
          period = (isWeekday && isNonSummerActive) ? '半尖峰時段' : '離峰時段';
          rate = period == '半尖峰時段' ? '4.48' : '1.99';
        }
        break;
      case '標準型(二段式)':
        if (isSummer) {
          if (isWeekday && hour >= 9) {
            period = '尖峰時段';
            rate = '5.54';
          } else if (wd == 6 && hour >= 9) {
            period = '半尖峰時段';
            rate = '2.76';
          } else {
            rate = '2.27';
          }
        } else {
          if (isWeekday && isNonSummerActive) {
            period = '尖峰時段';
            rate = '5.39';
          } else if (wd == 6 && isNonSummerActive) {
            period = '半尖峰時段';
            rate = '2.65';
          } else {
            rate = '2.15';
          }
        }
        break;
      case '標準型(三段式)':
        if (isSummer) {
          if (isWeekday && hour >= 16) {
            period = '尖峰時段';
            rate = '8.12';
          } else if (isWeekday && hour >= 9) {
            period = '半尖峰時段';
            rate = '5.02';
          } else if (wd == 6 && hour >= 9) {
            period = '半尖峰時段';
            rate = '2.50';
          } else {
            rate = '2.23';
          }
        } else {
          if (isWeekday && isNonSummerActive) {
            period = '半尖峰時段';
            rate = '4.86';
          } else if (wd == 6 && isNonSummerActive) {
            period = '半尖峰時段';
            rate = '2.40';
          } else {
            rate = '2.12';
          }
        }
        break;
      default:
        period = '無區分';
        rate = _customTariffRate.toStringAsFixed(2);
    }

    return {'season': isSummer ? '夏月' : '非夏月', 'period': period, 'rate': rate};
  }

  int _parseCwaWxToCode(String wx) {
    if (wx.contains('颱風') || wx.contains('暴風') || wx.contains('狂風')) return 99;
    if (wx.contains('雪') || wx.contains('冰雹')) return 23;
    if (wx.contains('雷')) return 95;
    if (wx.contains('雨') || wx.contains('陣雨')) return 80;
    if (wx.contains('雲') || wx.contains('陰')) return 2;
    return 0;
  }

  WeatherCondition _getWeatherCondition(int code) {
    if (_isTyphoonWarning || code == 99) return WeatherCondition.typhoon;
    if (code >= 1 && code <= 3) return WeatherCondition.partlyCloudy;
    if (code >= 4 && code <= 7) return WeatherCondition.cloudy;
    if (code == 23 || code == 37 || code == 42) return WeatherCondition.snow;
    if (code >= 95 && code < 99) return WeatherCondition.thunderstorm;
    if ((code >= 51 && code <= 65) || (code >= 80 && code <= 82)) {
      return WeatherCondition.rainy;
    }
    return WeatherCondition.sunny;
  }

  Future<void> _openDeviceInfoPage() async {
    final bool isRootOrOwner = await _checkIsRootOrOwner();
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DeviceInfoSettingsScreen(
          deviceDbId: widget.deviceDbId,
          isRootOrOwner: isRootOrOwner,
          accountType: widget.accountType,
        ),
      ),
    );
    _fetchRealLocationAndWeather();
  }

  Future<void> _openTariffSettingsPage() async {
    final bool isRootOrOwner = await _checkIsRootOrOwner();
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ElectricityTariffScreen(
          deviceDbId: widget.deviceDbId,
          isRootOrOwner: isRootOrOwner,
        ),
      ),
    );
    _fetchRealLocationAndWeather();
  }

  Future<void> _openTouSettingsPage() async {
    final bool isRootOrOwner = await _checkIsRootOrOwner();
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TouSettingsScreen(
          deviceDbId: widget.deviceDbId,
          isRootOrOwner: isRootOrOwner,
        ),
      ),
    );
    _fetchRealLocationAndWeather();
  }

  Future<void> _openWeatherForecastPage() async {
    final bool isRootOrOwner = await _checkIsRootOrOwner();
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WeatherForecastScreen(
          deviceDbId: widget.deviceDbId,
          isRootOrOwner: isRootOrOwner,
        ),
      ),
    );
    _fetchRealLocationAndWeather();
  }

  // ==========================================
  // 🧩 共用深色毛玻璃卡片容器
  // ==========================================
  Widget _buildDarkCardContainer({
    required Widget child,
    EdgeInsetsGeometry? padding,
    EdgeInsetsGeometry? margin,
  }) {
    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: Colors.white.withValues(alpha: _kCardBorderOpacity),
        ),
      ),
      child: child,
    );
  }

  Widget _buildDarkExpansionCard({
    required IconData icon,
    required Widget title,
    required Widget expandedChild,
    EdgeInsetsGeometry expandedPadding =
        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
  }) {
    return _buildDarkCardContainer(
      margin: const EdgeInsets.only(bottom: 6),
      child: Material(
        type: MaterialType.transparency,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            dense: true,
            visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
            iconColor: _kAccentTeal,
            collapsedIconColor: Colors.white60,
            tilePadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
            leading: Icon(icon, color: _kAccentTeal, size: 16),
            title: title,
            children: [
              const Divider(height: 1, color: Colors.white12),
              Container(
                width: double.infinity,
                padding: expandedPadding,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: _kCardExpandedOpacity),
                  borderRadius:
                      const BorderRadius.vertical(bottom: Radius.circular(10)),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: expandedChild,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTariffContent(Map<String, String> details, double maxSaved) {
    final Color seasonColor = details['season'] == '夏月'
        ? const Color(0xFFFB923C)
        : const Color(0xFF60A5FA);
    Color periodColor = _kAccentTeal;
    if (details['period'] == '尖峰時段') {
      periodColor = const Color(0xFFF87171);
    } else if (details['period'] == '半尖峰時段') {
      periodColor = const Color(0xFFFBBF24);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 2.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.solar_power_rounded,
                    size: 14,
                    color: _kAccentTeal,
                  ),
                  SizedBox(width: 4),
                  Text(
                    '今日發電',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              Text(
                todaySolar != null
                    ? '${todaySolar!.toStringAsFixed(2)} kWh'
                    : '--',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: _kAccentTeal,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 10, color: Colors.white12),
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: _openTariffSettingsPage,
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(vertical: 4.0, horizontal: 2.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    '計價模式',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _rawTariffMode,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: _kAccentTeal,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.arrow_forward_ios_rounded,
                        size: 11,
                        color: _kAccentTeal,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              '當前狀態',
              style: TextStyle(
                fontSize: 12,
                color: Colors.white70,
                fontWeight: FontWeight.bold,
              ),
            ),
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: seasonColor.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    details['season']!,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: seasonColor,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: periodColor.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '${details['period']} (${details['rate']} 元)',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: periodColor,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              '今日各時段收益 (NT\$)',
              style: TextStyle(
                fontSize: 11,
                color: Colors.white60,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              '總計: \$ ${_todayTotalSavings.toStringAsFixed(1)}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: _kAccentTeal,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 100,
          child: _savingsData.isEmpty
              ? const Center(
                  child: Text(
                    '尚無今日收益數據',
                    style: TextStyle(fontSize: 11, color: Colors.white38),
                  ),
                )
              : ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: _savingsData.length,
                  itemBuilder: (context, index) {
                    final item = _savingsData[index];
                    final String period = item['period'];
                    final double saved = item['saved'];
                    final int hour = item['hour'];

                    Color barColor = _kAccentTeal;
                    if (period == '尖峰') barColor = const Color(0xFFF87171);
                    if (period == '半尖峰') barColor = const Color(0xFFFBBF24);

                    double barHeight = (saved / maxSaved) * 45.0;
                    if (barHeight < 2 && saved > 0) barHeight = 2;

                    return Container(
                      width: 30,
                      margin: const EdgeInsets.only(right: 6),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text(
                            saved > 0 ? saved.toStringAsFixed(1) : '',
                            style: const TextStyle(
                              fontSize: 9,
                              color: Colors.white70,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Container(
                            width: 14,
                            height: barHeight,
                            decoration: BoxDecoration(
                              color: barColor,
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(4),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            hour.toString().padLeft(2, '0'),
                            style: const TextStyle(
                              fontSize: 9,
                              color: Colors.white54,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildTariffCard() {
    final details = _getCurrentTariffDetails(_rawTariffMode);
    double maxSaved = 0;
    for (final item in _savingsData) {
      if (item['saved'] > maxSaved) maxSaved = item['saved'];
    }
    if (maxSaved == 0) maxSaved = 1;

    return _buildDarkExpansionCard(
      icon: Icons.price_change_outlined,
      title: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            '今日預估發電收益',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            'NT\$ ${_todayTotalSavings.toStringAsFixed(1)}',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: _kAccentTeal,
            ),
          ),
        ],
      ),
      expandedChild: _buildTariffContent(details, maxSaved),
    );
  }

  Widget _buildTouSettingsContent(
    bool isEffectivelyBackup,
    bool isSeason,
    int startM,
    int endM,
  ) {
    Widget buildSlot(String title, _JsonMap? slot) {
      if (slot == null) return const SizedBox.shrink();
      final int state = slot['state'] ?? 0;
      final String start = slot['start'] ?? '00:00';
      final String end = slot['end'] ?? '00:00';

      final String stateStr = state == 0 ? '關閉' : (state == 1 ? '充電' : '放電');
      final Color stateColor = state == 0
          ? Colors.white38
          : (state == 1 ? _kAccentTeal : const Color(0xFFFB923C));

      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white70,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: stateColor.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                stateStr,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: stateColor,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$start - $end',
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _openTouSettingsPage,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isEffectivelyBackup) ...[
              Text(
                _isStormBackupMode ? '惡劣天氣備援模式' : '全天候備援模式',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFFBBF24),
                ),
              ),
              buildSlot(
                '時段 1',
                const {'state': 1, 'start': '00:00', 'end': '00:00'},
              ),
              buildSlot(
                '時段 2',
                const {'state': 1, 'start': '00:00', 'end': '00:00'},
              ),
            ] else if (isSeason) ...[
              Text(
                '夏月排程 ($startM月~$endM月)',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFFB923C),
                ),
              ),
              buildSlot('時段 1', _touSettings!['summerSlot0']),
              buildSlot('時段 2', _touSettings!['summerSlot1']),
              const SizedBox(height: 8),
              const Text(
                '非夏月排程',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF60A5FA),
                ),
              ),
              buildSlot('時段 1', _touSettings!['winterSlot0']),
              buildSlot('時段 2', _touSettings!['winterSlot1']),
            ] else ...[
              const Text(
                '全年排程',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: _kAccentTeal,
                ),
              ),
              buildSlot('時段 1', _touSettings!['winterSlot0']),
              buildSlot('時段 2', _touSettings!['winterSlot1']),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTouSettingsCard() {
    if (_touSettings == null && !_isStormBackupMode) {
      return const SizedBox.shrink();
    }

    final bool isSeason = _touSettings?['isSeasonModeEnabled'] ?? false;
    final int startM = _touSettings?['summerStartMonth'] ?? 6;
    final int endM = _touSettings?['summerEndMonth'] ?? 9;

    bool isManualBackup = false;
    if (_touSettings != null && !isSeason) {
      final slot0 = _touSettings!['winterSlot0'];
      final slot1 = _touSettings!['winterSlot1'];
      isManualBackup = slot0 != null &&
          slot1 != null &&
          slot0['state'] == 1 &&
          slot0['start'] == '00:00' &&
          slot0['end'] == '00:00' &&
          slot1['state'] == 1 &&
          slot1['start'] == '00:00' &&
          slot1['end'] == '00:00';
    }

    final bool isEffectivelyBackup = _isStormBackupMode || isManualBackup;

    return _buildDarkExpansionCard(
      icon: Icons.schedule_rounded,
      title: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            '時間電價排程',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            isEffectivelyBackup ? '一般運行' : (isSeason ? '夏月/非夏月' : '全年共用'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color:
                  isEffectivelyBackup ? const Color(0xFFFBBF24) : _kAccentTeal,
            ),
          ),
        ],
      ),
      expandedChild:
          _buildTouSettingsContent(isEffectivelyBackup, isSeason, startM, endM),
    );
  }

  Widget _buildWebLocationCard() {
    final bool isUnset = _locationDisplay == '尚未設定';
    return _buildDarkCardContainer(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _openDeviceInfoPage,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.location_on_rounded,
                  color: isUnset ? const Color(0xFFFBBF24) : _kAccentTeal,
                  size: 14,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      isUnset ? '設定地址' : _locationDisplay,
                      style: TextStyle(
                        fontSize: 11,
                        color: isUnset ? const Color(0xFFFBBF24) : Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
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

  Widget _buildWebWeatherCard() {
    if (_weatherDisplay.isEmpty) return const SizedBox.shrink();
    return _buildDarkCardContainer(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _openWeatherForecastPage,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  _isTyphoonWarning
                      ? Icons.cyclone_rounded
                      : Icons.cloud_queue_rounded,
                  color: _isTyphoonWarning
                      ? const Color(0xFFF87171)
                      : const Color(0xFF60A5FA),
                  size: 14,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _weatherDisplay,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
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

  Widget _buildBatteryExpansionCard() {
    return _buildDarkExpansionCard(
      icon: Icons.battery_charging_full_rounded,
      title: const Text(
        '電池模組列表',
        style: TextStyle(
          fontSize: 12,
          color: Colors.white,
          fontWeight: FontWeight.w600,
        ),
      ),
      expandedPadding: EdgeInsets.zero,
      expandedChild: _buildSidebarBatteryList(),
    );
  }

  Widget _buildSidebarBatteryList() {
    if (_isLoadingBatteries) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator(color: _kAccentTeal)),
      );
    }
    if (_batteries.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Center(
          child: Text(
            '目前尚未綁定任何電池模組',
            style: TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: _batteries.length,
      separatorBuilder: (_, _) => const Divider(height: 1, color: Colors.white12),
      itemBuilder: (context, index) {
        final bat = _batteries[index];
        return ListTile(
          dense: true,
          visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          leading: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(6),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset(
                'assets/images/bat_icon.png',
                fit: BoxFit.contain,
              ),
            ),
          ),
          title: const Text(
            'FT-IFS-B05',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 12,
              color: Colors.white,
            ),
          ),
          subtitle: Text(
            'SN: ${bat['bat_sn']}',
            style: const TextStyle(fontSize: 10, color: Colors.white70),
          ),
        );
      },
    );
  }

  Widget _buildStormBackupBanner() {
    if (!_isStormBackupMode) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.red.shade200, width: 1.2),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '惡劣天氣備援執行中',
                  style: TextStyle(
                    color: Colors.red,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
                Text(
                  '已暫停時間電價排程並維持高儲備電量',
                  style: TextStyle(color: Colors.red.shade700, fontSize: 10),
                ),
              ],
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
              minimumSize: const Size(0, 28),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
              elevation: 0,
            ),
            onPressed: () {
              showDialog(
                context: context,
                builder: (BuildContext dialogContext) {
                  return BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                    child: AlertDialog(
                      backgroundColor: Colors.black.withValues(alpha: 0.6),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.2),
                          width: 1.5,
                        ),
                      ),
                      title: const Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            color: Colors.tealAccent,
                            size: 22,
                          ),
                          SizedBox(width: 8),
                          Text(
                            '解除備援模式',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                      content: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 340),
                        child: const Text(
                          '確定要解除「惡劣天氣備援模式」嗎？',
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.white70,
                            height: 1.5,
                          ),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          child: const Text(
                            '取消',
                            style: TextStyle(color: Colors.grey),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            Navigator.of(dialogContext).pop();
                            _restoreTouMode();
                          },
                          child: const Text(
                            '確定解除',
                            style: TextStyle(
                              color: Colors.tealAccent,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
            child: const Text(
              '解除',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocationAndWeatherRow() {
    return Row(
      children: [
        Expanded(child: _buildWebLocationCard()),
        if (_weatherDisplay.isNotEmpty) ...[
          const SizedBox(width: 6),
          Expanded(child: _buildWebWeatherCard()),
        ],
      ],
    );
  }

  Widget _buildMobileExtraStatsAndSettings() {
    final bool isMobileWide = context.isMobileWideLayout;
    final double? cumSolar = _cumulativeSolar;
    final bool hasSolar = cumSolar != null && cumSolar > 0.0;

    String carbonStr = '--';
    String treeStr = '--';
    if (hasSolar) {
      final double carbonReduction = cumSolar * 0.495;
      final double treeEquivalent = carbonReduction / 12.0;
      carbonStr = carbonReduction >= 1000
          ? '${(carbonReduction / 1000).toStringAsFixed(1)} t'
          : '${carbonReduction.toStringAsFixed(1)} kg';
      treeStr = '${treeEquivalent.toStringAsFixed(1)} 棵';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: _buildHalfMenuCard(
                '累積減碳',
                carbonStr,
                icon: Icons.co2_rounded,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _buildHalfMenuCard(
                '累積植樹',
                treeStr,
                valueColor: hasSolar ? _kAccentGreen : _kAccentTeal,
                icon: Icons.park_rounded,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: _buildSelfConsumptionBarCard()),
            const SizedBox(width: 6),
            Expanded(child: _buildSocBarCard()),
          ],
        ),
        if (!isMobileWide) ...[
          const SizedBox(height: 8),
          const Divider(color: Colors.white12, height: 1),
          const SizedBox(height: 4),
          Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    settings: const RouteSettings(name: 'device_settings'),
                    builder: (_) => SettingsSubMenuScreen(
                      deviceDbId: widget.deviceDbId,
                      accountType: widget.accountType,
                      inverterSn: widget.inverterSn,
                    ),
                  ),
                );
                _fetchRealLocationAndWeather();
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: Color(0xFF0D9488),
                      radius: 15,
                      child: Icon(
                        Icons.settings_suggest_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '設定',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.arrow_forward_ios_rounded,
                      size: 13,
                      color: Colors.white70,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ==========================================
  // 🌅 3D 房屋光影與無段差漸層運算
  // ==========================================
  ColorFilter _buildCleanHouseMatrix(Color modulate) {
    final double r = (modulate.r * 255.0).round() / 255.0;
    final double g = (modulate.g * 255.0).round() / 255.0;
    final double b = (modulate.b * 255.0).round() / 255.0;
    return ColorFilter.matrix(<double>[
      r, 0, 0, 0, 0,
      0, g, 0, 0, 0,
      0, 0, b, 0, 0,
      0, 0, 0, 1.16, -32.0,
    ]);
  }

  ColorFilter _buildWarmInteriorMatrix(double opacity) {
    return ColorFilter.matrix(<double>[
      1.12, 0.02, 0.00, 0, 5.0,
      0.01, 1.05, 0.00, 0, 4.0,
      0.00, 0.00, 0.90, 0, 0.0,
      0.00, 0.00, 0.00, opacity, 0.0,
    ]);
  }

  BoxDecoration _buildSmoothHorizonFade({
    double startY = 0.16,
    double endY = 0.68,
  }) {
    const int steps = 14;
    final List<double> stops = [0.0];
    final List<Color> colors = [const Color(0x00050B14)];

    for (int i = 0; i <= steps; i++) {
      final double t = i / steps;
      final double smoothAlpha = t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
      final double stopPos = startY + (endY - startY) * t;
      final Color baseHue =
          Color.lerp(const Color(0xFF050B14), Colors.black, t)!;

      stops.add(stopPos.clamp(0.0, 1.0));
      colors.add(baseHue.withValues(alpha: smoothAlpha.clamp(0.0, 1.0)));
    }

    stops.add(1.0);
    colors.add(Colors.black);

    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: stops,
        colors: colors,
      ),
    );
  }

  _HouseLightingStyle _computeHouseLighting(WeatherCondition condition) {
    final DateTime now = DateTime.now();
    final double hour = now.hour + now.minute / 60.0;
    final bool isNight = hour >= 18 || hour < 6;

    final double quantizedHour = now.hour + (now.minute ~/ 10) / 6.0;
    final double dayProgress = ((quantizedHour - 6.0) / 12.0).clamp(0.0, 1.0);
    final double sunAlignX = -0.80 + (dayProgress * 1.60);
    final double sunShadowOffsetX =
        ((12.0 - quantizedHour) * 4.0).clamp(-22.0, 22.0);

    if (condition == WeatherCondition.typhoon) {
      return const _HouseLightingStyle(
        wallModulate: Color(0xFF5A6B7C),
        indoorAlpha: 0.88,
        sunGlowBaseColor: Color(0xFFFEF9C3),
        sunGlowAlpha: 0.0,
        sunAlignX: 0.0,
        shadowAlpha: 0.50,
        shadowOffsetX: 0.0,
      );
    }

    if (condition == WeatherCondition.thunderstorm ||
        condition == WeatherCondition.rainy ||
        condition == WeatherCondition.cloudy) {
      return _HouseLightingStyle(
        wallModulate:
            isNight ? const Color(0xFF5E7185) : const Color(0xFFA8B6C4),
        indoorAlpha: isNight ? 0.92 : 0.68,
        sunGlowBaseColor: const Color(0xFFFEF9C3),
        sunGlowAlpha: 0.0,
        sunAlignX: 0.0,
        shadowAlpha: isNight ? 0.52 : 0.36,
        shadowOffsetX: 0.0,
      );
    }

    if (condition == WeatherCondition.snow) {
      return _HouseLightingStyle(
        wallModulate:
            isNight ? const Color(0xFF758596) : const Color(0xFFDCE4EC),
        indoorAlpha: isNight ? 0.90 : 0.45,
        sunGlowBaseColor: const Color(0xFFF8FAFC),
        sunGlowAlpha: 0.0,
        sunAlignX: 0.0,
        shadowAlpha: isNight ? 0.48 : 0.28,
        shadowOffsetX: 0.0,
      );
    }

    if (hour >= 6 && hour < 9) {
      return _HouseLightingStyle(
        wallModulate: const Color(0xFFFFFBEB),
        indoorAlpha: 0.0,
        sunGlowBaseColor: const Color(0xFFFEF3C7),
        sunGlowAlpha: 0.16,
        sunAlignX: sunAlignX,
        shadowAlpha: 0.30,
        shadowOffsetX: sunShadowOffsetX,
      );
    } else if (hour >= 9 && hour < 17) {
      return _HouseLightingStyle(
        wallModulate: Colors.white,
        indoorAlpha: 0.0,
        sunGlowBaseColor: const Color(0xFFFEF9C3),
        sunGlowAlpha: 0.20,
        sunAlignX: sunAlignX,
        shadowAlpha: 0.32,
        shadowOffsetX: sunShadowOffsetX,
      );
    } else if (hour >= 17 && hour < 18) {
      return _HouseLightingStyle(
        wallModulate: const Color(0xFFFED7AA),
        indoorAlpha: 0.55,
        sunGlowBaseColor: const Color(0xFFFDBA74),
        sunGlowAlpha: 0.24,
        sunAlignX: sunAlignX,
        shadowAlpha: 0.42,
        shadowOffsetX: sunShadowOffsetX,
      );
    } else {
      return const _HouseLightingStyle(
        wallModulate: Color(0xFF64748B),
        indoorAlpha: 0.92,
        sunGlowBaseColor: Color(0xFFFDBA74),
        sunGlowAlpha: 0.0,
        sunAlignX: 0.5,
        shadowAlpha: 0.55,
        shadowOffsetX: 0.0,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    const double figmaWidth = 2648.0;
    const double figmaHeight = 1353.0;
    const double figmaRatio = figmaWidth / figmaHeight;
    final double statusBarHeight = MediaQuery.paddingOf(context).top;
    final double screenHeight = MediaQuery.sizeOf(context).height;

    final bool isWideScreen = context.useWideLayout;
    final bool isMobileWide = context.isMobileWideLayout;
    final bool isDarkEnv = _isDarkWeather;
    final WeatherCondition currentCondition =
        _getWeatherCondition(_currentWeatherCode);

    if (_lastNotifiedDarkEnv != isDarkEnv ||
        GlobalDeviceState.activeWeatherNotifier.value != currentCondition) {
      _lastNotifiedDarkEnv = isDarkEnv;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.onDarkEnvChanged?.call(isDarkEnv);
          GlobalDeviceState.activeWeatherNotifier.value = currentCondition;
        }
      });
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // ─── 🛡️ 第 1 層：獨立天氣背景層 ＋ 16 階無段差純黑漸層 ───
          Positioned.fill(
            child: RepaintBoundary(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 1200),
                    switchInCurve: Curves.easeInOutCubic,
                    switchOutCurve: Curves.easeInOutCubic,
                    child: RealisticWeatherBg(
                      key: ValueKey(_currentWeatherCode),
                      condition: currentCondition,
                      child: const SizedBox.shrink(),
                    ),
                  ),
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration:
                          _buildSmoothHorizonFade(startY: 0.16, endY: 0.68),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // ─── 🛡️ 第 2 層：3D 建築主視覺與能流層 (AnimatedBuilder 僅驅動能流畫筆) ───
          Positioned.fill(
            top: kToolbarHeight + statusBarHeight - 12.0,
            bottom: isWideScreen ? 24.0 : screenHeight * 0.33,
            child: RepaintBoundary(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12.0),
                    child: Column(
                      children: [
                        Text(
                          _getDateHeaderString(),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 10,
                            color: isDarkEnv ? Colors.white70 : Colors.black87,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '最後更新: $_lastUpdateTime',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 9,
                            color: isDarkEnv
                                ? Colors.orangeAccent
                                : Colors.teal.shade800,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final double containerRatio =
                            constraints.maxWidth / constraints.maxHeight;
                        final double finalHeight = containerRatio > figmaRatio
                            ? constraints.maxHeight
                            : constraints.maxWidth / figmaRatio;
                        final double finalWidth = containerRatio > figmaRatio
                            ? finalHeight * figmaRatio
                            : constraints.maxWidth;

                        double getX(double figmaX) =>
                            (figmaX / figmaWidth) * finalWidth;
                        double getY(double figmaY) =>
                            (figmaY / figmaHeight) * finalHeight;

                        final _HouseLightingStyle targetLighting =
                            _computeHouseLighting(currentCondition);
                        const double diagramScale = 1.05;
                        final double dpr = MediaQuery.devicePixelRatioOf(context);
                        final int rawTargetPx =
                            (finalWidth * diagramScale * dpr).ceil();
                        final int targetCacheWidth =
                            (((rawTargetPx + 255) ~/ 256) * 256).clamp(512, 2648);

                        Widget buildPinnedPill({
                          required double figmaX,
                          required double figmaY,
                          required Offset translation,
                          required Widget child,
                        }) {
                          return Positioned(
                            left: finalWidth * 0.5 +
                                (getX(figmaX) - finalWidth * 0.5) *
                                    diagramScale,
                            top: finalHeight * 0.5 +
                                (getY(figmaY) - finalHeight * 0.5) *
                                    diagramScale,
                            child: FractionalTranslation(
                              translation: translation,
                              child: child,
                            ),
                          );
                        }

                        return Center(
                          child: SizedBox(
                            width: finalWidth,
                            height: finalHeight,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Positioned.fill(
                                  child: Transform.scale(
                                    scale: diagramScale,
                                    child: TweenAnimationBuilder<
                                        _HouseLightingStyle>(
                                      tween: _HouseLightingTween(
                                        end: targetLighting,
                                      ),
                                      duration: const Duration(seconds: 3),
                                      curve: Curves.easeInOut,
                                      builder:
                                          (context, lighting, houseAsset) {
                                        // 先組裝套用日夜外牆色調矩陣的房屋本體，避免夜間空 ShaderMask 導致 Impeller 跳過濾鏡
                                        final Widget modulatedHouse =
                                            ColorFiltered(
                                          colorFilter: _buildCleanHouseMatrix(
                                            lighting.wallModulate,
                                          ),
                                          child: houseAsset!,
                                        );

                                        return Stack(
                                          clipBehavior: Clip.none,
                                          children: [
                                            // (A) 地基懸浮陰影
                                            Positioned(
                                              left: finalWidth * 0.12,
                                              right: finalWidth * 0.12,
                                              bottom: finalHeight * 0.04,
                                              height: finalHeight * 0.16,
                                              child: DecoratedBox(
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.all(
                                                    Radius.elliptical(
                                                      finalWidth * 0.76,
                                                      finalHeight * 0.16,
                                                    ),
                                                  ),
                                                  boxShadow: [
                                                    BoxShadow(
                                                      color: Colors.black
                                                          .withValues(
                                                        alpha: lighting
                                                            .shadowAlpha,
                                                      ),
                                                      blurRadius: 42,
                                                      spreadRadius: 2,
                                                      offset: Offset(
                                                        lighting.shadowOffsetX,
                                                        22,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),

                                            // (A2) 黑曜石鏡面地板倒影層（位於房屋底層）
                                            Positioned.fill(
                                              child: IgnorePointer(
                                                child:
                                                    _TeslaFloorReflectionLayer(
                                                  houseChild: houseAsset,
                                                  wallModulate:
                                                      lighting.wallModulate,
                                                  indoorAlpha:
                                                      lighting.indoorAlpha,
                                                  warmMatrix:
                                                      _buildWarmInteriorMatrix(
                                                    lighting.indoorAlpha,
                                                  ),
                                                  isDarkEnv: isDarkEnv,
                                                  hasActiveFlow:
                                                      _effectiveDcAcDir != 0 ||
                                                      _effectiveBatteryDir !=
                                                          0 ||
                                                      _effectiveLoadPower > 0,
                                                ),
                                              ),
                                            ),

                                            // (B + C) 3D 房屋本體與日照光暈（夜間無日照時直接渲染 modulatedHouse，確保深色夜間遮罩穩定生效）
                                            Positioned.fill(
                                              child: lighting.sunGlowAlpha <=
                                                      0.005
                                                  ? modulatedHouse
                                                  : ShaderMask(
                                                      blendMode:
                                                          BlendMode.srcATop,
                                                      shaderCallback: (bounds) {
                                                        return RadialGradient(
                                                          center: Alignment(
                                                            lighting.sunAlignX,
                                                            -0.75,
                                                          ),
                                                          radius: 1.05,
                                                          colors: [
                                                            lighting
                                                                .sunGlowBaseColor
                                                                .withValues(
                                                              alpha: lighting
                                                                  .sunGlowAlpha,
                                                            ),
                                                            lighting
                                                                .sunGlowBaseColor
                                                                .withValues(
                                                              alpha: 0.0,
                                                            ),
                                                          ],
                                                          stops: const [
                                                            0.0,
                                                            0.78,
                                                          ],
                                                        ).createShader(bounds);
                                                      },
                                                      child: modulatedHouse,
                                                    ),
                                            ),

                                            // (D) 夜間室內霧化暖光亮燈層
                                            if (lighting.indoorAlpha > 0.005)
                                              Positioned.fill(
                                                child: IgnorePointer(
                                                  child: _SoftLitWindowsLayer(
                                                    opacity:
                                                        lighting.indoorAlpha,
                                                    warmMatrix:
                                                        _buildWarmInteriorMatrix(
                                                      lighting.indoorAlpha,
                                                    ),
                                                    houseChild: houseAsset,
                                                  ),
                                                ),
                                              ),

                                            // (D2) 夜間外牆儲能設備維持清晰高辨識度層
                                            if (lighting.indoorAlpha > 0.005)
                                              Positioned.fill(
                                                child: IgnorePointer(
                                                  child:
                                                      _SoftLitEssEquipmentLayer(
                                                    opacity: lighting
                                                        .indoorAlpha
                                                        .clamp(0.0, 1.0),
                                                    brightMatrix:
                                                        _buildCleanHouseMatrix(
                                                      Colors.white,
                                                    ),
                                                    houseChild: houseAsset,
                                                  ),
                                                ),
                                              ),

                                            // (E) 能流發光管線
                                            Positioned.fill(
                                              child: RepaintBoundary(
                                                child: CustomPaint(
                                                  painter: EnergyFlowPainter(
                                                    animation:
                                                        _energyAnimationController,
                                                    dcAcPowerDirection:
                                                        _effectiveDcAcDir,
                                                    linePowerDirection:
                                                        _effectiveLineDir,
                                                    batteryPowerDirection:
                                                        _effectiveBatteryDir,
                                                    loadPower:
                                                        _effectiveLoadPower,
                                                    isDarkEnv: isDarkEnv,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        );
                                      },
                                      child: Image.asset(
                                        'assets/images/energy_base_map.png',
                                        fit: BoxFit.fill,
                                        cacheWidth: targetCacheWidth,
                                        gaplessPlayback: true,
                                      ),
                                    ),
                                  ),
                                ),

                                // 4 個毛玻璃數據膠囊
                                buildPinnedPill(
                                  figmaX: 224,
                                  figmaY: 70,
                                  translation: const Offset(-0.16, -1.0),
                                  child: buildFixedDashboardItem(
                                    title: '電網',
                                    value: _formatPower(gridPower),
                                  ),
                                ),
                                buildPinnedPill(
                                  figmaX: 1855,
                                  figmaY: 70,
                                  translation: const Offset(-0.22, -1.0),
                                  child: buildFixedDashboardItem(
                                    title: '太陽能',
                                    value: _formatPower(pvPower),
                                  ),
                                ),
                                buildPinnedPill(
                                  figmaX: 675,
                                  figmaY: 1195,
                                  translation: const Offset(-0.5, 0.0),
                                  child: _buildBatteryPill(),
                                ),
                                buildPinnedPill(
                                  figmaX: 1720,
                                  figmaY: 1195,
                                  translation: const Offset(-0.5, 0.0),
                                  child: buildFixedDashboardItem(
                                    title: '負載',
                                    value: _formatPower(loadPower),
                                  ),
                                ),
                              ],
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

          // ─── 🛡️ 第 3 層：右側水平滑動資訊面板 (網頁版 & 手機寬版共用) ───
          if (isWideScreen)
            AnimatedPositioned(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOut,
              top: 0,
              bottom: 0,
              right: _isTouPanelVisible ? 0 : -300,
              child: RepaintBoundary(
                child: Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      GestureDetector(
                        onTap: () => setState(
                          () => _isTouPanelVisible = !_isTouPanelVisible,
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 14,
                          ),
                          decoration: BoxDecoration(
                            color:
                                _kDarkCardBg.withValues(alpha: _kCardOpacity),
                            borderRadius: const BorderRadius.horizontal(
                              left: Radius.circular(16),
                            ),
                            border: Border.all(
                              color: Colors.white
                                  .withValues(alpha: _kCardBorderOpacity),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.05),
                                blurRadius: 8,
                                offset: const Offset(-2, 2),
                              ),
                            ],
                          ),
                          child: Icon(
                            _isTouPanelVisible
                                ? Icons.arrow_forward_ios_rounded
                                : Icons.analytics_rounded,
                            color: _kAccentTeal,
                            size: 20,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 300,
                        child: ClipRRect(
                          borderRadius: const BorderRadius.horizontal(
                            left: Radius.circular(16),
                          ),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 15, sigmaY: 15),
                            child: Container(
                              constraints: BoxConstraints(
                                maxHeight: screenHeight * 0.85,
                              ),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFF0F141C)
                                    .withValues(alpha: _kPanelOpacity),
                                borderRadius: const BorderRadius.horizontal(
                                  left: Radius.circular(16),
                                ),
                                border: Border.all(
                                  color: Colors.white
                                      .withValues(alpha: _kCardBorderOpacity),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.05),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: MediaQuery.removePadding(
                                context: context,
                                removeRight: true,
                                removeLeft: true,
                                child: SingleChildScrollView(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (!isMobileWide) ...[
                                        Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            const Text(
                                              '系統資訊',
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.bold,
                                                color: Colors.white,
                                              ),
                                            ),
                                            InkWell(
                                              onTap: () => setState(
                                                () => _isTouPanelVisible =
                                                    false,
                                              ),
                                              child: const Icon(
                                                Icons.close_rounded,
                                                size: 18,
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                      ],
                                      if (isMobileWide)
                                        _buildStormBackupBanner(),
                                      _buildLocationAndWeatherRow(),
                                      const SizedBox(height: 6),
                                      _buildTariffCard(),
                                      _buildTouSettingsCard(),
                                      if (!isMobileWide)
                                        _buildBatteryExpansionCard(),
                                      if (isMobileWide)
                                        _buildMobileExtraStatsAndSettings(),
                                    ],
                                  ),
                                ),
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

          // ─── 🛡️ 第 4 層：底部滑動選單 (手機一般窄版專用) ───
          if (!isWideScreen)
            Positioned.fill(
              child: RepaintBoundary(
                child: DraggableScrollableSheet(
                  initialChildSize: 0.33,
                  minChildSize: 0.33,
                  maxChildSize: 0.75,
                  snap: true,
                  builder: (
                    BuildContext context,
                    ScrollController scrollController,
                  ) {
                    return ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(24),
                      ),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 15, sigmaY: 15),
                        child: Container(
                          color: Colors.black.withValues(alpha: 0.25),
                          child: MediaQuery.removePadding(
                            context: context,
                            removeTop: true,
                            removeLeft: true,
                            removeRight: true,
                            child: ListView(
                              controller: scrollController,
                              physics: const ClampingScrollPhysics(),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 12,
                              ),
                              children: [
                                Center(
                                  child: Container(
                                    width: 40,
                                    height: 4.5,
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.white.withValues(alpha: 0.28),
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 14),
                                _buildStormBackupBanner(),
                                _buildLocationAndWeatherRow(),
                                const SizedBox(height: 6),
                                _buildTariffCard(),
                                _buildTouSettingsCard(),
                                _buildMobileExtraStatsAndSettings(),
                                const SizedBox(height: 30),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ==========================================
  // 🎯 全天候曜石黑 HUD 高辨識度能流數據膠囊
  // ==========================================
  static const double _kFlowPillOpacity = 0.45;
  static const double _kFlowPillBlur = 16.0;

  Widget _buildGlassPillShell({
    required String title,
    required Widget valueWidget,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: BackdropFilter(
        filter:
            ImageFilter.blur(sigmaX: _kFlowPillBlur, sigmaY: _kFlowPillBlur),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: _kDarkCardBg.withValues(alpha: _kFlowPillOpacity),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.26),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.18),
                blurRadius: 10,
                blurStyle: BlurStyle.outer,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.88),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.3,
                  shadows: [
                    Shadow(
                      color: Colors.black.withValues(alpha: 0.45),
                      blurRadius: 3,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 3),
              valueWidget,
            ],
          ),
        ),
      ),
    );
  }

  Widget buildFixedDashboardItem({
    required String title,
    required String value,
  }) {
    return _buildGlassPillShell(
      title: title,
      valueWidget: Text(
        value,
        style: TextStyle(
          color: Colors.white,
          fontSize: 13.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.2,
          shadows: [
            Shadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 3,
              offset: const Offset(0, 1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBatteryPill() {
    return _buildGlassPillShell(
      title: '電池',
      valueWidget: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildDynamicBatteryIcon(batterySoc),
          const SizedBox(width: 5),
          Text(
            batterySoc != null ? '$batterySoc%' : '--',
            style: TextStyle(
              color: Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              shadows: [
                Shadow(
                  color: Colors.black.withValues(alpha: 0.45),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDynamicBatteryIcon(int? soc) {
    if (soc == null) {
      return const Icon(
        Icons.battery_unknown_rounded,
        color: Colors.white54,
        size: 18,
      );
    }

    Color batteryColor = _kAccentTeal;
    if (soc <= 20) {
      batteryColor = const Color(0xFFF87171);
    } else if (soc <= 50) {
      batteryColor = const Color(0xFFFBBF24);
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 24,
          height: 12,
          padding: const EdgeInsets.all(1.5),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.35),
            border: Border.all(color: Colors.white70, width: 1.2),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Stack(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 19.0 * (soc.clamp(0, 100) / 100.0),
                  decoration: BoxDecoration(
                    color: batteryColor,
                    borderRadius: BorderRadius.circular(1.2),
                  ),
                ),
              ),
              if (batteryPowerDir == 1)
                const Center(
                  child: Icon(
                    Icons.bolt_rounded,
                    size: 10,
                    color: Colors.white,
                  ),
                ),
            ],
          ),
        ),
        Container(
          width: 2.5,
          height: 5,
          decoration: const BoxDecoration(
            color: Colors.white70,
            borderRadius: BorderRadius.horizontal(right: Radius.circular(2)),
          ),
        ),
      ],
    );
  }

  Widget _buildHalfMenuCard(
    String title,
    String value, {
    Color valueColor = _kAccentTeal,
    IconData? icon,
  }) {
    return _buildDarkCardContainer(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13, color: _kAccentTeal),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Colors.white70,
                    fontWeight: FontWeight.w500,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressBarCard({
    required String title,
    required String valueText,
    required double progress,
    required Color barColor,
    bool showBolt = false,
  }) {
    return _buildDarkCardContainer(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white70,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (showBolt) ...[
                    const SizedBox(width: 2),
                    const Icon(
                      Icons.bolt_rounded,
                      size: 12,
                      color: Color(0xFFFBBF24),
                    ),
                  ],
                ],
              ),
              Text(
                valueText,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: Colors.white.withValues(alpha: 0.14),
              valueColor: AlwaysStoppedAnimation<Color>(barColor),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSelfConsumptionBarCard() {
    final double load = todayLoad ?? 0.0;
    final double grid = todayGrid ?? 0.0;
    final double ratio =
        load > 0 ? ((1 - (grid / load)) * 100).clamp(0.0, 100.0) : 0.0;
    return _buildProgressBarCard(
      title: '自我供電',
      valueText: '${ratio.toStringAsFixed(0)}%',
      progress: load > 0 ? ratio / 100 : 0.0,
      barColor: _kAccentGreen,
    );
  }

  Widget _buildSocBarCard() {
    final double ratio = (batterySoc ?? 0).toDouble();
    Color barColor = _kAccentTeal;
    if (ratio <= 20) {
      barColor = const Color(0xFFF87171);
    } else if (ratio <= 50) {
      barColor = const Color(0xFFFBBF24);
    }
    return _buildProgressBarCard(
      title: '電池電量',
      valueText: batterySoc != null ? '${ratio.toStringAsFixed(0)}%' : '--%',
      progress: batterySoc != null ? ratio / 100 : 0.0,
      barColor: barColor,
      showBolt: batteryPowerDir == 1,
    );
  }
}

class FirstTimeSetupWizard extends StatefulWidget {
  final String deviceDbId;
  final String inverterSn;
  final VoidCallback onSetupComplete;

  const FirstTimeSetupWizard({
    super.key,
    required this.deviceDbId,
    required this.inverterSn,
    required this.onSetupComplete,
  });

  @override
  State<FirstTimeSetupWizard> createState() => _FirstTimeSetupWizardState();
}

class _FirstTimeSetupWizardState extends State<FirstTimeSetupWizard> {
  int _step = 0;

  static const Map<String, _StringList> _taiwanLocations = {
    '基隆市': ['仁愛區', '信義區', '中正區', '中山區', '安樂區', '暖暖區', '七堵區'],
    '台北市': [
      '中正區',
      '大同區',
      '中山區',
      '松山區',
      '大安區',
      '萬華區',
      '信義區',
      '士林區',
      '北投區',
      '內湖區',
      '南港區',
      '文山區'
    ],
    '新北市': [
      '板橋區',
      '三重區',
      '中和區',
      '永和區',
      '新莊區',
      '新店區',
      '樹林區',
      '鶯歌區',
      '三峽區',
      '淡水區',
      '汐止區',
      '瑞芳區',
      '土城區',
      '蘆洲區',
      '五股區',
      '泰山區',
      '林口區',
      '深坑區',
      '石碇區',
      '坪林區',
      '三芝區',
      '石門區',
      '八里區',
      '平溪區',
      '雙溪區',
      '貢寮區',
      '金山區',
      '萬里區',
      '烏來區'
    ],
    '桃園市': [
      '桃園區',
      '中壢區',
      '大溪區',
      '楊梅區',
      '蘆竹區',
      '大園區',
      '龜山區',
      '八德區',
      '龍潭區',
      '平鎮區',
      '新屋區',
      '觀音區',
      '複興區'
    ],
    '新竹市': ['東區', '北區', '香山區'],
    '新竹縣': [
      '竹北市',
      '竹東鎮',
      '新埔鎮',
      '關西鎮',
      '湖口鄉',
      '新豐鄉',
      '峨眉鄉',
      '寶山鄉',
      '北埔鄉',
      '芎林鄉',
      '橫山鄉',
      '尖石鄉',
      '五峰鄉'
    ],
    '苗栗縣': [
      '苗栗市',
      '頭份市',
      '竹南鎮',
      '苑裡鎮',
      '通霄鎮',
      '後龍鎮',
      '卓蘭鎮',
      '大湖鄉',
      '公館鄉',
      '銅鑼鄉',
      '南庄鄉',
      '頭屋鄉',
      '三義鄉',
      '西湖鄉',
      '造橋鄉',
      '三灣鄉',
      '狮潭鄉',
      '泰安鄉'
    ],
    '台中市': [
      '中區',
      '東區',
      '南區',
      '西區',
      '北區',
      '北屯區',
      '西屯區',
      '南屯區',
      '太平區',
      '大里區',
      '霧峰區',
      '烏日區',
      '豐原區',
      '后里區',
      '石岡區',
      '東勢區',
      '和平區',
      '新社區',
      '潭子區',
      '大雅區',
      '神岡區',
      '大肚區',
      '沙鹿區',
      '龍井區',
      '梧棲區',
      '清水區',
      '大甲區',
      '外埔區',
      '大安區'
    ],
    '彰化縣': [
      '彰化市',
      '員林市',
      '鹿港鎮',
      '和美鎮',
      '北斗鎮',
      '溪湖鎮',
      '田中鎮',
      '二林鎮',
      '線西鄉',
      '伸港鄉',
      '福興鄉',
      '秀水鄉',
      '花壇鄉',
      '芬園鄉',
      '大村鄉',
      '埔鹽鄉',
      '埔心鄉',
      '永靖鄉',
      '社頭鄉',
      '二水鄉',
      '田尾鄉',
      '埤頭鄉',
      '芳苑鄉',
      '大城鄉',
      '竹塘鄉',
      '溪州鄉'
    ],
    '南投縣': [
      '南投市',
      '埔里鎮',
      '草屯鎮',
      '竹山鎮',
      '集集鎮',
      '名間鄉',
      '鹿谷鄉',
      '中寮鄉',
      '魚池鄉',
      '國姓鄉',
      '水里鄉',
      '信義鄉',
      '仁愛鄉'
    ],
    '雲林縣': [
      '斗六市',
      '斗南鎮',
      '虎尾鎮',
      '西螺鎮',
      '土庫鎮',
      '北港鎮',
      '古坑鄉',
      '大埤鄉',
      '莿桐鄉',
      '林內鄉',
      '二崙鄉',
      '崙背鄉',
      '麥寮鄉',
      '東勢鄉',
      '褒忠鄉',
      '臺西鄉',
      '元長鄉',
      '四湖鄉',
      '口湖鄉',
      '水林鄉'
    ],
    '嘉義市': ['東區', '西區'],
    '嘉義縣': [
      '太保市',
      '朴子市',
      '布袋鎮',
      '大林鎮',
      '民雄鄉',
      '溪口鄉',
      '新港鄉',
      '六腳鄉',
      '東石鄉',
      '義竹鄉',
      '鹿草鄉',
      '水上鄉',
      '中埔鄉',
      '竹崎鄉',
      '梅山鄉',
      '番路鄉',
      '大埔鄉',
      '阿里山鄉'
    ],
    '台南市': [
      '中西區',
      '東區',
      '南區',
      '北區',
      '安平區',
      '安南區',
      '永康區',
      '歸仁區',
      '新化區',
      '左鎮區',
      '玉井區',
      '楠西區',
      '南化區',
      '仁德區',
      '關廟區',
      '龍崎區',
      '官田區',
      '麻豆區',
      '佳里區',
      '西港區',
      '七股區',
      '將軍區',
      '學甲區',
      '北門區',
      '新營區',
      '後壁區',
      '白河區',
      '東山區',
      '六甲區',
      '下營區',
      '柳營區',
      '鹽水區'
    ],
    '高雄市': [
      '鹽埕區',
      '鼓山區',
      '左營區',
      '楠梓區',
      '三民區',
      '新興區',
      '前金區',
      '苓雅區',
      '前鎮區',
      '旗津區',
      '小港區',
      '鳳山區',
      '林園區',
      '大寮區',
      '大樹區',
      '大社區',
      '仁武區',
      '鳥松區',
      '岡山區',
      '橋頭區',
      '燕巢區',
      '田寮區',
      '阿蓮區',
      '路竹區',
      '湖內區',
      '茄萣區',
      '永安區',
      '彌陀區',
      '梓官區',
      '旗山區',
      '美濃區',
      '六龜區',
      '甲仙區',
      '杉林區',
      '內門區',
      '態源區',
      '那瑪夏區'
    ],
    '屏東縣': [
      '屏東市',
      '潮州鎮',
      '東港鎮',
      '恆春鎮',
      '萬丹鄉',
      '長治鄉',
      '麟洛鄉',
      '九如鄉',
      '里港鄉',
      '鹽埔鄉',
      '高樹鄉',
      '萬巒鄉',
      '內埔鄉',
      '竹田鄉',
      '新埤鄉',
      '枋寮鄉',
      '新園鄉',
      '崁頂鄉',
      '林邊鄉',
      '南州鄉',
      '佳冬鄉',
      '琉球鄉',
      '車城鄉',
      '滿州鄉',
      '枋山鄉',
      '三地門鄉',
      '霧臺鄉',
      '瑪家鄉',
      '泰武鄉',
      '來義鄉',
      '春日鄉',
      '獅子鄉',
      '牡丹鄉'
    ],
    '宜蘭縣': [
      '宜蘭市',
      '羅東鎮',
      '蘇澳鎮',
      '頭城鎮',
      '礁溪鄉',
      '壯圍鄉',
      '員山鄉',
      '冬山鄉',
      '五結鄉',
      '三星鄉',
      '大同鄉',
      '南澳鄉'
    ],
    '花蓮縣': [
      '花蓮市',
      '鳳林鎮',
      '玉里鎮',
      '新城鄉',
      '吉安鄉',
      '壽豐鄉',
      '光復鄉',
      '豐濱鄉',
      '瑞穗鄉',
      '富里鄉',
      '秀林鄉',
      '萬榮鄉',
      '卓溪鄉'
    ],
    '台東縣': [
      '台東市',
      '成功鎮',
      '關山鎮',
      '卑南鄉',
      '大武鄉',
      '太麻里鄉',
      '東河鄉',
      '長濱鄉',
      '鹿野鄉',
      '池上鄉',
      '綠島鄉',
      '延平鄉',
      '海端鄉',
      '達仁鄉',
      '金峰鄉',
      '蘭嶼鄉'
    ],
    '澎湖縣': ['馬公市', '湖西鄉', '白沙鄉', '西嶼鄉', '望安鄉', '七美鄉'],
    '金門縣': ['金城鎮', '金湖鎮', '金沙鎮', '金寧鄉', '烈嶼鄉', '烏坵鄉'],
    '連江縣': ['南竿鄉', '北竿鄉', '莒光鄉', '東引鄉'],
  };

  String? _selectedCity;
  String? _selectedDistrict;

  Future<void> _executeSetup() async {
    if (_selectedCity == null || _selectedDistrict == null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(const SnackBar(content: Text('請選擇完整的縣市與行政區')));
      return;
    }

    setState(() => _step = 1);

    try {
      const _JsonMap defaultSlot = {
        'state': 1,
        'start': '00:00',
        'end': '00:00'
      };
      await Supabase.instance.client.from('devices').update({
        'address': '$_selectedCity$_selectedDistrict',
        'tou_settings': {
          'isSeasonModeEnabled': false,
          'summerStartMonth': 6,
          'summerEndMonth': 9,
          'winterSlot0': defaultSlot,
          'winterSlot1': defaultSlot,
          'summerSlot0': defaultSlot,
          'summerSlot1': defaultSlot,
        },
      }).eq('id', widget.deviceDbId);

      try {
        await Supabase.instance.client.functions.invoke(
          'send-device-command',
          body: {
            'sn': widget.inverterSn,
            'commands': [
              '^S011DST0,06,09\r',
              '^S019TOU0,0,1,0000,0000\r',
              '^S019TOU0,1,1,0000,0000\r',
            ],
          },
        );
      } catch (cmdError) {
        debugPrint('設備離線，指令下發失敗: $cmdError');
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(
              const SnackBar(
                content: Text('已儲存安裝區域！充電排程將於設備上線後同步。'),
                backgroundColor: Colors.orange,
              ),
            );
        }
      }

      if (!mounted) return;
      setState(() => _step = 2);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text('資料庫儲存失敗，請檢查手機網路連線'),
            backgroundColor: Colors.redAccent,
          ),
        );
      setState(() => _step = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
      child: AlertDialog(
        backgroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.auto_awesome, color: Colors.teal.shade400),
            const SizedBox(width: 8),
            const Text(
              '設備初始設定精靈',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),
          ],
        ),
        content: _buildContent(),
        actions: _buildActions(),
      ),
    );
  }

  Widget _buildContent() {
    switch (_step) {
      case 0:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            const Text(
              '請設定安裝區域：',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              hint: const Text('選擇縣/市', style: TextStyle(fontSize: 13)),
              items: _taiwanLocations.keys
                  .map(
                    (city) => DropdownMenuItem(
                      value: city,
                      child: Text(city, style: const TextStyle(fontSize: 13)),
                    ),
                  )
                  .toList(),
              onChanged: (val) => setState(() {
                _selectedCity = val;
                _selectedDistrict = null;
              }),
              decoration: InputDecoration(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey(_selectedCity),
              initialValue: _selectedDistrict,
              hint: const Text('選擇行政區', style: TextStyle(fontSize: 13)),
              items: (_selectedCity == null
                      ? const <String>[]
                      : _taiwanLocations[_selectedCity]!)
                  .map(
                    (dist) => DropdownMenuItem(
                      value: dist,
                      child: Text(dist, style: const TextStyle(fontSize: 13)),
                    ),
                  )
                  .toList(),
              onChanged: (val) => setState(() => _selectedDistrict = val),
              decoration: InputDecoration(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              '安裝區域設定完成後，接著將設定初始充電排程',
              style: TextStyle(fontSize: 11, color: Colors.black45),
            ),
          ],
        );
      case 1:
        return const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: 20),
            CircularProgressIndicator(color: Colors.orangeAccent),
            SizedBox(height: 24),
            Text(
              '正在寫入設備，請稍待...',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
            SizedBox(height: 20),
          ],
        );
      case 2:
      default:
        return const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: 20),
            Icon(
              Icons.rocket_launch_rounded,
              color: Colors.orangeAccent,
              size: 60,
            ),
            SizedBox(height: 24),
            Text(
              '恭喜！已完成初始設定',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: Colors.black87,
              ),
            ),
          ],
        );
    }
  }

  List<Widget> _buildActions() {
    if (_step == 0) {
      return [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('稍後設定', style: TextStyle(color: Colors.grey)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.teal,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          onPressed: _executeSetup,
          child: const Text(
            '下一步：設定排程',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
        ),
      ];
    } else if (_step == 2) {
      return [
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.teal,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () {
              Navigator.pop(context);
              widget.onSetupComplete();
            },
            child: const Text(
              '開始使用',
              style:
                  TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ];
    }
    return const [];
  }
}

class _SoftLitWindowsLayer extends StatelessWidget {
  final double opacity;
  final ColorFilter warmMatrix;
  final Widget houseChild;

  const _SoftLitWindowsLayer({
    required this.opacity,
    required this.warmMatrix,
    required this.houseChild,
  });

  // 🎯 1/4 設計稿解析度離屏高斯遮罩（全生命週期僅烘焙 1 次，約占 895 KB）
  static const int _kMaskW = 662;
  static const int _kMaskH = 338;
  static dynamic _cachedWindowMask;
  static bool _maskBakeFailed = false;

  // 極端環境不支援同步離屏烘焙時的 8 階細膩後備參數
  static const List<_DoublePair> _fallbackFeatherSteps = [
    [0.0, 0.10],
    [5.0, 0.13],
    [10.0, 0.16],
    [15.0, 0.20],
    [20.0, 0.24],
    [26.0, 0.30],
    [32.0, 0.38],
    [38.0, 0.48],
  ];

  static dynamic _getOrBakeWindowMask() {
    if (_cachedWindowMask != null || _maskBakeFailed) {
      return _cachedWindowMask;
    }
    try {
      final Size maskSize = Size(_kMaskW.toDouble(), _kMaskH.toDouble());
      final PictureRecorder recorder = PictureRecorder();
      final Canvas canvas = Canvas(recorder, Offset.zero & maskSize);

      // 1. 嚴格限制在窗框外緣 (inset = 0.0)，防止模糊光暈溢散到灰色水泥外牆
      final Path outerWindowClip = _buildInsetWindowPaths(maskSize, 0.0);
      canvas.clipPath(outerWindowClip);

      // 2. 鋪設極淡的窗邊環境底光，銜接深色窗框
      canvas.drawPath(
        outerWindowClip,
        Paint()..color = Colors.white.withValues(alpha: 0.08),
      );

      // 3. 以 2D 高斯模糊繪製內縮亮區，產生無矩形階梯的連續柔光過渡
      // 💡 微調旋鈕：想讓暗邊更寬可將 20.0 調至 24.0；想讓漸層更柔和可將 4.4 調至 5.5（改完需按大寫 R 重啟）
      canvas.drawPath(
        _buildInsetWindowPaths(maskSize, 20.0),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.85)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.4),
      );

      _cachedWindowMask =
          recorder.endRecording().toImageSync(_kMaskW, _kMaskH);
    } catch (_) {
      _maskBakeFailed = true;
    }
    return _cachedWindowMask;
  }

  @override
  Widget build(BuildContext context) {
    final Widget litHouse = Stack(
      fit: StackFit.expand,
      children: [
        ColorFiltered(
          colorFilter: warmMatrix,
          child: houseChild,
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                const Color(0xFFFEF3C7).withValues(alpha: 0.18),
                const Color(0xFFFFFBEB).withValues(alpha: 0.05),
              ],
            ),
          ),
        ),
      ],
    );

    final dynamic maskImage = _getOrBakeWindowMask();

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(painter: _WindowBloomUnderlayPainter(opacity: opacity)),
          if (maskImage != null)
            Opacity(
              opacity: opacity.clamp(0.0, 1.0),
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (Rect bounds) {
                  final Matrix4 matrix = Matrix4.diagonal3Values(
                    bounds.width / _kMaskW,
                    bounds.height / _kMaskH,
                    1.0,
                  )..setTranslationRaw(bounds.left, bounds.top, 0.0);
                  return ImageShader(
                    maskImage,
                    TileMode.clamp,
                    TileMode.clamp,
                    matrix.storage,
                    filterQuality: FilterQuality.low,
                  );
                },
                child: litHouse,
              ),
            )
          else
            for (final step in _fallbackFeatherSteps)
              Opacity(
                opacity: (step[1] * opacity).clamp(0.0, 1.0),
                child: ClipPath(
                  clipper: _WindowSoftClipper(inset: step[0]),
                  child: litHouse,
                ),
              ),
        ],
      ),
    );
  }
}

class _WindowBloomUnderlayPainter extends CustomPainter {
  final double opacity;
  const _WindowBloomUnderlayPainter({required this.opacity});

  @override
  void paint(Canvas canvas, Size size) {
    if (kIsWeb) return;
    canvas.drawPath(
      _buildInsetWindowPaths(size, 6.0),
      Paint()
        ..color = const Color(0xFFFDE68A).withValues(alpha: 0.12 * opacity)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10.0),
    );
  }

  @override
  bool shouldRepaint(covariant _WindowBloomUnderlayPainter oldDelegate) =>
      oldDelegate.opacity != opacity;
}

class _WindowSoftClipper extends CustomClipper<Path> {
  final double inset;
  const _WindowSoftClipper({required this.inset});

  @override
  Path getClip(Size size) => _buildInsetWindowPaths(size, inset);

  @override
  bool shouldReclip(covariant _WindowSoftClipper oldClipper) =>
      oldClipper.inset != inset;
}

Path _buildInsetWindowPaths(Size size, double inset) {
  final double sx = size.width / 2648.0;
  final double sy = size.height / 1353.0;
  final Path combined = Path();

  const List<_QuadPoints> quads = [
    [870, 1182, 484, 596, 804, 688],
    [870, 1182, 764, 882, 1130, 1000],
    [1192, 1584, 596, 474, 680, 804],
    [1192, 1584, 882, 754, 990, 1130],
    [1656, 1974, 452, 352, 548, 652],
    [1656, 1974, 734, 622, 844, 960],
  ];

  for (final q in quads) {
    final double xL = q[0],
        xR = q[1],
        yTL = q[2],
        yTR = q[3],
        yBR = q[4],
        yBL = q[5];
    final double span = xR - xL;
    if (span <= inset * 2.2) continue;

    final double mTop = (yTR - yTL) / span;
    final double mBot = (yBR - yBL) / span;
    final double vPad = inset * 1.06;

    final double nxL = xL + inset;
    final double nxR = xR - inset;
    final double nyTL = yTL + mTop * inset + vPad;
    final double nyTR = yTR - mTop * inset + vPad;
    final double nyBR = yBR - mBot * inset - vPad;
    final double nyBL = yBL + mBot * inset - vPad;

    if (nyBL <= nyTL || nyBR <= nyTR) continue;

    combined.addPath(
      Path()
        ..moveTo(nxL * sx, nyTL * sy)
        ..lineTo(nxR * sx, nyTR * sy)
        ..lineTo(nxR * sx, nyBR * sy)
        ..lineTo(nxL * sx, nyBL * sy)
        ..close(),
      Offset.zero,
    );
  }

  return combined;
}

class _HouseLightingStyle {
  final Color wallModulate;
  final double indoorAlpha;
  final Color sunGlowBaseColor;
  final double sunGlowAlpha;
  final double sunAlignX;
  final double shadowAlpha;
  final double shadowOffsetX;

  const _HouseLightingStyle({
    required this.wallModulate,
    required this.indoorAlpha,
    required this.sunGlowBaseColor,
    required this.sunGlowAlpha,
    required this.sunAlignX,
    required this.shadowAlpha,
    required this.shadowOffsetX,
  });

  static _HouseLightingStyle lerp(
    _HouseLightingStyle a,
    _HouseLightingStyle b,
    double t,
  ) {
    return _HouseLightingStyle(
      wallModulate:
          Color.lerp(a.wallModulate, b.wallModulate, t) ?? b.wallModulate,
      indoorAlpha: a.indoorAlpha + (b.indoorAlpha - a.indoorAlpha) * t,
      sunGlowBaseColor: Color.lerp(a.sunGlowBaseColor, b.sunGlowBaseColor, t) ??
          b.sunGlowBaseColor,
      sunGlowAlpha: a.sunGlowAlpha + (b.sunGlowAlpha - a.sunGlowAlpha) * t,
      sunAlignX: a.sunAlignX + (b.sunAlignX - a.sunAlignX) * t,
      shadowAlpha: a.shadowAlpha + (b.shadowAlpha - a.shadowAlpha) * t,
      shadowOffsetX:
          a.shadowOffsetX + (b.shadowOffsetX - a.shadowOffsetX) * t,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _HouseLightingStyle &&
          wallModulate == other.wallModulate &&
          indoorAlpha == other.indoorAlpha &&
          sunGlowBaseColor == other.sunGlowBaseColor &&
          sunGlowAlpha == other.sunGlowAlpha &&
          sunAlignX == other.sunAlignX &&
          shadowAlpha == other.shadowAlpha &&
          shadowOffsetX == other.shadowOffsetX;

  @override
  int get hashCode => Object.hash(
        wallModulate,
        indoorAlpha,
        sunGlowBaseColor,
        sunGlowAlpha,
        sunAlignX,
        shadowAlpha,
        shadowOffsetX,
      );
}

class _HouseLightingTween extends Tween<_HouseLightingStyle> {
  _HouseLightingTween({super.end});

  @override
  _HouseLightingStyle lerp(double t) =>
      _HouseLightingStyle.lerp(begin!, end!, t);
}

// ==========================================
// 🔋 外牆儲能系統（像素級最終定案版 + 純內縮抗鋸齒羽化）
// ==========================================
class _SoftLitEssEquipmentLayer extends StatelessWidget {
  final double opacity;
  final ColorFilter brightMatrix;
  final Widget houseChild;

  const _SoftLitEssEquipmentLayer({
    required this.opacity,
    required this.brightMatrix,
    required this.houseChild,
  });

  static const double featherScale = 1.0;

  // 🎯 1/2 設計稿解析度離屏高斯遮罩（保留斜邊銳利抗鋸齒，全生命週期僅烘焙 1 次）
  static const int _kMaskW = 1324;
  static const int _kMaskH = 676;
  static dynamic _cachedEssMask;
  static bool _maskBakeFailed = false;

  // 極端環境不支援同步離屏烘焙時的 5 階純內縮後備參數
  static const List<_DoublePair> _fallbackFeatherSteps = [
    [0.0, 0.18],
    [-1.0, 0.28],
    [-2.0, 0.42],
    [-3.2, 0.62],
    [-4.5, 0.92],
  ];

  static dynamic _getOrBakeEssMask() {
    if (_cachedEssMask != null || _maskBakeFailed) {
      return _cachedEssMask;
    }
    try {
      final Size maskSize = Size(_kMaskW.toDouble(), _kMaskH.toDouble());
      final PictureRecorder recorder = PictureRecorder();
      final Canvas canvas = Canvas(recorder, Offset.zero & maskSize);

      // 1. 嚴格鎖死在 0.0 外緣輪廓，防止任何白光溢散到後方深灰色外牆與地面
      final Path outerClip =
          const _EssEquipmentSoftClipper(expandPx: 0.0).getClip(maskSize);
      canvas.clipPath(outerClip);

      // 2. 鋪設極薄抗鋸齒邊界底層，讓機身斜角自然融入牆面陰影
      canvas.drawPath(
        outerClip,
        Paint()..color = Colors.white.withValues(alpha: 0.20),
      );

      // 3. 內縮 -2.4px 並以高斯模糊柔化邊緣，機身中心維持 ~99% 純白高亮度
      // 💡 微調旋鈕：想讓機身邊緣更柔和可將 -2.4 調至 -3.2、blur 1.3 調至 1.8（改完需按大寫 R 重啟）
      final Path innerCore =
          const _EssEquipmentSoftClipper(expandPx: -2.4 * featherScale)
              .getClip(maskSize);
      canvas.drawPath(
        innerCore,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.98)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.3),
      );

      _cachedEssMask =
          recorder.endRecording().toImageSync(_kMaskW, _kMaskH);
    } catch (_) {
      _maskBakeFailed = true;
    }
    return _cachedEssMask;
  }

  @override
  Widget build(BuildContext context) {
    final Widget brightHouse = ColorFiltered(
      colorFilter: brightMatrix,
      child: houseChild,
    );

    final dynamic maskImage = _getOrBakeEssMask();

    return RepaintBoundary(
      child: maskImage != null
          ? Opacity(
              opacity: opacity.clamp(0.0, 1.0),
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (Rect bounds) {
                  final Matrix4 matrix = Matrix4.diagonal3Values(
                    bounds.width / _kMaskW,
                    bounds.height / _kMaskH,
                    1.0,
                  )..setTranslationRaw(bounds.left, bounds.top, 0.0);
                  return ImageShader(
                    maskImage,
                    TileMode.clamp,
                    TileMode.clamp,
                    matrix.storage,
                    filterQuality: FilterQuality.low,
                  );
                },
                child: brightHouse,
              ),
            )
          : Stack(
              fit: StackFit.expand,
              children: [
                for (final step in _fallbackFeatherSteps)
                  Opacity(
                    opacity: (step[1] * opacity).clamp(0.0, 1.0),
                    child: ClipPath(
                      clipper: _EssEquipmentSoftClipper(
                        expandPx: step[0] * featherScale,
                      ),
                      child: brightHouse,
                    ),
                  ),
              ],
            ),
    );
  }
}

class _EssEquipmentSoftClipper extends CustomClipper<Path> {
  final double expandPx;
  const _EssEquipmentSoftClipper({required this.expandPx});

  static const double invDx = 0.0;
  static const double invDy = 0.0;
  static const double batDx = 0.0;
  static const double batDy = 0.0;

  // 1. 上方：儲能逆變器
  static const _IsoPolygon _inverterRedBoxPoly = [
    [652, 602],
    [731, 626],
    [731, 784],
    [711, 790],
    [639, 761],
    [639, 606],
  ];

  // 2. 下方：雙層壁掛電池組
  static const _IsoPolygon _batteryRedBoxPoly = [
    [648, 781],
    [741, 815],
    [741, 1011],
    [704, 1022],
    [615, 990],
    [615, 791],
  ];

  void _addMiterOffsetPolygon(
    Path path,
    _IsoPolygon poly,
    double sx,
    double sy,
    double offsetX,
    double offsetY,
  ) {
    final int n = poly.length;
    if (n < 3) return;

    for (int i = 0; i < n; i++) {
      final _IsoPoint prev = poly[(i - 1 + n) % n];
      final _IsoPoint curr = poly[i];
      final _IsoPoint next = poly[(i + 1) % n];

      final double e1x = curr[0] - prev[0];
      final double e1y = curr[1] - prev[1];
      final double len1 = Offset(e1x, e1y).distance.clamp(0.001, 99999.0);
      final double n1x = e1y / len1;
      final double n1y = -e1x / len1;

      final double e2x = next[0] - curr[0];
      final double e2y = next[1] - curr[0 + 1];
      final double len2 = Offset(e2x, e2y).distance.clamp(0.001, 99999.0);
      final double n2x = e2y / len2;
      final double n2y = -e2x / len2;

      final double bx = n1x + n2x;
      final double by = n1y + n2y;
      final double denom = (1.0 + (n1x * n2x + n1y * n2y)).clamp(0.25, 4.0);

      final double nx = curr[0] + (bx / denom) * expandPx + offsetX;
      final double ny = curr[1] + (by / denom) * expandPx + offsetY;

      if (i == 0) {
        path.moveTo(nx * sx, ny * sy);
      } else {
        path.lineTo(nx * sx, ny * sy);
      }
    }
    path.close();
  }

  @override
  Path getClip(Size size) {
    final double sx = size.width / 2648.0;
    final double sy = size.height / 1353.0;
    final Path path = Path();

    _addMiterOffsetPolygon(path, _inverterRedBoxPoly, sx, sy, invDx, invDy);
    _addMiterOffsetPolygon(path, _batteryRedBoxPoly, sx, sy, batDx, batDy);

    return path;
  }

  @override
  bool shouldReclip(covariant _EssEquipmentSoftClipper oldClipper) =>
      oldClipper.expandPx != expandPx;
}
// ==========================================
// 🪞 黑曜石鏡面地板建築倒影層（日夜連續平滑過渡版：白天極淡 -> 傍晚漸顯 -> 深夜深邃鮮明）
// ==========================================
class _TeslaFloorReflectionLayer extends StatelessWidget {
  final Widget houseChild;
  final Color wallModulate;
  final double indoorAlpha;
  final ColorFilter warmMatrix;
  final bool isDarkEnv;
  final bool hasActiveFlow;

  const _TeslaFloorReflectionLayer({
    required this.houseChild,
    required this.wallModulate,
    required this.indoorAlpha,
    required this.warmMatrix,
    required this.isDarkEnv,
    required this.hasActiveFlow,
  });

  // 💡 微調旋鈕：隨天色「白天極淡 -> 黃昏漸顯 -> 深夜最明顯」的連續區間端點
  static const double _kBuildingReflectDayMin = 0.05; // 正午晴天最淡建築倒影
  static const double _kBuildingReflectNightMax = 0.78; // 深夜最明顯建築與暖窗倒影
  static const double _kPlinthRimReflectDayMin = 0.09; // 正午晴天最淡水泥基座倒影
  static const double _kPlinthRimReflectNightMax = 0.34; // 深夜水泥基座倒影（維持淡雅內斂）

  static const double _kVerticalSquash = 0.78;
  static const double _kPlinthRimStretch = 2.25;
  static const double _kPlinthRimFadeDist = 135.0;
  static const double _kPlinthRimThickness = 50.0; // 僅取水泥基座純垂直側面，不碰上方台階

  static const double _kDesignW = 2648.0;
  static const double _kDesignH = 1353.0;
  static const double _kExtendFactor = 1.44;

  // 外圈：水泥基座最下緣 V 字接地線
  static const double _kLeftX = 112.0;
  static const double _kLeftY = 987.0;
  static const double _kApexX = 1190.0;
  static const double _kApexY = 1344.0;
  static const double _kRightX = 2525.0;
  static const double _kRightY = 936.0;

  // 內圈：房屋垂直外牆與水泥露台的交界牆腳線
  static const double _kWallLeftX = 505.0;
  static const double _kWallLeftY = 922.0;
  static const double _kWallApexX = 1187.0;
  static const double _kWallApexY = 1152.0;
  static const double _kWallRightX = 2045.0;
  static const double _kWallRightY = 875.0;

  Widget _buildCleanBuildingHalf({
    required double width,
    required double height,
    required double extendedHeight,
    required bool isLeftHalf,
    required Widget wallOnlySource,
  }) {
    final double sx = width / _kDesignW;
    final double sy = height / _kDesignH;

    const double rimDrop = 50.0;
    final double x1 = (isLeftHalf ? _kWallLeftX : _kWallApexX) * sx;
    final double y1 = ((isLeftHalf ? _kWallLeftY : _kWallApexY) + rimDrop) * sy;
    final double x2 = (isLeftHalf ? _kWallApexX : _kWallRightX) * sx;
    final double y2 = ((isLeftHalf ? _kWallApexY : _kWallRightY) + rimDrop) * sy;

    final double m = (y2 - y1) / (x2 - x1);
    final double c = y1 - m * x1;
    const double k = _kVerticalSquash;

    final Matrix4 skewMirrorMatrix = Matrix4.identity()
      ..setEntry(1, 0, (1.0 + k) * m)
      ..setEntry(1, 1, -k)
      ..setTranslationRaw(0.0, (1.0 + k) * c, 0.0);

    final double px1 = (isLeftHalf ? _kLeftX : _kApexX) * sx;
    final double py1 = (isLeftHalf ? _kLeftY : _kApexY) * sy;
    final double px2 = (isLeftHalf ? _kApexX : _kRightX) * sx;
    final double py2 = (isLeftHalf ? _kApexY : _kRightY) * sy;

    final double fadeSpan = 225.0 * sy;
    final double dx = px2 - px1;
    final double dy = py2 - py1;
    final double len = Offset(dx, dy).distance.clamp(1.0, 99999.0);
    double nx = -dy / len;
    double ny = dx / len;
    if (ny < 0) {
      nx = -nx;
      ny = -ny;
    }
    final Offset mid = Offset((px1 + px2) * 0.5, (py1 + py2) * 0.5);
    final Offset end = mid + Offset(nx * fadeSpan, ny * fadeSpan);

    return ClipRect(
      clipper: _HalfHorizontalSplitClipper(
        splitX: _kWallApexX * sx,
        isLeftHalf: isLeftHalf,
      ),
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (_) {
          return LinearGradient(
            begin: Alignment(
              (mid.dx / width) * 2.0 - 1.0,
              (mid.dy / extendedHeight) * 2.0 - 1.0,
            ),
            end: Alignment(
              (end.dx / width) * 2.0 - 1.0,
              (end.dy / extendedHeight) * 2.0 - 1.0,
            ),
            colors: const [
              Color(0xF2FFFFFF),
              Color(0xA6FFFFFF),
              Color(0x42FFFFFF),
              Colors.transparent,
            ],
            stops: const [0.0, 0.36, 0.72, 1.0],
          ).createShader(Rect.fromLTWH(0, 0, width, extendedHeight));
        },
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: Transform(
              transform: skewMirrorMatrix,
              child: wallOnlySource,
            ),
          ),
        ),
      ),
    );
  }

  // 修長清透版水泥基座側面立面倒影（從最左電線桿水泥角到最右小樹水泥角一氣呵成）
  Widget _buildExtendedPlinthRimHalf({
    required double width,
    required double height,
    required double extendedHeight,
    required bool isLeftHalf,
    required Widget rimOnlySource,
  }) {
    final double sx = width / _kDesignW;
    final double sy = height / _kDesignH;

    final double x1 = (isLeftHalf ? _kLeftX : _kApexX) * sx;
    final double y1 = (isLeftHalf ? _kLeftY : _kApexY) * sy;
    final double x2 = (isLeftHalf ? _kApexX : _kRightX) * sx;
    final double y2 = (isLeftHalf ? _kApexY : _kRightY) * sy;

    final double m = (y2 - y1) / (x2 - x1);
    final double c = y1 - m * x1;
    const double k = _kPlinthRimStretch;

    final Matrix4 rimMirrorMatrix = Matrix4.identity()
      ..setEntry(1, 0, (1.0 + k) * m)
      ..setEntry(1, 1, -k)
      ..setTranslationRaw(0.0, (1.0 + k) * c, 0.0);

    final double fadeSpan = _kPlinthRimFadeDist * sy;
    final double dx = x2 - x1;
    final double dy = y2 - y1;
    final double len = Offset(dx, dy).distance.clamp(1.0, 99999.0);
    double nx = -dy / len;
    double ny = dx / len;
    if (ny < 0) {
      nx = -nx;
      ny = -ny;
    }
    final Offset mid = Offset((x1 + x2) * 0.5, (y1 + y2) * 0.5);
    final Offset end = mid + Offset(nx * fadeSpan, ny * fadeSpan);

    return ClipRect(
      clipper: _HalfHorizontalSplitClipper(
        splitX: _kApexX * sx,
        isLeftHalf: isLeftHalf,
      ),
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (_) {
          return LinearGradient(
            begin: Alignment(
              (mid.dx / width) * 2.0 - 1.0,
              (mid.dy / extendedHeight) * 2.0 - 1.0,
            ),
            end: Alignment(
              (end.dx / width) * 2.0 - 1.0,
              (end.dy / extendedHeight) * 2.0 - 1.0,
            ),
            colors: const [
              Color(0xE6FFFFFF),
              Color(0x78FFFFFF),
              Color(0x24FFFFFF),
              Colors.transparent,
            ],
            stops: const [0.0, 0.36, 0.72, 1.0],
          ).createShader(Rect.fromLTWH(0, 0, width, extendedHeight));
        },
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: Transform(
              transform: rimMirrorMatrix,
              child: rimOnlySource,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 🎯 自動計算連續「天色入夜進度 nightProgress (0.0 白天正午 -> 1.0 深夜)」
    // 1. 從 wallModulate RGB 亮度反推外牆變暗程度（白天純白=0.0，夜間深藍灰≈0.56 -> 正規化至 0.0~1.0）
    final double wallLuma =
        0.299 * wallModulate.r + 0.587 * wallModulate.g + 0.114 * wallModulate.b;
    final double wallDarkness = ((1.0 - wallLuma) / 0.56).clamp(0.0, 1.0);

    // 2. 結合「室內亮燈進度 (65% 權重)」與「外牆暗度 (35% 權重)」並套用平滑 S 曲線 (Smoothstep)
    final double rawProgress =
        (indoorAlpha.clamp(0.0, 1.0) * 0.65 + wallDarkness * 0.35)
            .clamp(0.0, 1.0);
    final double nightProgress =
        rawProgress * rawProgress * (3.0 - 2.0 * rawProgress);

    final double buildingAlpha = lerpDouble(
          _kBuildingReflectDayMin,
          _kBuildingReflectNightMax,
          nightProgress,
        ) ??
        _kBuildingReflectDayMin;

    final double rimAlpha = lerpDouble(
          _kPlinthRimReflectDayMin,
          _kPlinthRimReflectNightMax,
          nightProgress,
        ) ??
        _kPlinthRimReflectDayMin;

    final Color mirrorWallTint = Color.lerp(
          wallModulate,
          const Color(0xFF334155),
          0.12 + 0.20 * nightProgress,
        ) ??
        wallModulate;

    final Widget verticalBuildingOnly = ClipPath(
      clipper: const _VerticalBuildingOnlyClipper(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColorFiltered(
            colorFilter: ColorFilter.mode(mirrorWallTint, BlendMode.modulate),
            child: houseChild,
          ),
          if (indoorAlpha > 0.02)
            Opacity(
              opacity: (indoorAlpha * 0.95).clamp(0.0, 1.0),
              child: ClipPath(
                clipper: const _WindowSoftClipper(inset: 0.0),
                child: ColorFiltered(
                  colorFilter: warmMatrix,
                  child: houseChild,
                ),
              ),
            ),
          if (indoorAlpha > 0.02)
            Opacity(
              opacity: (indoorAlpha * 0.48).clamp(0.0, 0.48),
              child: ClipPath(
                clipper: const _EssEquipmentSoftClipper(expandPx: 0.0),
                child: houseChild,
              ),
            ),
        ],
      ),
    );

    final Widget plinthSideRimOnly = ClipPath(
      clipper: const _PlinthVerticalSideOnlyClipper(
        rimThickness: _kPlinthRimThickness,
      ),
      child: ColorFiltered(
        colorFilter: ColorFilter.mode(mirrorWallTint, BlendMode.modulate),
        child: houseChild,
      ),
    );

    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double w = constraints.maxWidth;
          final double h = constraints.maxHeight;
          if (w <= 0 || h <= 0) return const SizedBox.shrink();

          final double extendedH = h * _kExtendFactor;

          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: extendedH,
                child: ClipPath(
                  clipper: _BelowPlinthVBoundaryClipper(baseHeight: h),
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) {
                      return const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.white,
                          Colors.white,
                          Color(0x55FFFFFF),
                          Colors.transparent,
                        ],
                        stops: [0.0, 0.76, 0.90, 0.98],
                      ).createShader(bounds);
                    },
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        // (1) 建築垂直外牆與一樓暖窗倒影（隨入夜漸顯）
                        Positioned.fill(
                          child: Opacity(
                            opacity: buildingAlpha,
                            child: ImageFiltered(
                              imageFilter: ImageFilter.blur(
                                sigmaX: 1.6,
                                sigmaY: 4.0,
                                tileMode: TileMode.decal,
                              ),
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned.fill(
                                    child: _buildCleanBuildingHalf(
                                      width: w,
                                      height: h,
                                      extendedHeight: extendedH,
                                      isLeftHalf: true,
                                      wallOnlySource: verticalBuildingOnly,
                                    ),
                                  ),
                                  Positioned.fill(
                                    child: _buildCleanBuildingHalf(
                                      width: w,
                                      height: h,
                                      extendedHeight: extendedH,
                                      isLeftHalf: false,
                                      wallOnlySource: verticalBuildingOnly,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                        // (2) 整圈水泥基座側面立面倒影（維持淡雅延伸並隨入夜浮現）
                        Positioned.fill(
                          child: Opacity(
                            opacity: rimAlpha,
                            child: ImageFiltered(
                              imageFilter: ImageFilter.blur(
                                sigmaX: 1.1,
                                sigmaY: 4.2,
                                tileMode: TileMode.decal,
                              ),
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned.fill(
                                    child: _buildExtendedPlinthRimHalf(
                                      width: w,
                                      height: h,
                                      extendedHeight: extendedH,
                                      isLeftHalf: true,
                                      rimOnlySource: plinthSideRimOnly,
                                    ),
                                  ),
                                  Positioned.fill(
                                    child: _buildExtendedPlinthRimHalf(
                                      width: w,
                                      height: h,
                                      extendedHeight: extendedH,
                                      isLeftHalf: false,
                                      rimOnlySource: plinthSideRimOnly,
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

              // 3. 隨日夜平滑深淺過渡的黑曜石板材接地陰影邊
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: extendedH,
                child: CustomPaint(
                  painter: _ObsidianContactShadowPainter(
                    baseWidth: w,
                    baseHeight: h,
                    nightProgress: nightProgress,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _BelowPlinthVBoundaryClipper extends CustomClipper<Path> {
  final double baseHeight;
  const _BelowPlinthVBoundaryClipper({required this.baseHeight});

  @override
  Path getClip(Size size) {
    final double sx = size.width / 2648.0;
    final double sy = baseHeight / 1353.0;

    return Path()
      ..moveTo(0, 987 * sy)
      ..lineTo(112 * sx, 987 * sy)
      ..lineTo(1190 * sx, 1344 * sy)
      ..lineTo(2525 * sx, 936 * sy)
      ..lineTo(size.width, 936 * sy)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
  }

  @override
  bool shouldReclip(covariant _BelowPlinthVBoundaryClipper oldClipper) =>
      oldClipper.baseHeight != baseHeight;
}

class _VerticalBuildingOnlyClipper extends CustomClipper<Path> {
  const _VerticalBuildingOnlyClipper();

  @override
  Path getClip(Size size) {
    final double sx = size.width / 2648.0;
    final double sy = size.height / 1353.0;

    final Path buildingAbovePatio = Path()
      ..moveTo(500 * sx, 0)
      ..lineTo(2050 * sx, 0)
      ..lineTo(2050 * sx, 875 * sy)
      ..lineTo(1187 * sx, 1152 * sy)
      ..lineTo(500 * sx, 920 * sy)
      ..close();

    final Path essBody =
        const _EssEquipmentSoftClipper(expandPx: 1.0).getClip(size);
    return Path.combine(PathOperation.union, buildingAbovePatio, essBody);
  }

  @override
  bool shouldReclip(covariant _VerticalBuildingOnlyClipper oldClipper) => false;
}

class _PlinthVerticalSideOnlyClipper extends CustomClipper<Path> {
  final double rimThickness;
  const _PlinthVerticalSideOnlyClipper({required this.rimThickness});

  @override
  Path getClip(Size size) {
    final double sx = size.width / 2648.0;
    final double sy = size.height / 1353.0;
    final double t = rimThickness;

    return Path()
      ..moveTo(112 * sx, (987 - t) * sy)
      ..lineTo(1190 * sx, (1344 - t) * sy)
      ..lineTo(2525 * sx, (936 - t) * sy)
      ..lineTo(2525 * sx, 938 * sy)
      ..lineTo(1190 * sx, 1346 * sy)
      ..lineTo(112 * sx, 989 * sy)
      ..close();
  }

  @override
  bool shouldReclip(covariant _PlinthVerticalSideOnlyClipper oldClipper) =>
      oldClipper.rimThickness != rimThickness;
}

class _HalfHorizontalSplitClipper extends CustomClipper<Rect> {
  final double splitX;
  final bool isLeftHalf;

  const _HalfHorizontalSplitClipper({
    required this.splitX,
    required this.isLeftHalf,
  });

  @override
  Rect getClip(Size size) => isLeftHalf
      ? Rect.fromLTRB(0, 0, splitX, size.height)
      : Rect.fromLTRB(splitX, 0, size.width, size.height);

  @override
  bool shouldReclip(covariant _HalfHorizontalSplitClipper oldClipper) =>
      oldClipper.splitX != splitX || oldClipper.isLeftHalf != isLeftHalf;
}

class _ObsidianContactShadowPainter extends CustomPainter {
  final double baseWidth;
  final double baseHeight;
  final double nightProgress;

  const _ObsidianContactShadowPainter({
    required this.baseWidth,
    required this.baseHeight,
    required this.nightProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double sx = baseWidth / 2648.0;
    final double sy = baseHeight / 1353.0;
    final double fullH = baseHeight * 1.44;

    final Path belowPlinthClip = Path()
      ..moveTo(0, 987 * sy)
      ..lineTo(112 * sx, 987 * sy)
      ..lineTo(1190 * sx, 1344 * sy)
      ..lineTo(2525 * sx, 936 * sy)
      ..lineTo(baseWidth, 936 * sy)
      ..lineTo(baseWidth, fullH)
      ..lineTo(0, fullH)
      ..close();

    canvas.save();
    canvas.clipPath(belowPlinthClip);

    final double midAlpha = lerpDouble(0.24, 0.70, nightProgress) ?? 0.24;
    final double coreAlpha = lerpDouble(0.38, 0.92, nightProgress) ?? 0.38;

    // 1. 緊湊柔和的接地暗暈（隨天色入夜漸深）
    final Path midSeamPath = Path()
      ..moveTo(112 * sx, 988.5 * sy)
      ..lineTo(1190 * sx, 1345.5 * sy)
      ..lineTo(2525 * sx, 937.5 * sy);
    canvas.drawPath(
      midSeamPath,
      Paint()
        ..color = Colors.black.withValues(alpha: midAlpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8.5 * sy
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3.0 * sy),
    );

    // 2. 貼邊銳利黑曜石接觸縫隙
    final Path coreCreasePath = Path()
      ..moveTo(112 * sx, 987.5 * sy)
      ..lineTo(1190 * sx, 1344.5 * sy)
      ..lineTo(2525 * sx, 936.5 * sy);
    canvas.drawPath(
      coreCreasePath,
      Paint()
        ..color = Colors.black.withValues(alpha: coreAlpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4 * sy
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 0.6 * sy),
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ObsidianContactShadowPainter oldDelegate) =>
      oldDelegate.baseWidth != baseWidth ||
      oldDelegate.baseHeight != baseHeight ||
      oldDelegate.nightProgress != nightProgress;
}