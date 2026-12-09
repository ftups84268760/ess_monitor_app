import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/audit_logger.dart';

// 🎯 單層 typedef 別名，徹底避免複製貼上時雙層角括號遺失
typedef JsonRecord = Map<String, dynamic>;
typedef JsonRecordList = List<JsonRecord>;
typedef JsonRecordLookup = Map<String, JsonRecord>;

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

// ==========================================
// 📱 1. 手機版（窄版 & 寬版自適應）曜石黑全螢幕監控頁
//    嚴格限定「系統管理員(root)」存取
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

class _DtuConnectionStatusScreenState extends State<DtuConnectionStatusScreen> {
  late final TextEditingController _searchController;

  bool _isCheckingRole = true;
  bool _isVerifiedRoot = false;
  bool _isLoading = true;
  bool _autoRefresh = false;
  String? _errorMessage;
  String _lastUpdatedStr = '--';
  Timer? _refreshTimer;

  String _filterTab = 'all_devices';
  String? _kickingClientId;

  JsonRecordList _registeredDevices = [];
  JsonRecordLookup _emqxClientsById = {};
  JsonRecordList _unmatchedClients = [];

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: widget.initialSearchSn?.trim() ?? '',
    );
    _verifyRootAndLoad();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  // 🛡️ 第一道防線：進入頁面時直接向 Supabase profiles 核實是否為「系統管理員(root)」
  Future<void> _verifyRootAndLoad() async {
    try {
      final User? user = Supabase.instance.client.auth.currentUser;
      if (user == null) {
        if (mounted) {
          setState(() {
            _isCheckingRole = false;
            _isVerifiedRoot = false;
            _isLoading = false;
          });
        }
        return;
      }

      final JsonRecord? profile = await Supabase.instance.client
          .from('profiles')
          .select('role')
          .eq('id', user.id)
          .maybeSingle();

      final String role = (profile?['role'] ?? '').toString();
      final bool isRoot = role == '系統管理員(root)';

      if (!mounted) return;
      setState(() {
        _isCheckingRole = false;
        _isVerifiedRoot = isRoot;
      });

      if (isRoot) {
        await _fetchStatusData();
      } else {
        setState(() => _isLoading = false);
      }
    } catch (e) {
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
      _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (mounted && !_isLoading) {
          _fetchStatusData(silent: true);
        }
      });
    }
  }

  Future<void> _fetchStatusData({bool silent = false}) async {
    if (!_isVerifiedRoot) return;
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
          body: {'action': 'list', 'root_only': true},
        ),
      ]);

      final List<dynamic> rawDevices = results[0] as List<dynamic>;
      final FunctionResponse fnRes = results[1] as FunctionResponse;
      final dynamic fnData = fnRes.data is String
          ? jsonDecode(fnRes.data as String)
          : fnRes.data;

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
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          backgroundColor: bgColor,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _kickClient(String clientId) async {
    if (!_isVerifiedRoot) return;

    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141B24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: _kAccentRed.withValues(alpha: 0.45), width: 1.2),
        ),
        title: const Row(
          children: [
            Icon(Icons.link_off_rounded, color: _kAccentRed, size: 22),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                '強制斷線重連確認',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ),
          ],
        ),
        content: Text(
          '確定要強制踢除 Client「$clientId」目前的 MQTT 連線嗎？\n\n踢除後，若現場 DTU 電源與網路正常，將於數秒內自動重新握手連線。',
          style: const TextStyle(fontSize: 13, height: 1.5, color: Colors.white70),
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
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              '確定踢除',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _kickingClientId = clientId);
    try {
      final FunctionResponse res =
          await Supabase.instance.client.functions.invoke(
        'emqx-client-status',
        body: {'action': 'kick', 'clientid': clientId, 'root_only': true},
      );
      final dynamic data = res.data is String
          ? jsonDecode(res.data as String)
          : res.data;
      if (res.status != 200 || data['success'] != true) {
        throw Exception(data['message'] ?? '踢除失敗');
      }

      await logUserAction(
        '踢除MQTT連線',
        details: 'root管理員於手機App重置了 Client ($clientId) 連線',
      );
      _showDarkSnackBar('${data['message']}');
      await Future.delayed(const Duration(milliseconds: 800));
      await _fetchStatusData(silent: true);
    } catch (e) {
      _showDarkSnackBar('操作失敗: $e', bgColor: Colors.redAccent);
    } finally {
      if (mounted) setState(() => _kickingClientId = null);
    }
  }

  String _formatEmqxTime(dynamic raw) {
    if (raw == null) return '--';
    final DateTime? dt = DateTime.tryParse(raw.toString())?.toLocal();
    if (dt == null) return raw.toString();
    return '${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
  }

  String _formatDurationSince(dynamic raw) {
    if (raw == null) return '';
    final DateTime? dt = DateTime.tryParse(raw.toString())?.toLocal();
    if (dt == null) return '';
    final Duration diff = DateTime.now().difference(dt);
    if (diff.isNegative) return '剛剛';
    if (diff.inDays > 0) return '已連線 ${diff.inDays}天 ${diff.inHours % 24}小時';
    if (diff.inHours > 0) return '已連線 ${diff.inHours}小時 ${diff.inMinutes % 60}分';
    return '已連線 ${diff.inMinutes}分 ${diff.inSeconds % 60}秒';
  }

  BoxDecoration _darkCardDecoration({Color? borderColor}) {
    return BoxDecoration(
      color: _kDarkCardBg.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(
        color: borderColor ?? Colors.white.withValues(alpha: 0.14),
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.32),
          blurRadius: 12,
          offset: const Offset(0, 4),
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
      padding: const EdgeInsets.only(right: 8.0),
      child: ChoiceChip(
        label: Text(
          '$label ($count)',
          style: TextStyle(
            color: isSelected ? Colors.black : Colors.white70,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
        selected: isSelected,
        selectedColor: activeColor,
        backgroundColor: _kDarkCardBg.withValues(alpha: 0.8),
        showCheckmark: false,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: isSelected ? activeColor : Colors.white.withValues(alpha: 0.14),
          ),
        ),
        onSelected: (_) => setState(() => _filterTab = tabKey),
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
          title: const Text(
            'DTU連線狀態 (root)',
            style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
          ),
          backgroundColor: _kAppBarBg.withValues(alpha: 0.94),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 17, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
          actions: [
            if (_isVerifiedRoot) ...[
              Tooltip(
                message: _autoRefresh ? '已開啟 15 秒自動刷新' : '點擊開啟 15 秒自動刷新',
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => _toggleAutoRefresh(!_autoRefresh),
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 11),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _autoRefresh
                          ? _kAccentTeal.withValues(alpha: 0.18)
                          : Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _autoRefresh ? _kAccentTeal : Colors.white24,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.autorenew_rounded,
                          size: 14,
                          color: _autoRefresh ? _kAccentTeal : Colors.white54,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '15s',
                          style: TextStyle(
                            fontSize: 11.5,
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
                tooltip: '立即刷新',
                icon: _isLoading
                    ? const SizedBox(
                        width: 17,
                        height: 17,
                        child: CircularProgressIndicator(color: _kAccentTeal, strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, color: _kAccentTeal),
                onPressed: _isLoading ? null : () => _fetchStatusData(),
              ),
              const SizedBox(width: 4),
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
                ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
                : !_isVerifiedRoot
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: Container(
                            padding: const EdgeInsets.all(24),
                            decoration: _darkCardDecoration(
                              borderColor: _kAccentRed.withValues(alpha: 0.45),
                            ),
                            child: const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.gpp_bad_rounded, color: _kAccentRed, size: 46),
                                SizedBox(height: 12),
                                Text(
                                  '存取遭拒：僅限系統管理員(root)',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                SizedBox(height: 8),
                                Text(
                                  '此功能涉及全站 EMQX MQTT Broker 連線狀態與斷線控制，僅開放 root 權限帳號使用。',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.white60, fontSize: 12.5, height: 1.5),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 960),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // 1. 搜尋列與最後更新時間
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _searchController,
                                        onChanged: (_) => setState(() {}),
                                        style: const TextStyle(color: Colors.white, fontSize: 13.5),
                                        cursorColor: _kAccentTeal,
                                        decoration: InputDecoration(
                                          hintText: '搜尋 Client ID(SN)、設備名、IP、信箱...',
                                          hintStyle: const TextStyle(color: Colors.white38, fontSize: 12.5),
                                          prefixIcon: const Icon(Icons.search_rounded, color: _kAccentTeal, size: 19),
                                          suffixIcon: _searchController.text.isNotEmpty
                                              ? IconButton(
                                                  tooltip: '清除搜尋條件（檢視全站）',
                                                  icon: const Icon(Icons.clear_rounded, size: 17, color: Colors.white54),
                                                  onPressed: () {
                                                    _searchController.clear();
                                                    setState(() {});
                                                  },
                                                )
                                              : null,
                                          isDense: true,
                                          contentPadding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                                          filled: true,
                                          fillColor: _kInputFillBg,
                                          enabledBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(13),
                                            borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                                          ),
                                          focusedBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(13),
                                            borderSide: const BorderSide(color: _kAccentTeal, width: 1.3),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              // 2. 橫向捲動狀態篩選列 + 更新時間
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      _buildDarkFilterChip(
                                        tabKey: 'all_devices',
                                        label: '全部設備',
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
                                        label: '其他 Client',
                                        count: otherCount,
                                        activeColor: _kAccentBlue,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '更新: $_lastUpdatedStr',
                                        style: const TextStyle(color: Colors.white38, fontSize: 11),
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                              if (_errorMessage != null)
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: _kAccentRed.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: _kAccentRed.withValues(alpha: 0.4)),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(Icons.error_outline_rounded, color: _kAccentRed, size: 18),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            '連線讀取異常：$_errorMessage',
                                            style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                              const SizedBox(height: 4),

                              // 3. 自適應清單主體（支援手機窄版單欄卡片 & 摺疊展開寬版多欄對齊）
                              Expanded(
                                child: RefreshIndicator(
                                  color: _kAccentTeal,
                                  backgroundColor: _kDarkCardBg,
                                  onRefresh: () => _fetchStatusData(silent: true),
                                  child: _isLoading
                                      ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
                                      : LayoutBuilder(
                                          builder: (BuildContext context, BoxConstraints constraints) {
                                            final bool isWideScreen = constraints.maxWidth >= 700;
                                            return _filterTab == 'other_clients'
                                                ? _buildMobileOtherClientsList(query, isWideScreen)
                                                : _buildMobileRegisteredList(query, isWideScreen);
                                          },
                                        ),
                                ),
                              ),
                            ],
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
      final bool aOnline = _emqxClientsById.containsKey((a['sn'] ?? '').toString());
      final bool bOnline = _emqxClientsById.containsKey((b['sn'] ?? '').toString());
      if (aOnline != bOnline) return aOnline ? -1 : 1;
      return (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
    });

    if (filtered.isEmpty) {
      return ListView(
        children: const [
          SizedBox(height: 120),
          Center(
            child: Text(
              '查無符合條件的 DTU / 設備連線紀錄',
              style: TextStyle(color: Colors.white38, fontSize: 13.5),
            ),
          ),
        ],
      );
    }

    // 摺疊機展開寬版 / 平板橫向：採用雙欄網格緊湊排列，視野更開闊
    if (isWideScreen) {
      return GridView.builder(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 480,
          mainAxisExtent: 196,
          crossAxisSpacing: 14,
          mainAxisSpacing: 14,
        ),
        itemCount: filtered.length,
        itemBuilder: (BuildContext context, int index) {
          return _buildMobileDeviceStatusCard(filtered[index]);
        },
      );
    }

    // 手機直向窄版：單欄曜石黑卡片列表
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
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

    final String ipAddr = client != null
        ? '${client['ip_address'] ?? '--'}:${client['port'] ?? ''}'
        : '--';
    final String keepAlive = client != null ? '${client['keepalive'] ?? '--'}s' : '--';
    final String connectedAt =
        client != null ? _formatEmqxTime(client['connected_at']) : '未連上 EMQX Broker';
    final String uptimeStr =
        client != null ? _formatDurationSince(client['connected_at']) : '';
    final dynamic recvCnt = client?['recv_msg'] ?? client?['recv_cnt'];
    final dynamic sendCnt = client?['send_msg'] ?? client?['send_cnt'];
    final String trafficInfo =
        (client != null && (recvCnt != null || sendCnt != null))
            ? '收:${recvCnt ?? 0} / 發:${sendCnt ?? 0}'
            : uptimeStr;

    final Color statusColor = emqxOnline ? _kAccentGreen : _kAccentRed;
    final bool isKicking = _kickingClientId == sn;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _darkCardDecoration(
        borderColor: emqxOnline
            ? _kAccentTeal.withValues(alpha: 0.28)
            : Colors.white.withValues(alpha: 0.12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // 頂部：設備名稱 + EMQX 在線/離線膠囊
          Row(
            children: [
              Container(
                width: 8.5,
                height: 8.5,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: statusColor.withValues(alpha: 0.6),
                      blurRadius: 5,
                      spreadRadius: 0.8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  devName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (emqxOnline != dbOnline)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: _kAccentAmber.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: _kAccentAmber.withValues(alpha: 0.45)),
                    ),
                    child: Text(
                      dbOnline ? 'DB:在線' : 'DB:離線',
                      style: const TextStyle(
                        color: _kAccentAmber,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                ),
                child: Text(
                  emqxOnline ? 'EMQX 在線' : 'EMQX 離線',
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // 中段：Client ID(SN) / DTU SN / 擁有者 / IP 與連線時間
          _buildDarkMetaRow(
            Icons.qr_code_rounded,
            'Client ID: $sn   |   DTU: $dtuSn',
            Colors.white70,
            monospace: true,
          ),
          const SizedBox(height: 4),
          _buildDarkMetaRow(
            Icons.person_outline_rounded,
            '擁有者: $ownerEmail',
            _kAccentAmber,
          ),
          const SizedBox(height: 4),
          _buildDarkMetaRow(
            Icons.public_rounded,
            emqxOnline ? 'IP: $ipAddr   |   心跳: $keepAlive' : '目前未建立 MQTT 連線',
            emqxOnline ? _kAccentTeal : Colors.white38,
            monospace: emqxOnline,
          ),

          const SizedBox(height: 10),
          Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
          const SizedBox(height: 8),

          // 底部：連線建立時間 + 踢除重連按鈕
          Row(
            children: [
              Expanded(
                child: Text(
                  emqxOnline
                      ? '連線: $connectedAt${trafficInfo.isNotEmpty ? '  ($trafficInfo)' : ''}'
                      : '未連線',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (emqxOnline) ...[
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _kAccentRed,
                    side: BorderSide(color: _kAccentRed.withValues(alpha: 0.55)),
                    backgroundColor: _kAccentRed.withValues(alpha: 0.08),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: isKicking ? null : () => _kickClient(sn),
                  icon: isKicking
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 2, color: _kAccentRed),
                        )
                      : const Icon(Icons.link_off_rounded, size: 13.5),
                  label: const Text(
                    '踢除重連',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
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
        Icon(icon, size: 13.5, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 11.8,
              fontFamily: monospace ? 'Courier' : null,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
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
      final String user = (c['username'] ?? '').toString().toLowerCase();
      return cid.contains(query) || ip.contains(query) || user.contains(query);
    }).toList();

    if (filtered.isEmpty) {
      return ListView(
        children: const [
          SizedBox(height: 120),
          Center(
            child: Text(
              '目前沒有其他非 DTU 的外部 MQTT Client 連線',
              style: TextStyle(color: Colors.white38, fontSize: 13.5),
            ),
          ),
        ],
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (BuildContext context, int index) {
        final JsonRecord c = filtered[index];
        final String cid = (c['clientid'] ?? '').toString();
        final String ip = '${c['ip_address'] ?? '--'}:${c['port'] ?? ''}';
        final String user = (c['username'] ?? '--').toString();
        final String connectedAt = _formatEmqxTime(c['connected_at']);
        final bool isKicking = _kickingClientId == cid;

        return Container(
          padding: const EdgeInsets.all(14),
          decoration: _darkCardDecoration(
            borderColor: _kAccentBlue.withValues(alpha: 0.3),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: _kAccentBlue.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.devices_other_rounded, color: _kAccentBlue, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cid,
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'Courier',
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'IP: $ip  |  帳號: $user  |  連線: $connectedAt',
                      style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: _kAccentRed,
                  side: BorderSide(color: _kAccentRed.withValues(alpha: 0.55)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: isKicking ? null : () => _kickClient(cid),
                child: const Text(
                  '斷線',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ==========================================
// 🖥️ 2. 網頁版管理後台白底寬螢幕彈窗 (DtuConnectionStatusDialog)
// ==========================================
class DtuConnectionStatusDialog extends StatefulWidget {
  const DtuConnectionStatusDialog({super.key});

  @override
  State<DtuConnectionStatusDialog> createState() =>
      _DtuConnectionStatusDialogState();
}

class _DtuConnectionStatusDialogState extends State<DtuConnectionStatusDialog> {
  final TextEditingController _searchController = TextEditingController();

  bool _isLoading = true;
  bool _autoRefresh = false;
  String? _errorMessage;
  String _lastUpdatedStr = '--';
  Timer? _refreshTimer;

  String _filterTab = 'all_devices';
  String? _kickingClientId;

  JsonRecordList _registeredDevices = [];
  JsonRecordLookup _emqxClientsById = {};
  JsonRecordList _unmatchedClients = [];

  @override
  void initState() {
    super.initState();
    _fetchStatusData();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _toggleAutoRefresh(bool enabled) {
    _refreshTimer?.cancel();
    setState(() => _autoRefresh = enabled);
    if (enabled) {
      _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (mounted && !_isLoading) {
          _fetchStatusData(silent: true);
        }
      });
    }
  }

  Future<void> _fetchStatusData({bool silent = false}) async {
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
      if (mounted) {
        setState(() {
          _errorMessage = e.toString().replaceAll('Exception: ', '');
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _kickClient(String clientId) async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.link_off_rounded, color: Colors.redAccent),
            SizedBox(width: 8),
            Text(
              '強制斷線重連確認',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
            ),
          ],
        ),
        content: Text(
          '確定要強制踢除 Client「$clientId」目前的 MQTT 連線嗎？\n\n踢除後，若現場 DTU 電源與網路正常，將於數秒內自動重新握手連線。',
          style: const TextStyle(
            fontSize: 13.5,
            height: 1.5,
            color: Colors.black87,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              elevation: 0,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              '確定踢除',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _kickingClientId = clientId);
    try {
      final FunctionResponse res =
          await Supabase.instance.client.functions.invoke(
        'emqx-client-status',
        body: {'action': 'kick', 'clientid': clientId},
      );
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

  String _formatEmqxTime(dynamic raw) {
    if (raw == null) return '--';
    final DateTime? dt = DateTime.tryParse(raw.toString())?.toLocal();
    if (dt == null) return raw.toString();
    return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
  }

  String _formatDurationSince(dynamic raw) {
    if (raw == null) return '';
    final DateTime? dt = DateTime.tryParse(raw.toString())?.toLocal();
    if (dt == null) return '';
    final Duration diff = DateTime.now().difference(dt);
    if (diff.isNegative) return '剛剛';
    if (diff.inDays > 0) return '已連線 ${diff.inDays}天 ${diff.inHours % 24}小時';
    if (diff.inHours > 0) return '已連線 ${diff.inHours}小時 ${diff.inMinutes % 60}分';
    return '已連線 ${diff.inMinutes}分 ${diff.inSeconds % 60}秒';
  }

  Widget _buildSummaryChip({
    required String tabKey,
    required String label,
    required int count,
    required Color activeColor,
  }) {
    final bool isSelected = _filterTab == tabKey;
    return ChoiceChip(
      label: Text(
        '$label ($count)',
        style: TextStyle(
          color: isSelected ? Colors.white : Colors.black87,
          fontWeight: FontWeight.bold,
          fontSize: 12.5,
        ),
      ),
      selected: isSelected,
      selectedColor: activeColor,
      backgroundColor: Colors.grey.shade100,
      showCheckmark: false,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: isSelected ? activeColor : Colors.grey.shade300,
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

    return AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.hub_rounded, color: Colors.cyan.shade700, size: 28),
          const SizedBox(width: 10),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'DTU 連線狀況 (EMQX Cloud 即時監控)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                ),
                SizedBox(height: 2),
                Text(
                  '即時比對雲端註冊設備與 EMQX Broker 活躍 MQTT Client 連線資訊',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.black54,
                    fontWeight: FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '最後更新: $_lastUpdatedStr',
                style: const TextStyle(fontSize: 12, color: Colors.black45),
              ),
              const SizedBox(width: 12),
              FilterChip(
                label: const Text(
                  '15秒自動刷新',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                selected: _autoRefresh,
                selectedColor: Colors.cyan.withValues(alpha: 0.18),
                checkmarkColor: Colors.cyan.shade800,
                onSelected: _toggleAutoRefresh,
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.cyan.shade700,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  elevation: 0,
                ),
                onPressed: _isLoading ? null : () => _fetchStatusData(),
                icon: _isLoading
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(
                        Icons.refresh_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                label: const Text(
                  '立即刷新',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      content: SizedBox(
        width: 980,
        height: 580,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    _buildSummaryChip(
                      tabKey: 'all_devices',
                      label: '全部註冊設備',
                      count: totalRegistered,
                      activeColor: Colors.cyan.shade700,
                    ),
                    _buildSummaryChip(
                      tabKey: 'online_devices',
                      label: 'EMQX 在線',
                      count: onlineRegistered,
                      activeColor: Colors.teal.shade600,
                    ),
                    _buildSummaryChip(
                      tabKey: 'offline_devices',
                      label: 'EMQX 離線',
                      count: offlineRegistered,
                      activeColor: Colors.redAccent,
                    ),
                    _buildSummaryChip(
                      tabKey: 'other_clients',
                      label: '其他活躍 Client (App/偵錯)',
                      count: otherCount,
                      activeColor: Colors.indigo,
                    ),
                  ],
                ),
                const Spacer(),
                SizedBox(
                  width: 280,
                  child: TextField(
                    controller: _searchController,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: '搜尋 Client ID(SN)、設備名稱、IP、信箱...',
                      hintStyle: const TextStyle(fontSize: 12.5),
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        color: Colors.cyan.shade700,
                        size: 19,
                      ),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 16),
                              onPressed: () {
                                _searchController.clear();
                                setState(() {});
                              },
                            )
                          : null,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(
                          color: Colors.cyan.shade700,
                          width: 1.8,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_errorMessage != null)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      color: Colors.redAccent,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '無法取得 EMQX 狀態：$_errorMessage',
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: _isLoading
                  ? Center(
                      child: CircularProgressIndicator(
                        color: Colors.cyan.shade700,
                      ),
                    )
                  : _filterTab == 'other_clients'
                  ? _buildOtherClientsList(query)
                  : _buildRegisteredDevicesList(query),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text(
            '關閉',
            style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold),
          ),
        ),
      ],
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
          '查無符合條件的 DTU / 設備連線紀錄',
          style: TextStyle(color: Colors.black45, fontSize: 14),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(
          children: [
            Container(
              color: Colors.grey.shade100,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              child: const Row(
                children: [
                  SizedBox(
                    width: 92,
                    child: Text(
                      'EMQX 狀態',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(
                      '設備名稱 / 擁有者',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(
                      'Client ID (INV SN) / DTU SN',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(
                      '來源IP / 心跳 / 帳號',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(
                      '連線建立時間 / 收發封包',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 86,
                    child: Text(
                      '操作',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Colors.black12),
            Expanded(
              child: ListView.separated(
                itemCount: filtered.length,
                separatorBuilder: (_, _) =>
                    const Divider(height: 1, color: Colors.black12),
                itemBuilder: (BuildContext context, int index) {
                  final JsonRecord d = filtered[index];
                  final String sn = (d['sn'] ?? '').toString();
                  final String dtuSn = (d['dtu_sn'] ?? '--').toString();
                  final String devName = (d['name'] ?? '未命名設備').toString();
                  final String ownerEmail = (d['owner_email'] ?? '--').toString();
                  final bool dbOnline = d['is_online'] == true;

                  final JsonRecord? client = _emqxClientsById[sn];
                  final bool emqxOnline =
                      client != null && (client['connected'] ?? true) == true;

                  final String ipAddr = client != null
                      ? '${client['ip_address'] ?? '--'}:${client['port'] ?? ''}'
                      : '--';
                  final String keepAlive = client != null
                      ? '${client['keepalive'] ?? '--'}s'
                      : '--';
                  final String username = client != null
                      ? (client['username'] ?? '--').toString()
                      : '--';
                  final String connectedAt = client != null
                      ? _formatEmqxTime(client['connected_at'])
                      : '目前未連上 Broker';
                  final String uptimeStr = client != null
                      ? _formatDurationSince(client['connected_at'])
                      : '';
                  final dynamic recvCnt =
                      client?['recv_msg'] ?? client?['recv_cnt'];
                  final dynamic sendCnt =
                      client?['send_msg'] ?? client?['send_cnt'];
                  final String pktInfo =
                      (client != null && (recvCnt != null || sendCnt != null))
                      ? '收: ${recvCnt ?? 0} / 發: ${sendCnt ?? 0}'
                      : uptimeStr;

                  final bool isKicking = _kickingClientId == sn;

                  return Container(
                    color: index.isEven ? Colors.white : Colors.grey.shade50,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 92,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: emqxOnline
                                      ? Colors.teal.withValues(alpha: 0.12)
                                      : Colors.redAccent.withValues(
                                          alpha: 0.10,
                                        ),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: emqxOnline
                                        ? Colors.teal
                                        : Colors.redAccent.withValues(
                                            alpha: 0.5,
                                          ),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 7,
                                      height: 7,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: emqxOnline
                                            ? Colors.teal
                                            : Colors.redAccent,
                                      ),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      emqxOnline ? '在線' : '離線',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: emqxOnline
                                            ? Colors.teal.shade800
                                            : Colors.redAccent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (emqxOnline != dbOnline)
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    dbOnline ? 'DB標記:在線' : 'DB標記:離線',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.orange.shade800,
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
                            padding: const EdgeInsets.only(right: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  devName,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13.5,
                                    color: Colors.black87,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                SelectableText(
                                  ownerEmail,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  sn,
                                  style: const TextStyle(
                                    fontFamily: 'Courier',
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                    color: Colors.black87,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'DTU: $dtuSn',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  ipAddr,
                                  style: const TextStyle(
                                    fontFamily: 'Courier',
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.black87,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  emqxOnline
                                      ? '心跳: $keepAlive  |  帳號: $username'
                                      : '--',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                connectedAt,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: emqxOnline
                                      ? Colors.black87
                                      : Colors.black38,
                                  fontWeight: emqxOnline
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                              ),
                              if (pktInfo.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  pktInfo,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.cyan.shade800,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 86,
                          child: Center(
                            child: emqxOnline
                                ? OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.redAccent,
                                      side: BorderSide(
                                        color: Colors.redAccent.withValues(
                                          alpha: 0.5,
                                        ),
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(7),
                                      ),
                                    ),
                                    onPressed: isKicking
                                        ? null
                                        : () => _kickClient(sn),
                                    child: isKicking
                                        ? const SizedBox(
                                            width: 13,
                                            height: 13,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.redAccent,
                                            ),
                                          )
                                        : const Text(
                                            '踢除重連',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                  )
                                : const Text(
                                    '--',
                                    style: TextStyle(color: Colors.black26),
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
      final String user = (c['username'] ?? '').toString().toLowerCase();
      return cid.contains(query) || ip.contains(query) || user.contains(query);
    }).toList();

    if (filtered.isEmpty) {
      return const Center(
        child: Text(
          '目前沒有其他非 DTU 的外部 MQTT Client 連線',
          style: TextStyle(color: Colors.black45, fontSize: 14),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ListView.separated(
          itemCount: filtered.length,
          separatorBuilder: (_, _) =>
              const Divider(height: 1, color: Colors.black12),
          itemBuilder: (BuildContext context, int index) {
            final JsonRecord c = filtered[index];
            final String cid = (c['clientid'] ?? '').toString();
            final String ip = '${c['ip_address'] ?? '--'}:${c['port'] ?? ''}';
            final String user = (c['username'] ?? '--').toString();
            final String proto =
                '${c['proto_name'] ?? 'MQTT'} v${c['proto_ver'] ?? ''}';
            final String connectedAt = _formatEmqxTime(c['connected_at']);
            final bool isKicking = _kickingClientId == cid;

            return ListTile(
              tileColor: index.isEven ? Colors.white : Colors.grey.shade50,
              leading: CircleAvatar(
                backgroundColor: Colors.indigo.withValues(alpha: 0.12),
                child: const Icon(
                  Icons.devices_other_rounded,
                  color: Colors.indigo,
                  size: 20,
                ),
              ),
              title: SelectableText(
                cid,
                style: const TextStyle(
                  fontFamily: 'Courier',
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                ),
              ),
              subtitle: Text(
                '來源 IP: $ip   |   帳號: $user   |   協定: $proto   |   連線時間: $connectedAt',
                style: const TextStyle(fontSize: 12, color: Colors.black54),
              ),
              trailing: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.redAccent,
                  side: BorderSide(
                    color: Colors.redAccent.withValues(alpha: 0.5),
                  ),
                ),
                onPressed: isKicking ? null : () => _kickClient(cid),
                child: const Text(
                  '強制斷線',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
