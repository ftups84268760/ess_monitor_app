import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef JsonMap = Map<String, dynamic>;
typedef JsonMapList = List<JsonMap>;
typedef ConnectivityList = List<ConnectivityResult>;

// ==========================================
// 🎨 共用 Tesla 曜石黑高質感色票與裝飾工具
// ==========================================
const Color _kBgTop = Color(0xFF0A0E14);
const Color _kBgBottom = Color(0xFF030406);
const Color _kAppBarBg = Color(0xFF0A0E14);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kAccentTeal = Color(0xFF2DD4BF);
const Color _kAccentGreen = Color(0xFF4ADE80);
const Color _kAccentRed = Color(0xFFF87171);
const double _kCardOpacity = 0.75;
const double _kCardBorderOpacity = 0.14;

String _twoDigits(int n) => n.toString().padLeft(2, '0');
DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

String _formatFullDateTime(String? rawTime) {
  if (rawTime == null || rawTime.isEmpty) return '--/--/-- --:--:--';
  try {
    final DateTime dt = DateTime.parse(rawTime);
    return '${dt.year}/${_twoDigits(dt.month)}/${_twoDigits(dt.day)} '
        '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}:${_twoDigits(dt.second)}';
  } catch (_) {
    return rawTime.length >= 19 ? rawTime.replaceAll('T', ' ').substring(0, 19) : rawTime;
  }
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

Future<DateTime?> _showDarkDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
}) {
  return showDatePicker(
    context: context,
    initialDate: initialDate,
    firstDate: firstDate,
    lastDate: lastDate,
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
}

void _showFloatingNotice(BuildContext context, String message, {bool isError = false}) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: isError ? Colors.redAccent.shade700 : const Color(0xFF1E293B),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 1200),
      ),
    );
}

// ==========================================
// 📋 1. 即時數據明細頁面 (RawDataScreen)
// ==========================================
class RawDataScreen extends StatefulWidget {
  final String deviceDbId;
  final String inverterSn;
  const RawDataScreen({super.key, required this.deviceDbId, required this.inverterSn});

  @override
  State<RawDataScreen> createState() => _RawDataScreenState();
}

class _RawDataScreenState extends State<RawDataScreen> with WidgetsBindingObserver {
  bool _isLoading = true;
  JsonMap? _telemetryData;
  JsonMap? _invPsData;

  Timer? _liveTimer;
  RealtimeChannel? _testChannel;
  RealtimeChannel? _psChannel;
  StreamSubscription<ConnectivityList>? _connectivitySubscription;
  bool _isOnline = true;
  bool _isFetching = false;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _fetchLatestTelemetry();
    _setupRealtimeSubscription();
    _startTimer();

    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((ConnectivityList result) {
      final bool hasNetwork = !result.contains(ConnectivityResult.none);
      if (!hasNetwork && _isOnline) {
        _isOnline = false;
        _liveTimer?.cancel();
      } else if (hasNetwork && !_isOnline) {
        _isOnline = true;
        _fetchLatestTelemetry(isSilent: true);
        _setupRealtimeSubscription();
        _startTimer();
      }
    });
  }

  void _unsubscribeRealtime() {
    _testChannel?.unsubscribe();
    _psChannel?.unsubscribe();
    _testChannel = null;
    _psChannel = null;
  }

  // 🎯 即時監聽設備新上傳的明細資料，與「總覽」及「歷史數據」保持秒級同步
  void _setupRealtimeSubscription() {
    final String sn = widget.inverterSn;
    if (sn.isEmpty) return;

    _unsubscribeRealtime();

    _testChannel = _supabase.channel('raw_test_$sn')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'telemetry_test',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'device_id', value: sn),
        callback: (payload) {
          if (mounted) {
            setState(() => _telemetryData = JsonMap.from(payload.newRecord));
          }
        },
      ).subscribe();

    _psChannel = _supabase.channel('raw_ps_$sn')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'telemetry_inv_ps',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'device_id', value: sn),
        callback: (payload) {
          if (mounted) {
            setState(() => _invPsData = JsonMap.from(payload.newRecord));
          }
        },
      ).subscribe();
  }

  void _startTimer() {
    _liveTimer?.cancel();
    _liveTimer = Timer.periodic(const Duration(seconds: 300), (_) => _fetchLatestTelemetry(isSilent: true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        _fetchLatestTelemetry(isSilent: true);
        _setupRealtimeSubscription();
        _startTimer();
      });
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _liveTimer?.cancel();
      _unsubscribeRealtime();
    }
  }

  @override
  void didUpdateWidget(covariant RawDataScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.inverterSn != widget.inverterSn) {
      _fetchLatestTelemetry();
      _setupRealtimeSubscription();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySubscription?.cancel();
    _unsubscribeRealtime();
    _liveTimer?.cancel();
    super.dispose();
  }

  Future<void> _fetchLatestTelemetry({bool isSilent = false}) async {
    if (_isFetching) return;
    _isFetching = true;

    if (!isSilent && mounted) setState(() => _isLoading = true);

    try {
      final String sn = widget.inverterSn;
      if (sn.isEmpty) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final results = await Future.wait<dynamic>([
        _supabase
            .from('telemetry_test')
            .select('created_at, pv1_voltage, pv1_current, pv2_voltage, pv2_current, ac_in_v_r, ac_in_v_s, ac_in_freq, battery_capacity, battery_voltage, battery_current, ac_out_v_r, ac_out_v_s, ac_out_freq, inner_temp, comp_max_temp')
            .eq('device_id', sn)
            .order('created_at', ascending: false)
            .limit(1),
        _supabase
            .from('telemetry_inv_ps')
            .select('created_at, ac_out_power_percentage')
            .eq('device_id', sn)
            .order('created_at', ascending: false)
            .limit(1),
      ]);

      final List testList = results[0] as List;
      final List invPsList = results[1] as List;

      if (mounted) {
        setState(() {
          _telemetryData = testList.isNotEmpty ? JsonMap.from(testList.first as Map) : null;
          _invPsData = invPsList.isNotEmpty ? JsonMap.from(invPsList.first as Map) : null;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('RawData Fetch Error: $e');
      if (mounted) setState(() => _isLoading = false);
    } finally {
      _isFetching = false;
    }
  }

  void _showHistoryDialog() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0E131B),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
      ),
      builder: (_) => HistoryDataModal(deviceDbId: widget.deviceDbId, inverterSn: widget.inverterSn),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double v1 = double.tryParse((_telemetryData?['pv1_voltage'] ?? 0).toString()) ?? 0.0;
    final double i1 = double.tryParse((_telemetryData?['pv1_current'] ?? 0).toString()) ?? 0.0;
    final double v2 = double.tryParse((_telemetryData?['pv2_voltage'] ?? 0).toString()) ?? 0.0;
    final double i2 = double.tryParse((_telemetryData?['pv2_current'] ?? 0).toString()) ?? 0.0;
    final double totalPvWatts = (v1 * i1) + (v2 * i2);

    final String? latestRawTime =
        (_telemetryData?['created_at'] ?? _invPsData?['created_at'])?.toString();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.light,
          title: const Text('數據明細', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          backgroundColor: _kAppBarBg.withValues(alpha: 0.92),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          automaticallyImplyLeading: false,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12.0),
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  backgroundColor: _kAccentTeal.withValues(alpha: 0.14),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(color: _kAccentTeal.withValues(alpha: 0.35)),
                  ),
                ),
                onPressed: _showHistoryDialog,
                icon: const Icon(Icons.history_rounded, size: 16, color: _kAccentTeal),
                label: const Text('歷史數據', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold, fontSize: 12)),
              ),
            ),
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
          child: _isLoading
              ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
              : RefreshIndicator(
                  onRefresh: () => _fetchLatestTelemetry(),
                  color: _kAccentTeal,
                  backgroundColor: const Color(0xFF1E2631),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 12),
                        child: Row(
                          children: [
                            const Icon(Icons.sync_rounded, size: 14, color: _kAccentTeal),
                            const SizedBox(width: 6),
                            Text(
                              '最後更新：${_formatFullDateTime(latestRawTime)}',
                              style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                      _buildExpandableCategory(
                        title: '電網 (Grid)',
                        icon: Icons.electrical_services_rounded,
                        color: const Color(0xFF38BDF8),
                        items: [
                          _buildDataRow('L1 市電電壓', '${_telemetryData?['ac_in_v_r'] ?? '--'} V'),
                          _buildDataRow('L2 市電電壓', '${_telemetryData?['ac_in_v_s'] ?? '--'} V'),
                          _buildDataRow('市電頻率', '${_telemetryData?['ac_in_freq'] ?? '--'} Hz'),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _buildExpandableCategory(
                        title: '電池 (Battery)',
                        icon: Icons.battery_charging_full_rounded,
                        color: _kAccentGreen,
                        items: [
                          _buildDataRow('電池容量 (SOC)', '${_telemetryData?['battery_capacity'] ?? '--'} %', valueColor: _kAccentTeal),
                          _buildDataRow('電池電壓', '${_telemetryData?['battery_voltage'] ?? '--'} V'),
                          _buildDataRow('充/放電電流', '${_telemetryData?['battery_current'] ?? '--'} A'),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _buildExpandableCategory(
                        title: '太陽能 (Solar PV)',
                        icon: Icons.wb_sunny_rounded,
                        color: const Color(0xFFFBBF24),
                        items: [
                          _buildDataRow('Solar 1 電壓', '${_telemetryData?['pv1_voltage'] ?? '--'} V'),
                          _buildDataRow('Solar 1 電流', '${_telemetryData?['pv1_current'] ?? '--'} A'),
                          _buildDataRow('Solar 2 電壓', '${_telemetryData?['pv2_voltage'] ?? '--'} V'),
                          _buildDataRow('Solar 2 電流', '${_telemetryData?['pv2_current'] ?? '--'} A'),
                          _buildDataRow(
                            '太陽能總功率',
                            _telemetryData != null ? '${totalPvWatts.toStringAsFixed(1)} W' : '-- W',
                            valueColor: const Color(0xFFFBBF24),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _buildExpandableCategory(
                        title: '負載 (Load)',
                        icon: Icons.home_max_rounded,
                        color: const Color(0xFF60A5FA),
                        items: [
                          _buildDataRow('L1 輸出電壓', '${_telemetryData?['ac_out_v_r'] ?? '--'} V'),
                          _buildDataRow('L2 輸出電壓', '${_telemetryData?['ac_out_v_s'] ?? '--'} V'),
                          _buildDataRow('頻率', '${_telemetryData?['ac_out_freq'] ?? '--'} Hz'),
                          _buildDataRow('負載量', '${_invPsData?['ac_out_power_percentage'] ?? '--'} %', valueColor: const Color(0xFF60A5FA)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _buildExpandableCategory(
                        title: '其他',
                        icon: Icons.thermostat_rounded,
                        color: const Color(0xFFA78BFA),
                        items: [
                          _buildDataRow('機身內部溫度', '${_telemetryData?['inner_temp'] ?? '--'} ℃'),
                          _buildDataRow('最高組件溫度', '${_telemetryData?['comp_max_temp'] ?? '--'} ℃'),
                        ],
                      ),
                      const SizedBox(height: 40),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildExpandableCategory({
    required String title,
    required IconData icon,
    required Color color,
    required List<Widget> items,
  }) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: _obsidianCardDecoration(radius: 16),
      child: Material(
        type: MaterialType.transparency,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            initiallyExpanded: true,
            iconColor: _kAccentTeal,
            collapsedIconColor: Colors.white54,
            leading: CircleAvatar(
              radius: 16,
              backgroundColor: color.withValues(alpha: 0.16),
              child: Icon(icon, color: color, size: 18),
            ),
            title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.white)),
            children: [
              Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
              Container(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.25),
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Column(children: items),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDataRow(String label, String value, {Color valueColor = Colors.white}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w500)),
          Text(value, style: TextStyle(color: valueColor, fontSize: 13, fontWeight: FontWeight.bold, letterSpacing: 0.2)),
        ],
      ),
    );
  }
}

// ==========================================
// 🕒 2. 歷史數據查詢彈窗 (HistoryDataModal)
// ==========================================
class HistoryDataModal extends StatefulWidget {
  final String deviceDbId;
  final String inverterSn;
  const HistoryDataModal({super.key, required this.deviceDbId, required this.inverterSn});

  @override
  State<HistoryDataModal> createState() => _HistoryDataModalState();
}

class _HistoryDataModalState extends State<HistoryDataModal> {
  DateTime _selectedDate = DateTime.now();
  DateTime? _earliestDataDate;

  int _startHour = 0;
  int _endHour = 24;

  bool _isLoadingList = true;
  JsonMapList _historyLogs = [];
  JsonMapList _historyInvPsLogs = [];
  JsonMap? _selectedLog;
  JsonMap? _selectedInvPsLog;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _fetchHistoryLogs();
  }

  JsonMap? _findMatchingInvPsLog(JsonMap? targetLog) {
    if (targetLog == null || _historyInvPsLogs.isEmpty) return null;
    final DateTime? targetDt = DateTime.tryParse(targetLog['created_at']?.toString() ?? '');
    if (targetDt == null) return _historyInvPsLogs.first;

    JsonMap? bestMatch;
    int minDiffSec = 90;
    for (final item in _historyInvPsLogs) {
      final DateTime? dt = DateTime.tryParse(item['created_at']?.toString() ?? '');
      if (dt == null) continue;
      final int diff = dt.difference(targetDt).inSeconds.abs();
      if (diff <= minDiffSec) {
        minDiffSec = diff;
        bestMatch = item;
        if (diff <= 2) break;
      }
    }
    return bestMatch;
  }

  Future<void> _fetchHistoryLogs() async {
    setState(() => _isLoadingList = true);

    try {
      final String sn = widget.inverterSn;
      if (sn.isEmpty) {
        if (mounted) setState(() => _isLoadingList = false);
        return;
      }

      final String dateFormatted = '${_selectedDate.year}-${_twoDigits(_selectedDate.month)}-${_twoDigits(_selectedDate.day)}';
      final String timeStartStr = '${_twoDigits(_startHour)}:00:00.000';
      final String timeEndStr = _endHour == 0
          ? '00:00:00.000'
          : (_endHour == 24 ? '23:59:59.999' : '${_twoDigits(_endHour - 1)}:59:59.999');

      final String dayStart = '${dateFormatted}T$timeStartStr';
      final String dayEnd = '${dateFormatted}T$timeEndStr';
      final bool needEarliest = _earliestDataDate == null;

      final results = await Future.wait<dynamic>([
        _supabase
            .from('telemetry_test')
            .select('created_at, pv1_voltage, pv1_current, pv2_voltage, pv2_current, ac_in_v_r, ac_in_v_s, ac_in_freq, battery_capacity, battery_voltage, battery_current, ac_out_v_r, ac_out_v_s, ac_out_freq, inner_temp, comp_max_temp')
            .eq('device_id', sn)
            .gte('created_at', dayStart)
            .lte('created_at', dayEnd)
            .order('created_at', ascending: false)
            .limit(1500),
        _supabase
            .from('telemetry_inv_ps')
            .select('created_at, ac_out_power_percentage')
            .eq('device_id', sn)
            .gte('created_at', dayStart)
            .lte('created_at', dayEnd)
            .order('created_at', ascending: false)
            .limit(1500),
        if (needEarliest)
          _supabase
              .from('telemetry_test')
              .select('created_at')
              .eq('device_id', sn)
              .order('created_at', ascending: true)
              .limit(1),
      ]);

      if (needEarliest && results.length > 2) {
        final List earliestRes = results[2] as List;
        if (earliestRes.isNotEmpty) {
          final String rawTime = earliestRes.first['created_at'].toString();
          if (rawTime.length >= 19) {
            _earliestDataDate = DateTime.tryParse(rawTime.substring(0, 19));
          }
        }
      }

      final List response = results[0] as List;
      final List invPsResponse = results[1] as List;

      if (mounted) {
        setState(() {
          _historyLogs = response.map((item) => JsonMap.from(item as Map)).toList();
          _historyInvPsLogs = invPsResponse.map((item) => JsonMap.from(item as Map)).toList();
          _selectedLog = _historyLogs.isNotEmpty ? _historyLogs.first : null;
          _selectedInvPsLog = _findMatchingInvPsLog(_selectedLog);
          _isLoadingList = false;
        });
      }
    } catch (e) {
      debugPrint('History Logs Fetch Error: $e');
      if (mounted) setState(() => _isLoadingList = false);
    }
  }

  String _formatTimeOnly(String? rawTime) {
    if (rawTime == null || rawTime.isEmpty) return '--:--:--';
    try {
      final DateTime dt = DateTime.parse(rawTime);
      return '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}:${_twoDigits(dt.second)}';
    } catch (_) {
      return rawTime.length >= 19 ? rawTime.substring(11, 19) : '--:--:--';
    }
  }

  void _resetTimeRange() {
    _startHour = 0;
    _endHour = 24;
  }

  Future<void> _selectDate(BuildContext context) async {
    final DateTime? picked = await _showDarkDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: _earliestDataDate ?? DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null && !_dateOnly(picked).isAtSameMomentAs(_dateOnly(_selectedDate))) {
      setState(() {
        _selectedDate = picked;
        _resetTimeRange();
      });
      _fetchHistoryLogs();
    }
  }

  void _goPrevDay() {
    final DateTime prevDate = _selectedDate.subtract(const Duration(days: 1));
    if (_earliestDataDate != null && _dateOnly(prevDate).isBefore(_dateOnly(_earliestDataDate!))) {
      _showFloatingNotice(context, '該日期無歷史資料');
      return;
    }
    setState(() {
      _selectedDate = prevDate;
      _resetTimeRange();
    });
    _fetchHistoryLogs();
  }

  void _goNextDay() {
    final DateTime nextDate = _selectedDate.add(const Duration(days: 1));
    if (_dateOnly(nextDate).isAfter(_dateOnly(DateTime.now()))) {
      _showFloatingNotice(context, '無法選擇未來的日期時間');
      return;
    }
    setState(() {
      _selectedDate = nextDate;
      _resetTimeRange();
    });
    _fetchHistoryLogs();
  }

  Widget _buildHourDropdown(bool isStart) {
    final int currentValue = isStart ? _startHour : _endHour;
    final int itemCount = isStart ? 24 : 25;

    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: _kDarkCardBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: currentValue,
          dropdownColor: const Color(0xFF1E2631),
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: _kAccentTeal),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: _kAccentTeal),
          items: List.generate(itemCount, (index) {
            return DropdownMenuItem<int>(
              value: index,
              child: Text('${_twoDigits(index)}:00'),
            );
          }),
          onChanged: (int? newValue) {
            if (newValue == null) return;
            setState(() {
              if (isStart) {
                _startHour = newValue;
                if (_startHour > _endHour) _endHour = _startHour;
              } else {
                _endHour = newValue;
                if (_endHour < _startHour) _startHour = _endHour;
              }
            });
            _fetchHistoryLogs();
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String dateStr = '${_selectedDate.year}-${_twoDigits(_selectedDate.month)}-${_twoDigits(_selectedDate.day)}';
    final DateTime curDayOnly = _dateOnly(_selectedDate);

    final bool isPrevDisabled = _earliestDataDate != null &&
        curDayOnly.subtract(const Duration(days: 1)).isBefore(_dateOnly(_earliestDataDate!));
    final bool isNextDisabled =
        curDayOnly.add(const Duration(days: 1)).isAfter(_dateOnly(DateTime.now()));

    return Container(
      height: MediaQuery.sizeOf(context).height * 0.85,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF121822), _kBgBottom],
        ),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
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
              const Text('歷史數據列表', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 20, color: Colors.white60),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: _obsidianCardDecoration(radius: 30),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: _goPrevDay,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Icon(Icons.chevron_left_rounded, size: 24, color: isPrevDisabled ? Colors.white24 : _kAccentTeal),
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
                        Text(dateStr, style: const TextStyle(fontSize: 15, color: Colors.white, fontWeight: FontWeight.bold)),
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
                    child: Icon(Icons.chevron_right_rounded, size: 24, color: isNextDisabled ? Colors.white24 : _kAccentTeal),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.access_time_rounded, size: 16, color: Colors.white60),
              const SizedBox(width: 8),
              _buildHourDropdown(true),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12.0),
                child: Text('至', style: TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.bold)),
              ),
              _buildHourDropdown(false),
            ],
          ),
          const SizedBox(height: 14),
          _isLoadingList
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: CircularProgressIndicator(color: _kAccentTeal),
                  ),
                )
              : _historyLogs.isEmpty
                  ? Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: _obsidianCardDecoration(radius: 12),
                      child: const Text(
                        '該時段區間尚無歷史資料。',
                        style: TextStyle(color: Colors.white54, fontSize: 12),
                        textAlign: TextAlign.center,
                      ),
                    )
                  : SizedBox(
                      height: 38,
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        itemCount: _historyLogs.length,
                        itemBuilder: (context, index) {
                          final log = _historyLogs[index];
                          final bool isSelected = identical(_selectedLog, log);
                          final String timeStr = _formatTimeOnly(log['created_at']?.toString());

                          return Padding(
                            padding: const EdgeInsets.only(right: 8.0),
                            child: ChoiceChip(
                              label: Text(
                                timeStr,
                                style: TextStyle(
                                  color: isSelected ? Colors.black : Colors.white70,
                                  fontSize: 11,
                                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                                ),
                              ),
                              selected: isSelected,
                              selectedColor: _kAccentTeal,
                              backgroundColor: _kDarkCardBg,
                              showCheckmark: false,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20),
                                side: BorderSide(
                                  color: isSelected ? _kAccentTeal : Colors.white.withValues(alpha: 0.14),
                                ),
                              ),
                              onSelected: (_) {
                                setState(() {
                                  _selectedLog = log;
                                  _selectedInvPsLog = _findMatchingInvPsLog(log);
                                });
                              },
                            ),
                          );
                        },
                      ),
                    ),
          const SizedBox(height: 14),
          Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
          const SizedBox(height: 12),
          Expanded(
            child: _selectedLog == null
                ? const Center(child: Text('請點選上方時間點檢視數據', style: TextStyle(color: Colors.white38)))
                : ListView(
                    children: [
                      Text(
                        '🕒 紀錄時間：${_formatFullDateTime(_selectedLog!['created_at']?.toString())}',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: _kAccentTeal),
                      ),
                      const SizedBox(height: 12),
                      _buildHistoryCategoryCard('⚡ 電網 (Grid)', [
                        _buildMetricItem('L1 市電電壓', '${_selectedLog!['ac_in_v_r'] ?? '--'} V'),
                        _buildMetricItem('L2 市電電壓', '${_selectedLog!['ac_in_v_s'] ?? '--'} V'),
                        _buildMetricItem('市電頻率', '${_selectedLog!['ac_in_freq'] ?? '--'} Hz'),
                      ]),
                      const SizedBox(height: 12),
                      _buildHistoryCategoryCard('🔋 電池 (Battery)', [
                        _buildMetricItem('電池容量 (SOC)', '${_selectedLog!['battery_capacity'] ?? '--'} %', valueColor: _kAccentTeal),
                        _buildMetricItem('電池電壓', '${_selectedLog!['battery_voltage'] ?? '--'} V'),
                        _buildMetricItem('充/放電電流', '${_selectedLog!['battery_current'] ?? '--'} A'),
                      ]),
                      const SizedBox(height: 12),
                      _buildHistoryCategoryCard('☀️ 太陽能 (Solar PV)', [
                        _buildMetricItem('Solar 1 電壓', '${_selectedLog!['pv1_voltage'] ?? '--'} V'),
                        _buildMetricItem('Solar 1 電流', '${_selectedLog!['pv1_current'] ?? '--'} A'),
                        _buildMetricItem('Solar 2 電壓', '${_selectedLog!['pv2_voltage'] ?? '--'} V'),
                        _buildMetricItem('Solar 2 電流', '${_selectedLog!['pv2_current'] ?? '--'} A'),
                      ]),
                      const SizedBox(height: 12),
                      _buildHistoryCategoryCard('🏠 負載 (Load)', [
                        _buildMetricItem('L1 輸出電壓', '${_selectedLog!['ac_out_v_r'] ?? '--'} V'),
                        _buildMetricItem('L2 輸出電壓', '${_selectedLog!['ac_out_v_s'] ?? '--'} V'),
                        _buildMetricItem('頻率', '${_selectedLog!['ac_out_freq'] ?? '--'} Hz'),
                        _buildMetricItem('負載量', '${_selectedInvPsLog?['ac_out_power_percentage'] ?? '--'} %'),
                      ]),
                      const SizedBox(height: 12),
                      _buildHistoryCategoryCard('🌡️ 其他', [
                        _buildMetricItem('機身內部溫度', '${_selectedLog!['inner_temp'] ?? '--'} ℃'),
                        _buildMetricItem('最高組件溫度', '${_selectedLog!['comp_max_temp'] ?? '--'} ℃'),
                      ]),
                      const SizedBox(height: 20),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryCategoryCard(String title, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _obsidianCardDecoration(radius: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white)),
          const SizedBox(height: 10),
          Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
          const SizedBox(height: 6),
          Column(children: children),
        ],
      ),
    );
  }

  Widget _buildMetricItem(String label, String value, {Color valueColor = Colors.white}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.white60, fontSize: 12)),
          Text(value, style: TextStyle(color: valueColor, fontSize: 14, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}

// ==========================================
// 🚨 3. 系統告警與錯誤紀錄頁面 (AlarmListScreen)
// ==========================================
class AlarmListScreen extends StatefulWidget {
  final String deviceDbId;
  final String inverterSn;
  const AlarmListScreen({super.key, required this.deviceDbId, required this.inverterSn});

  @override
  State<AlarmListScreen> createState() => _AlarmListScreenState();
}

class _AlarmListScreenState extends State<AlarmListScreen> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static final RegExp _numericFaultCodeRegex = RegExp(r'^[0-9]+$');

  bool _isLoading = true;
  JsonMapList _alarmList = [];
  JsonMapList _faultList = [];
  String _filterMode = '全部';

  late final TabController _tabController;
  Timer? _alarmTimer;
  StreamSubscription<ConnectivityList>? _connectivitySubscription;
  RealtimeChannel? _alarmChannel;

  bool _isOnline = true;
  bool _isFetching = false;

  SupabaseClient get _supabase => Supabase.instance.client;
  int get _activeFaultCount => _faultList.where((f) => f['is_active'] == true).length;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    WidgetsBinding.instance.addObserver(this);

    _fetchAlarmsFromSupabase();
    _setupRealtimeSubscription();
    _startTimer();

    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((ConnectivityList result) {
      final bool hasNetwork = !result.contains(ConnectivityResult.none);
      if (!hasNetwork && _isOnline) {
        _isOnline = false;
        _alarmTimer?.cancel();
      } else if (hasNetwork && !_isOnline) {
        _isOnline = true;
        _fetchAlarmsFromSupabase(isSilent: true);
        _setupRealtimeSubscription();
        _startTimer();
      }
    });
  }

  void _unsubscribeAlarmChannel() {
    _alarmChannel?.unsubscribe();
    _alarmChannel = null;
  }

  void _setupRealtimeSubscription() {
    final String sn = widget.inverterSn;
    if (sn.isEmpty) return;

    _unsubscribeAlarmChannel();

    _alarmChannel = _supabase.channel('public:device_alarms:device_id=eq.$sn')
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'device_alarms',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'device_id', value: sn),
        callback: (_) {
          if (mounted) _fetchAlarmsFromSupabase(isSilent: true);
        },
      ).subscribe();
  }

  void _startTimer() {
    _alarmTimer?.cancel();
    _alarmTimer = Timer.periodic(const Duration(seconds: 300), (_) => _fetchAlarmsFromSupabase(isSilent: true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        _fetchAlarmsFromSupabase(isSilent: true);
        _setupRealtimeSubscription();
        _startTimer();
      });
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _alarmTimer?.cancel();
      _unsubscribeAlarmChannel();
    }
  }

  @override
  void didUpdateWidget(covariant AlarmListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.inverterSn != widget.inverterSn) {
      _fetchAlarmsFromSupabase();
      _setupRealtimeSubscription();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySubscription?.cancel();
    _unsubscribeAlarmChannel();
    _alarmTimer?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  JsonMapList _getFilteredList(JsonMapList sourceList) {
    if (_filterMode == '處理中') {
      return sourceList.where((alarm) => alarm['is_active'] == true).toList();
    } else if (_filterMode == '已解除') {
      return sourceList.where((alarm) => alarm['is_active'] == false).toList();
    }
    return sourceList;
  }

  String _formatAlarmDateTime(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    try {
      final DateTime dt = DateTime.parse(raw).toLocal();
      return '${dt.year}/${_twoDigits(dt.month)}/${_twoDigits(dt.day)} '
          '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}:${_twoDigits(dt.second)}';
    } catch (_) {
      return raw;
    }
  }

  Future<void> _fetchAlarmsFromSupabase({bool isSilent = false}) async {
    if (_isFetching) return;
    _isFetching = true;

    if (!isSilent && mounted) setState(() => _isLoading = true);

    try {
      final String sn = widget.inverterSn;
      if (sn.isEmpty) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final List alarmLogs = await _supabase
          .from('device_alarms')
          .select('alarm_code, alarm_message, is_active, created_at, resolved_at')
          .eq('device_id', sn)
          .order('created_at', ascending: false)
          .limit(100);

      final JsonMapList parsedAlarms = [];
      final JsonMapList parsedFaults = [];

      for (final log in alarmLogs) {
        final String code = (log['alarm_code'] ?? '').toString();
        final bool isFault = _numericFaultCodeRegex.hasMatch(code);
        final JsonMap item = {
          'time': _formatAlarmDateTime(log['created_at']?.toString()),
          'resolved_time': _formatAlarmDateTime(log['resolved_at']?.toString()),
          'status': log['alarm_message'] ?? '未知狀態',
          'is_active': log['is_active'] == true,
        };

        if (isFault) {
          parsedFaults.add(item);
        } else {
          parsedAlarms.add(item);
        }
      }

      if (mounted) {
        setState(() {
          _alarmList = parsedAlarms;
          _faultList = parsedFaults;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('取得告警清單失敗: $e');
      if (mounted && !isSilent) {
        _showFloatingNotice(context, '資料讀取失敗，請檢查網路狀態後再試。', isError: true);
        setState(() => _isLoading = false);
      }
    } finally {
      _isFetching = false;
    }
  }

  Widget _buildFilterChip(String label) {
    final bool isSelected = _filterMode == label;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4.0),
        child: ChoiceChip(
          label: SizedBox(
            width: double.infinity,
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isSelected ? Colors.black : Colors.white70,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                fontSize: 13,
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
            if (selected) setState(() => _filterMode = label);
          },
        ),
      ),
    );
  }

  Widget _buildEmptyState(IconData icon, Color iconColor, String message) {
    return ListView(
      children: [
        const SizedBox(height: 120),
        Center(
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: iconColor, size: 42),
              ),
              const SizedBox(height: 14),
              Text(message, style: const TextStyle(color: Colors.white60, fontSize: 13)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildListView(JsonMapList sourceList, String emptyMessage) {
    final JsonMapList filteredList = _getFilteredList(sourceList);

    return RefreshIndicator(
      onRefresh: () => _fetchAlarmsFromSupabase(),
      color: _kAccentTeal,
      backgroundColor: const Color(0xFF1E2631),
      child: sourceList.isEmpty
          ? _buildEmptyState(
              Icons.check_circle_outline_rounded,
              _kAccentGreen,
              '太棒了！儲能系統運轉順暢，無任何$emptyMessage紀錄。',
            )
          : filteredList.isEmpty
              ? _buildEmptyState(
                  Icons.inbox_rounded,
                  Colors.white38,
                  '目前沒有「$_filterMode」的$emptyMessage紀錄',
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: filteredList.length,
                  itemBuilder: (context, index) {
                    final item = filteredList[index];
                    final bool isActive = item['is_active'] == true;
                    final String resolvedTime = (item['resolved_time'] ?? '').toString();

                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: _obsidianCardDecoration(
                        radius: 16,
                        borderColor: isActive ? _kAccentRed.withValues(alpha: 0.45) : null,
                        glowColor: isActive ? Colors.redAccent.withValues(alpha: 0.14) : null,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16.0),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CircleAvatar(
                              radius: 18,
                              backgroundColor: isActive
                                  ? _kAccentRed.withValues(alpha: 0.16)
                                  : _kAccentGreen.withValues(alpha: 0.14),
                              child: Icon(
                                isActive ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
                                color: isActive ? _kAccentRed : _kAccentGreen,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    (item['status'] ?? '').toString(),
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                      color: isActive ? const Color(0xFFFCA5A5) : Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      const Icon(Icons.access_time_rounded, size: 12, color: Colors.white54),
                                      const SizedBox(width: 4),
                                      Text(
                                        '發生: ${item['time']}',
                                        style: const TextStyle(color: Colors.white70, fontSize: 11),
                                      ),
                                    ],
                                  ),
                                  if (!isActive && resolvedTime.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        const Icon(Icons.task_alt_rounded, size: 12, color: _kAccentTeal),
                                        const SizedBox(width: 4),
                                        Text(
                                          '解除: $resolvedTime',
                                          style: const TextStyle(color: _kAccentTeal, fontSize: 11, fontWeight: FontWeight.w600),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: isActive
                                    ? Colors.redAccent.withValues(alpha: 0.22)
                                    : Colors.white.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: isActive
                                      ? _kAccentRed.withValues(alpha: 0.5)
                                      : Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                              child: Text(
                                isActive ? '處理中' : '已解除',
                                style: TextStyle(
                                  color: isActive ? _kAccentRed : Colors.white60,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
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
          title: const Text('系統告警與錯誤紀錄', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          backgroundColor: _kAppBarBg.withValues(alpha: 0.92),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          automaticallyImplyLeading: false,
          bottom: TabBar(
            controller: _tabController,
            indicatorColor: _kAccentTeal,
            indicatorWeight: 2.5,
            dividerColor: Colors.white.withValues(alpha: 0.08),
            labelColor: _kAccentTeal,
            unselectedLabelColor: Colors.white60,
            labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            tabs: [
              const Tab(text: '告警'),
              Tab(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text('錯誤'),
                    if (_activeFaultCount > 0) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.redAccent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$_activeFaultCount',
                          style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold, height: 1.1),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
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
              : Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: _kAppBarBg.withValues(alpha: 0.65),
                        border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06))),
                      ),
                      child: Row(
                        children: [
                          _buildFilterChip('全部'),
                          _buildFilterChip('處理中'),
                          _buildFilterChip('已解除'),
                        ],
                      ),
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabController,
                        children: [
                          _buildListView(_alarmList, '告警'),
                          _buildListView(_faultList, '錯誤'),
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