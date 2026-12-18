import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../widgets/chart_painters.dart';

typedef JsonMap = Map<String, dynamic>;
typedef JsonMapList = List<JsonMap>;
typedef ConnectivityList = List<ConnectivityResult>;
typedef AsyncTask = Future<dynamic>;
typedef LegendEntry = MapEntry<Color, String>;

class AnalysisScreen extends StatefulWidget {
  final String deviceDbId;
  final bool isActive;

  const AnalysisScreen({
    super.key,
    required this.deviceDbId,
    this.isActive = true,
  });

  @override
  State<AnalysisScreen> createState() => _AnalysisScreenState();
}

class _AnalysisScreenState extends State<AnalysisScreen> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const Color _kBgTop = Color(0xFF0A0E14);
  static const Color _kBgBottom = Color(0xFF030406);
  static const Color _kDarkCardBg = Color(0xFF1E2631);
  static const Color _kAccentTeal = Color(0xFF2DD4BF);
  static const Color _kAccentGreen = Color(0xFF4ADE80);
  static const Color _kAccentAmber = Color(0xFFFBBF24);
  static const double _kCardOpacity = 0.75;
  static const double _kCardBorderOpacity = 0.14;

  late final TabController _tabController;
  final ValueNotifier<Offset?> _touchPosNotifier = ValueNotifier<Offset?>(null);

  DateTime selectedDate = DateTime.now();
  DateTime? _earliestDataDate;
  String? _cachedSn;
  String? _subscribedSn;

  JsonMap? _dailyEnergyStats;
  JsonMap? _realtimeLatestTest;
  JsonMap? _realtimeLatestInvPs;

  JsonMapList _historyTelemetryList = [];
  JsonMapList _historyInvPsList = [];

  bool _isLoadingData = true;
  bool _isOnline = true;
  Timer? _realtimeRefreshTimer;
  Timer? _statsDebounceTimer;
  RealtimeChannel? _testChannel;
  RealtimeChannel? _psChannel;
  RealtimeChannel? _deviceChannel;
  StreamSubscription<ConnectivityList>? _connectivitySubscription;

  String _tariffMode = '一般累進表燈(住商)';
  JsonMapList _dailySavingsData = [];
  double _monthlySavings = 0.0;
  double _yearlySavings = 0.0;
  int? _cachedSavingsMonthKey;
  int? _cachedSavingsYear;
  bool _isLoadingSavings = true;

  SupabaseClient get _supabase => Supabase.instance.client;

  String _twoDigits(int n) => n.toString().padLeft(2, '0');
  String _formatDate(DateTime d) => '${d.year}-${_twoDigits(d.month)}-${_twoDigits(d.day)}';
  DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);
  bool get _isViewingToday => _dateOnly(selectedDate).isAtSameMomentAs(_dateOnly(DateTime.now()));

  double? _tryDouble(dynamic val) => val != null ? double.tryParse(val.toString()) : null;

  String _formatPower(double? watts) {
    if (watts == null) return '--';
    if (watts >= 1000) return '${(watts / 1000.0).toStringAsFixed(2)} kW';
    return '${watts.toStringAsFixed(0)} W';
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this)
      ..addListener(() {
        if (!_tabController.indexIsChanging) {
          _touchPosNotifier.value = null;
        }
      });
    WidgetsBinding.instance.addObserver(this);

    _setupDeviceTariffSubscription();
    _fetchAllAnalysisData(forceRefreshPeriodSavings: true);
    _startTimer();

    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((ConnectivityList result) {
      final bool hasNetwork = !result.contains(ConnectivityResult.none);
      if (!hasNetwork && _isOnline) {
        _isOnline = false;
        _realtimeRefreshTimer?.cancel();
      } else if (hasNetwork && !_isOnline) {
        _isOnline = true;
        _subscribedSn = null;
        _setupDeviceTariffSubscription();
        _fetchAllAnalysisData(isSilent: true, forceRefreshPeriodSavings: true);
        _startTimer();
      }
    });
  }

  void _unsubscribeRealtime() {
    _testChannel?.unsubscribe();
    _psChannel?.unsubscribe();
    _deviceChannel?.unsubscribe();
    _testChannel = null;
    _psChannel = null;
    _deviceChannel = null;
    _subscribedSn = null;
  }

  // 🎯 第一重同步：即時監聽 devices 資料表的 electricity_tariff 異動，0 延遲重繪 TOU 底色與收益
  void _setupDeviceTariffSubscription() {
    if (widget.deviceDbId.isEmpty) return;
    _deviceChannel?.unsubscribe();

    _deviceChannel = _supabase.channel('analysis_device_${widget.deviceDbId}')
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'devices',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'id',
          value: widget.deviceDbId,
        ),
        callback: (payload) {
          if (!mounted) return;
          final String? newTariff = payload.newRecord['electricity_tariff']?.toString();
          _applyTariffIfChanged(newTariff);
        },
      ).subscribe();
  }

  // 🎯 第二重同步：當使用者切換至「分析」分頁時，主動輕量確認最新電價方案（防漏接推播）
  Future<void> _syncTariffFromDb() async {
    if (widget.deviceDbId.isEmpty) return;
    try {
      final devRes = await _supabase
          .from('devices')
          .select('sn, electricity_tariff')
          .eq('id', widget.deviceDbId)
          .maybeSingle();
      if (!mounted || devRes == null) return;

      _cachedSn ??= (devRes['sn'] ?? '').toString();
      final String newTariff = (devRes['electricity_tariff'] ?? '一般累進表燈(住商)').toString();
      _applyTariffIfChanged(newTariff);
    } catch (e) {
      debugPrint('Sync Tariff Error: $e');
    }
  }

  void _applyTariffIfChanged(String? newTariff) {
    if (newTariff == null || newTariff.isEmpty || newTariff == _tariffMode) return;
    setState(() {
      _tariffMode = newTariff;
      _cachedSavingsMonthKey = null;
      _cachedSavingsYear = null;
    });
    final String sn = _cachedSn ?? '';
    if (sn.isNotEmpty) {
      _fetchSavingsData(sn, forcePeriodRefresh: true);
    }
  }

  void _ensureRealtimeSubscribed(String sn) {
    if (sn.isEmpty || _subscribedSn == sn) return;
    _testChannel?.unsubscribe();
    _psChannel?.unsubscribe();
    _subscribedSn = sn;

    _testChannel = _supabase.channel('analysis_test_$sn')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'telemetry_test',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'device_id', value: sn),
        callback: (payload) {
          if (!mounted) return;
          final JsonMap newRow = JsonMap.from(payload.newRecord);
          setState(() {
            _realtimeLatestTest = newRow;
            if (_isViewingToday) {
              _historyTelemetryList = [..._historyTelemetryList, newRow];
            }
          });
        },
      ).subscribe();

    _psChannel = _supabase.channel('analysis_ps_$sn')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'telemetry_inv_ps',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'device_id', value: sn),
        callback: (payload) {
          if (!mounted) return;
          final JsonMap newRow = JsonMap.from(payload.newRecord);
          setState(() {
            _realtimeLatestInvPs = newRow;
            if (_isViewingToday) {
              _historyInvPsList = [..._historyInvPsList, newRow];
            }
          });
          if (_isViewingToday) {
            _scheduleDailyStatsRefresh(sn);
          }
        },
      ).subscribe();
  }

  void _scheduleDailyStatsRefresh(String sn) {
    _statsDebounceTimer?.cancel();
    _statsDebounceTimer = Timer(const Duration(seconds: 2), () async {
      if (!mounted) return;
      try {
        final String dateFormatted = _formatDate(selectedDate);
        final List dailyStats = await _supabase
            .from('daily_energy_stats')
            .select('today_load_kwh, today_grid_kwh, today_charge_kwh, today_discharge_kwh')
            .eq('device_id', sn)
            .eq('date', dateFormatted)
            .limit(1);
        if (mounted && dailyStats.isNotEmpty) {
          setState(() => _dailyEnergyStats = JsonMap.from(dailyStats.first as Map));
        }
      } catch (_) {}
    });
  }

  void _startTimer() {
    _realtimeRefreshTimer?.cancel();
    _realtimeRefreshTimer = Timer.periodic(const Duration(seconds: 300), (_) {
      // 🎯 使用者不在「分析」分頁時不浪費背景輪詢；且保留當月/當年快取不每 5 分鐘重掃整年資料
      if (!mounted || !widget.isActive) return;
      _fetchAllAnalysisData(isSilent: true, forceRefreshPeriodSavings: false);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        _subscribedSn = null;
        _setupDeviceTariffSubscription();
        _fetchAllAnalysisData(isSilent: true, forceRefreshPeriodSavings: true);
        _startTimer();
      });
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _realtimeRefreshTimer?.cancel();
      _statsDebounceTimer?.cancel();
      _unsubscribeRealtime();
    }
  }

  @override
  void didUpdateWidget(covariant AnalysisScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deviceDbId != widget.deviceDbId) {
      _cachedSn = null;
      _earliestDataDate = null;
      _cachedSavingsMonthKey = null;
      _cachedSavingsYear = null;
      _unsubscribeRealtime();
      _setupDeviceTariffSubscription();
      _fetchAllAnalysisData(forceRefreshPeriodSavings: true);
    } else if (!oldWidget.isActive && widget.isActive) {
      // 使用者剛從其他分頁切進「分析」頁，立即校驗電價方案並靜默同步今日收益
      _syncTariffFromDb();
      final String sn = _cachedSn ?? '';
      if (sn.isNotEmpty && _isViewingToday) {
        _fetchSavingsData(sn, isSilent: true, forcePeriodRefresh: false);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySubscription?.cancel();
    _realtimeRefreshTimer?.cancel();
    _statsDebounceTimer?.cancel();
    _unsubscribeRealtime();
    _touchPosNotifier.dispose();
    _tabController.dispose();
    super.dispose();
  }

  Future<JsonMapList> _fetchFullDaySeries({
    required String table,
    required String columns,
    required String sn,
    required String dayStart,
    required String dayEnd,
  }) async {
    const int pageSize = 1000;
    const int maxPages = 10;
    final JsonMapList allRows = [];
    int offset = 0;

    for (int page = 0; page < maxPages; page++) {
      final List batch = await _supabase
          .from(table)
          .select(columns)
          .eq('device_id', sn)
          .gte('created_at', dayStart)
          .lte('created_at', dayEnd)
          .order('created_at', ascending: true)
          .range(offset, offset + pageSize - 1);

      allRows.addAll(batch.map((item) => JsonMap.from(item as Map)));
      if (batch.length < pageSize) break;
      offset += pageSize;
    }

    return allRows;
  }

  Future<void> _fetchAllAnalysisData({
    bool isSilent = false,
    bool forceRefreshPeriodSavings = false,
  }) async {
    if (widget.deviceDbId.isEmpty) {
      if (mounted) setState(() => _isLoadingData = false);
      return;
    }

    if (!isSilent && mounted) setState(() => _isLoadingData = true);

    try {
      // 每次拉取分析資料皆同步確認最新 sn 與 electricity_tariff（主鍵單筆查詢極快且確保不殘留舊方案）
      final devRes = await _supabase
          .from('devices')
          .select('sn, electricity_tariff')
          .eq('id', widget.deviceDbId)
          .maybeSingle();
      if (devRes == null) {
        if (mounted) setState(() => _isLoadingData = false);
        return;
      }

      final String newTariff = (devRes['electricity_tariff'] ?? '一般累進表燈(住商)').toString();
      bool tariffChanged = false;
      if (newTariff != _tariffMode) {
        _tariffMode = newTariff;
        _cachedSavingsMonthKey = null;
        _cachedSavingsYear = null;
        tariffChanged = true;
      }
      _cachedSn = (devRes['sn'] ?? '').toString();

      final String sn = _cachedSn ?? '';
      if (sn.isEmpty) {
        if (mounted) setState(() => _isLoadingData = false);
        return;
      }

      _ensureRealtimeSubscribed(sn);
      _fetchSavingsData(
        sn,
        isSilent: isSilent,
        forcePeriodRefresh: forceRefreshPeriodSavings || tariffChanged,
      );

      final String dateFormatted = _formatDate(selectedDate);
      final String dayStart = '${dateFormatted}T00:00:00.000';
      final String dayEnd = '${dateFormatted}T23:59:59.999';
      final bool needEarliest = _earliestDataDate == null;

      final results = await Future.wait<dynamic>([
        _supabase
            .from('telemetry_test')
            .select('battery_capacity, battery_voltage, battery_current, ac_out_v_r, ac_out_v_s, ac_in_v_r, ac_in_v_s, ac_in_freq, ac_out_freq, created_at')
            .eq('device_id', sn)
            .order('created_at', ascending: false)
            .limit(1),
        _supabase
            .from('telemetry_inv_ps')
            .select('solar1_input_power, solar2_input_power, ac_out_power_percentage, ac_out_total_active_power, ac_in_total_active_power, created_at')
            .eq('device_id', sn)
            .order('created_at', ascending: false)
            .limit(1),
        _supabase
            .from('daily_energy_stats')
            .select('today_load_kwh, today_grid_kwh, today_charge_kwh, today_discharge_kwh')
            .eq('device_id', sn)
            .eq('date', dateFormatted)
            .limit(1),
        _fetchFullDaySeries(
          table: 'telemetry_test',
          columns: 'battery_capacity, battery_voltage, battery_current, ac_out_v_r, ac_out_v_s, ac_in_v_r, ac_in_v_s, ac_in_freq, ac_out_freq, inner_temp, created_at',
          sn: sn,
          dayStart: dayStart,
          dayEnd: dayEnd,
        ),
        _fetchFullDaySeries(
          table: 'telemetry_inv_ps',
          columns: 'solar1_input_power, solar2_input_power, ac_out_total_active_power, ac_in_total_active_power, battery_power_direction, created_at',
          sn: sn,
          dayStart: dayStart,
          dayEnd: dayEnd,
        ),
        if (needEarliest)
          _supabase
              .from('telemetry_test')
              .select('created_at')
              .eq('device_id', sn)
              .order('created_at', ascending: true)
              .limit(1),
      ]);

      if (needEarliest && results.length > 5) {
        final List earliestRes = results[5] as List;
        if (earliestRes.isNotEmpty) {
          final String rawTime = earliestRes.first['created_at'].toString();
          if (rawTime.length >= 19) {
            _earliestDataDate = DateTime.tryParse(rawTime.substring(0, 19));
          }
        }
      }

      final List latestTest = results[0] as List;
      final List latestInvPs = results[1] as List;
      final List dailyStats = results[2] as List;
      final JsonMapList historyTest = results[3] as JsonMapList;
      final JsonMapList historyInvPs = results[4] as JsonMapList;

      if (mounted) {
        setState(() {
          _realtimeLatestTest = latestTest.isNotEmpty ? JsonMap.from(latestTest.first as Map) : null;
          _realtimeLatestInvPs = latestInvPs.isNotEmpty ? JsonMap.from(latestInvPs.first as Map) : null;
          _dailyEnergyStats = dailyStats.isNotEmpty ? JsonMap.from(dailyStats.first as Map) : null;
          _historyTelemetryList = historyTest;
          _historyInvPsList = historyInvPs;
          _isLoadingData = false;
        });
      }
    } catch (e) {
      debugPrint('Analysis Fetch Error: $e');
      if (mounted) setState(() => _isLoadingData = false);
    }
  }

  Future<void> _fetchSavingsData(
    String sn, {
    bool isSilent = false,
    bool forcePeriodRefresh = false,
  }) async {
    if (!isSilent && mounted) setState(() => _isLoadingSavings = true);

    try {
      final String dateStr = _formatDate(selectedDate);
      final int monthKey = selectedDate.year * 100 + selectedDate.month;
      final bool fetchMonth = forcePeriodRefresh || _cachedSavingsMonthKey != monthKey;
      final bool fetchYear = forcePeriodRefresh || _cachedSavingsYear != selectedDate.year;

      final List<AsyncTask> rpcCalls = [
        _supabase.rpc('calculate_hourly_solar_savings', params: {
          'target_device_id': sn,
          'tariff_type': _tariffMode,
          'start_time': '$dateStr 00:00:00',
          'end_time': '$dateStr 23:59:59',
        }),
      ];

      if (fetchMonth) {
        final int lastDay = DateTime(selectedDate.year, selectedDate.month + 1, 0).day;
        final String ym = '${selectedDate.year}-${_twoDigits(selectedDate.month)}';
        rpcCalls.add(_supabase.rpc('calculate_hourly_solar_savings', params: {
          'target_device_id': sn,
          'tariff_type': _tariffMode,
          'start_time': '$ym-01 00:00:00',
          'end_time': '$ym-${_twoDigits(lastDay)} 23:59:59',
        }));
      }

      if (fetchYear) {
        rpcCalls.add(_supabase.rpc('calculate_hourly_solar_savings', params: {
          'target_device_id': sn,
          'tariff_type': _tariffMode,
          'start_time': '${selectedDate.year}-01-01 00:00:00',
          'end_time': '${selectedDate.year}-12-31 23:59:59',
        }));
      }

      final results = await Future.wait(rpcCalls);

      final JsonMapList parsedDay = [];
      for (final row in (results[0] as List)) {
        parsedDay.add({
          'hour': row['hour_of_day'],
          'saved': _tryDouble(row['saved_twd']) ?? 0.0,
          'period': row['tou_period'],
        });
      }
      parsedDay.sort((a, b) => (a['hour'] as int).compareTo(b['hour'] as int));

      int cursor = 1;
      double newMonthly = _monthlySavings;
      if (fetchMonth) {
        newMonthly = 0.0;
        for (final r in (results[cursor++] as List)) {
          newMonthly += _tryDouble(r['saved_twd']) ?? 0.0;
        }
        _cachedSavingsMonthKey = monthKey;
      }

      double newYearly = _yearlySavings;
      if (fetchYear) {
        newYearly = 0.0;
        for (final r in (results[cursor] as List)) {
          newYearly += _tryDouble(r['saved_twd']) ?? 0.0;
        }
        _cachedSavingsYear = selectedDate.year;
      }

      if (mounted) {
        setState(() {
          _dailySavingsData = parsedDay;
          _monthlySavings = newMonthly;
          _yearlySavings = newYearly;
          _isLoadingSavings = false;
        });
      }
    } catch (e) {
      debugPrint('Analysis Savings Error: $e');
      if (mounted) setState(() => _isLoadingSavings = false);
    }
  }

  Future<void> _selectDate(BuildContext context) async {
    final DateTime now = DateTime.now();
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: _earliestDataDate ?? DateTime(2020),
      lastDate: now,
      builder: (context, child) {
        return Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(
              primary: _kAccentTeal,
              onPrimary: Colors.black,
              surface: Color(0xFF161D26),
              onSurface: Colors.white,
            ),
            dialogTheme: const DialogThemeData(backgroundColor: Color(0xFF161D26)),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && !_dateOnly(picked).isAtSameMomentAs(_dateOnly(selectedDate))) {
      _touchPosNotifier.value = null;
      setState(() => selectedDate = picked);
      _fetchAllAnalysisData();
    }
  }

  void _showNoticeSnackBar(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(color: Colors.white)),
          backgroundColor: const Color(0xFF1E293B),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 1200),
        ),
      );
  }

  void _goPrevDay() {
    final DateTime prevDate = selectedDate.subtract(const Duration(days: 1));
    if (_earliestDataDate != null && _dateOnly(prevDate).isBefore(_dateOnly(_earliestDataDate!))) {
      _showNoticeSnackBar('該日期無歷史資料');
      return;
    }
    _touchPosNotifier.value = null;
    setState(() => selectedDate = prevDate);
    _fetchAllAnalysisData();
  }

  void _goNextDay() {
    final DateTime nextDate = selectedDate.add(const Duration(days: 1));
    if (_dateOnly(nextDate).isAfter(_dateOnly(DateTime.now()))) {
      _showNoticeSnackBar('無法選擇未來的日期時間');
      return;
    }
    _touchPosNotifier.value = null;
    setState(() => selectedDate = nextDate);
    _fetchAllAnalysisData();
  }

  BoxDecoration _darkCardDecoration({double radius = 16}) {
    return BoxDecoration(
      color: _kDarkCardBg.withValues(alpha: _kCardOpacity),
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

  Widget _buildDarkMetricCard(
    String title,
    String value, {
    Color valueColor = Colors.white,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
  }) {
    return Container(
      padding: padding,
      decoration: _darkCardDecoration(radius: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            title,
            style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(color: valueColor, fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: 0.2),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricPairRow(
    String title1,
    String val1,
    String title2,
    String val2, {
    Color val1Color = Colors.white,
    Color val2Color = Colors.white,
  }) {
    return Row(
      children: [
        Expanded(child: _buildDarkMetricCard(title1, val1, valueColor: val1Color)),
        const SizedBox(width: 10),
        Expanded(child: _buildDarkMetricCard(title2, val2, valueColor: val2Color)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final String dateStr = _formatDate(selectedDate);
    final DateTime curDayOnly = _dateOnly(selectedDate);

    final bool isPrevDisabled = _earliestDataDate != null &&
        curDayOnly.subtract(const Duration(days: 1)).isBefore(_dateOnly(_earliestDataDate!));
    final bool isNextDisabled =
        curDayOnly.add(const Duration(days: 1)).isAfter(_dateOnly(DateTime.now()));

    final double screenHeight = MediaQuery.sizeOf(context).height;
    final double dynamicChartHeight = (screenHeight * 0.45).clamp(380.0, 600.0);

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
          child: Column(
            children: [

              // 🎯 動態計算第 5 等分格的置中留白，讓「電網」最右側在寬窄螢幕皆精準切齊上方小鈴鐺
              LayoutBuilder(
                builder: (context, constraints) {
                  final double sysRightInset = MediaQuery.viewPaddingOf(context).right;
                  final double padRight = MediaQuery.paddingOf(context).right;
                  final double effectiveRight = sysRightInset > padRight ? sysRightInset : padRight;

                  double tabRightPadding = 0.0;
                  if (effectiveRight > 0) {
                    // 上方小鈴鐺距離安全區右緣約 18px（想再往右微調可改 15.0，往左微調可改 21.0）
                    const double bellRightMargin = 18.0;
                    // 「電網」兩字 (13px 粗體) 半寬約 13px，反推抵銷 TabBar 第 5 格右側的置中留白
                    const double lastTabHalfTextWidth = 13.0;
                    final double rawRightPad =
                        (effectiveRight + bellRightMargin + lastTabHalfTextWidth - 0.1 * constraints.maxWidth) / 0.9;
                    tabRightPadding = rawRightPad.clamp(0.0, constraints.maxWidth * 0.45);
                  }

                  return Container(
                    width: double.infinity,
                    color: const Color(0xFF0A0E14).withValues(alpha: 0.85),
                    padding: EdgeInsets.only(right: tabRightPadding),
                    child: TabBar(
                      controller: _tabController,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4.0),
                      indicatorColor: _kAccentTeal,
                      indicatorWeight: 2.5,
                      dividerColor: Colors.transparent,
                      labelColor: _kAccentTeal,
                      unselectedLabelColor: Colors.white60,
                      labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                      tabs: const [
                        Tab(text: '總覽'),
                        Tab(text: '住宅'),
                        Tab(text: '太陽能'),
                        Tab(text: '電池'),
                        Tab(text: '電網'),
                      ],
                    ),
                  );
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: _darkCardDecoration(radius: 30),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: _goPrevDay,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                          child: Icon(
                            Icons.chevron_left_rounded,
                            size: 24,
                            color: isPrevDisabled ? Colors.white24 : _kAccentTeal,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _selectDate(context),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.calendar_today_rounded, size: 13, color: _kAccentTeal),
                              const SizedBox(width: 6),
                              Text(
                                dateStr,
                                style: const TextStyle(fontSize: 15, color: Colors.white, fontWeight: FontWeight.bold, letterSpacing: 0.4),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: _goNextDay,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                          child: Icon(
                            Icons.chevron_right_rounded,
                            size: 24,
                            color: isNextDisabled ? Colors.white24 : _kAccentTeal,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: _isLoadingData
                    ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
                    : TabBarView(
                        physics: const NeverScrollableScrollPhysics(),
                        controller: _tabController,
                        children: [
                          _buildOverviewTab(dynamicChartHeight),
                          _buildHomeTab(dynamicChartHeight),
                          _buildSolarTab(dynamicChartHeight),
                          _buildBatteryTab(dynamicChartHeight),
                          _buildGridTab(dynamicChartHeight),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOverviewTab(double chartHeight) {
    final double pvWatts = (_tryDouble(_realtimeLatestInvPs?['solar1_input_power']) ?? 0.0) +
        (_tryDouble(_realtimeLatestInvPs?['solar2_input_power']) ?? 0.0);
    final String pvStr = _realtimeLatestInvPs != null ? _formatPower(pvWatts) : '--';
    final String loadPercentage = _realtimeLatestInvPs?['ac_out_power_percentage'] != null
        ? '${_realtimeLatestInvPs!['ac_out_power_percentage']} %'
        : '--';

    final double? valLoad = _tryDouble(_dailyEnergyStats?['today_load_kwh']);
    final double? valGrid = _tryDouble(_dailyEnergyStats?['today_grid_kwh']);

    final String todayLoadStr = valLoad != null ? '${valLoad.toStringAsFixed(2)} kWh' : '--';
    final String todayGridStr = valGrid != null ? '${valGrid.toStringAsFixed(2)} kWh' : '--';

    final double loadKwh = valLoad ?? 0.0;
    final double gridKwh = valGrid ?? 0.0;
    final double selfConsumptionRatio =
        loadKwh > 0 ? ((1 - (gridKwh / loadKwh)) * 100).clamp(0.0, 100.0) : 0.0;

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 14.0),
      child: Column(
        children: [
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: _darkCardDecoration(radius: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('自我供電', style: TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(
                      '${selfConsumptionRatio.toStringAsFixed(1)} %',
                      style: const TextStyle(color: _kAccentTeal, fontSize: 25, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 3),
                    const Text('計算公式: [1-(電網/負載)] *100%', style: TextStyle(color: Colors.white38, fontSize: 9)),
                  ],
                ),
                SizedBox(
                  width: 60,
                  height: 60,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CircularProgressIndicator(
                        value: selfConsumptionRatio / 100,
                        strokeWidth: 7.5,
                        strokeCap: StrokeCap.round,
                        backgroundColor: Colors.white.withValues(alpha: 0.10),
                        valueColor: const AlwaysStoppedAnimation<Color>(_kAccentGreen),
                      ),
                      Center(
                        child: Icon(Icons.bolt_rounded, color: _kAccentGreen.withValues(alpha: 0.85), size: 26),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _buildMetricPairRow('今日購電量(電網)', todayGridStr, '今日用電量(負載)', todayLoadStr),
          const SizedBox(height: 10),
          _buildMetricPairRow(
            '太陽能功率',
            pvStr,
            '負載量',
            loadPercentage,
            val1Color: _kAccentAmber,
            val2Color: _kAccentTeal,
          ),
          const SizedBox(height: 16),
          _buildInteractiveChartContainer(
            'overview',
            const [
              LegendEntry(Color(0xFF60A5FA), '負載 (W)'),
              LegendEntry(Color(0xFFFBBF24), '太陽能 (W)'),
              LegendEntry(Color(0xFFF87171), '電網 (W)'),
              LegendEntry(Color(0xFF34D399), '電池 (W)'),
              LegendEntry(Color(0xFF94A3B8), '內部溫度 (°C)'),
            ],
            chartHeight: chartHeight,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildHomeTab(double chartHeight) {
    final String acOutVR = _realtimeLatestTest?['ac_out_v_r'] != null ? '${_realtimeLatestTest!['ac_out_v_r']} V' : '--';
    final String acOutVS = _realtimeLatestTest?['ac_out_v_s'] != null ? '${_realtimeLatestTest!['ac_out_v_s']} V' : '--';
    final String acOutFreq = _realtimeLatestTest?['ac_out_freq'] != null ? '${_realtimeLatestTest!['ac_out_freq']} Hz' : '--';
    final String acOutWStr = _formatPower(_tryDouble(_realtimeLatestInvPs?['ac_out_total_active_power']));

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 14.0),
      child: Column(
        children: [
          _buildMetricPairRow('L1輸出電壓', acOutVR, 'L2輸出電壓', acOutVS),
          const SizedBox(height: 10),
          _buildMetricPairRow('輸出頻率', acOutFreq, '輸出功率', acOutWStr, val2Color: const Color(0xFF60A5FA)),
          const SizedBox(height: 16),
          _buildInteractiveChartContainer(
            'home',
            const [
              LegendEntry(Color(0xFFD6B899), 'L1輸出電壓 (V)'),
              LegendEntry(Color(0xFFF3E5AB), 'L2輸出電壓 (V)'),
              LegendEntry(Color(0xFF60A5FA), '輸出功率 (W)'),
            ],
            chartHeight: chartHeight,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildSolarTab(double chartHeight) {
    final String pv1W = _realtimeLatestInvPs?['solar1_input_power'] != null ? '${_realtimeLatestInvPs!['solar1_input_power']} W' : '--';
    final String pv2W = _realtimeLatestInvPs?['solar2_input_power'] != null ? '${_realtimeLatestInvPs!['solar2_input_power']} W' : '--';

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 14.0),
      child: Column(
        children: [
          _buildMetricPairRow(
            'MPPT 1發電功率',
            pv1W,
            'MPPT 2發電功率',
            pv2W,
            val1Color: const Color(0xFFFB923C),
            val2Color: const Color(0xFF60A5FA),
          ),
          const SizedBox(height: 10),
          _buildMetricPairRow(
            '本月總收益',
            'NT\$ ${_monthlySavings.toStringAsFixed(1)}',
            '本年總收益',
            'NT\$ ${_yearlySavings.toStringAsFixed(1)}',
            val1Color: _kAccentTeal,
            val2Color: _kAccentGreen,
          ),
          const SizedBox(height: 16),
          _buildSavingsChartContainer(chartHeight),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildSavingsChartContainer(double chartHeight) {
    double maxS = 10.0;
    double dailyTotal = 0.0;

    for (final d in _dailySavingsData) {
      final double s = (d['saved'] as num).toDouble();
      if (s > maxS) maxS = s;
      dailyTotal += s;
    }
    maxS = (maxS * 1.2).ceilToDouble();

    return Container(
      width: double.infinity,
      height: chartHeight,
      padding: const EdgeInsets.all(16),
      decoration: _darkCardDecoration(radius: 16),
      child: Column(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '本日發電總收益：NT\$ ${dailyTotal.toStringAsFixed(1)}',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: _kAccentTeal),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _isLoadingSavings
                ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
                : _dailySavingsData.isEmpty
                    ? const Center(child: Text('此日期尚無收益數據', style: TextStyle(color: Colors.white38, fontSize: 13)))
                    : GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanDown: (d) => _touchPosNotifier.value = d.localPosition,
                        onPanUpdate: (d) => _touchPosNotifier.value = d.localPosition,
                        onPanEnd: (_) => _touchPosNotifier.value = null,
                        onPanCancel: () => _touchPosNotifier.value = null,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: CustomPaint(
                                size: Size.infinite,
                                painter: SavingsBarChartPainter(
                                  savingsData: _dailySavingsData,
                                  maxSavings: maxS,
                                  isDarkTheme: true,
                                  drawTouchOverlay: false,
                                ),
                              ),
                            ),
                            RepaintBoundary(
                              child: CustomPaint(
                                size: Size.infinite,
                                painter: SavingsBarTooltipPainter(
                                  savingsData: _dailySavingsData,
                                  touchListenable: _touchPosNotifier,
                                  isDarkTheme: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildLegendItem(const Color(0xFFF87171), '尖峰'),
              const SizedBox(width: 14),
              _buildLegendItem(const Color(0xFFFBBF24), '半尖峰'),
              const SizedBox(width: 14),
              _buildLegendItem(_kAccentTeal, '離峰'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLegendItem(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2.5)),
        ),
        const SizedBox(width: 5),
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70, fontWeight: FontWeight.bold)),
      ],
    );
  }

  Widget _buildBatteryTab(double chartHeight) {
    final String batCap = _realtimeLatestTest?['battery_capacity'] != null ? '${_realtimeLatestTest!['battery_capacity']} %' : '--';
    final String batV = _realtimeLatestTest?['battery_voltage'] != null ? '${_realtimeLatestTest!['battery_voltage']} V' : '--';
    final String batI = _realtimeLatestTest?['battery_current'] != null ? '${_realtimeLatestTest!['battery_current']} A' : '--';

    final double? chargeKwh = _tryDouble(_dailyEnergyStats?['today_charge_kwh']);
    final double? dischargeKwh = _tryDouble(_dailyEnergyStats?['today_discharge_kwh']);
    final String chargeStr = chargeKwh != null ? '${chargeKwh.toStringAsFixed(2)} kWh' : '--';
    final String dischargeStr = dischargeKwh != null ? '${dischargeKwh.toStringAsFixed(2)} kWh' : '--';

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 14.0),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _buildDarkMetricCard(
                  '電池容量',
                  batCap,
                  valueColor: _kAccentTeal,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildDarkMetricCard(
                  '電池電壓',
                  batV,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildDarkMetricCard(
                  '電池電流',
                  batI,
                  valueColor: const Color(0xFFA78BFA),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildMetricPairRow('今日充電量', chargeStr, '今日放電量', dischargeStr, val1Color: _kAccentGreen, val2Color: _kAccentAmber),
          const SizedBox(height: 16),
          _buildInteractiveChartContainer(
            'battery',
            const [
              LegendEntry(_kAccentTeal, '電池容量 (%)'),
              LegendEntry(Color(0xFFA78BFA), '電池電流 (A)'),
            ],
            chartHeight: chartHeight,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildGridTab(double chartHeight) {
    final String acInVR = _realtimeLatestTest?['ac_in_v_r'] != null ? '${_realtimeLatestTest!['ac_in_v_r']} V' : '--';
    final String acInVS = _realtimeLatestTest?['ac_in_v_s'] != null ? '${_realtimeLatestTest!['ac_in_v_s']} V' : '--';
    final String acInFreq = _realtimeLatestTest?['ac_in_freq'] != null ? '${_realtimeLatestTest!['ac_in_freq']} Hz' : '--';
    final String acInWStr = _formatPower(_tryDouble(_realtimeLatestInvPs?['ac_in_total_active_power']));

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 14.0),
      child: Column(
        children: [
          _buildMetricPairRow('L1輸入電壓', acInVR, 'L2輸入電壓', acInVS),
          const SizedBox(height: 10),
          _buildMetricPairRow('市電頻率', acInFreq, '輸入功率', acInWStr, val2Color: const Color(0xFFF87171)),
          const SizedBox(height: 16),
          _buildInteractiveChartContainer(
            'grid',
            const [
              LegendEntry(Color(0xFF94A3B8), 'L1輸入電壓 (V)'),
              LegendEntry(Color(0xFFE2E8F0), 'L2輸入電壓 (V)'),
              LegendEntry(Color(0xFFF87171), '輸入功率 (W)'),
            ],
            chartHeight: chartHeight,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildInteractiveChartContainer(
    String mode,
    List<LegendEntry> legends, {
    double? maxY,
    required double chartHeight,
  }) {
    return Container(
      width: double.infinity,
      height: chartHeight,
      padding: const EdgeInsets.only(top: 16, bottom: 16, left: 4, right: 4),
      decoration: _darkCardDecoration(radius: 16),
      child: Column(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanDown: (d) => _touchPosNotifier.value = d.localPosition,
              onPanUpdate: (d) => _touchPosNotifier.value = d.localPosition,
              onPanEnd: (_) => _touchPosNotifier.value = null,
              onPanCancel: () => _touchPosNotifier.value = null,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: DualAxisPowerChartPainter(
                        historyTest: _historyTelemetryList,
                        historyInvPs: _historyInvPsList,
                        chartMode: mode,
                        maxY: maxY,
                        tariffMode: _tariffMode,
                        selectedDate: selectedDate,
                        isDarkTheme: true,
                        drawTouchOverlay: false,
                      ),
                    ),
                  ),
                  RepaintBoundary(
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: DualAxisPowerTooltipPainter(
                        historyTest: _historyTelemetryList,
                        historyInvPs: _historyInvPsList,
                        chartMode: mode,
                        touchListenable: _touchPosNotifier,
                        maxY: maxY,
                        isDarkTheme: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6.0,
            runSpacing: 8.0,
            children: legends
                .map(
                  (item) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6.0),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(width: 8, height: 8, decoration: BoxDecoration(color: item.key, shape: BoxShape.circle)),
                        const SizedBox(width: 6),
                        Text(item.value, style: const TextStyle(fontSize: 11, color: Colors.white70, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }
}