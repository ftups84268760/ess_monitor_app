import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '/screens/scanner_screen.dart';
import '../core/constants.dart';
import '../utils/audit_logger.dart';

typedef JsonMap = Map<String, dynamic>;
typedef JsonMapList = List<JsonMap>;
typedef DistrictList = List<String>;

const Color _kBgTop = Color(0xFF0A0E14);
const Color _kBgBottom = Color(0xFF030406);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kInputFillBg = Color(0xFF141A23);
const Color _kAccentTeal = Color(0xFF2DD4BF);
const Color _kPrimaryBtnTeal = Color(0xFF0D9488);
const Color _kAccentRed = Color(0xFFF87171);

String _getFriendlyErrorMsg(dynamic e) {
  final String raw = e.toString();
  debugPrint('🔒 [DeviceInfo Error]: $raw');

  if (raw.contains('SocketException') ||
      raw.contains('Failed host lookup') ||
      raw.contains('TimeoutException')) {
    return '無法連線至雲端伺服器，請檢查您的網路連線狀態。';
  }
  if (raw.contains('23505') || raw.contains('duplicate key')) {
    return '此電池模組序號已被註冊綁定，請勿重複新增。';
  }
  if (raw.contains('RLS_BLOCKED') ||
      raw.contains('PGRST116') ||
      raw.contains('42501') ||
      raw.contains('permission denied')) {
    return '資料庫儲存受限：請確認帳號擁有該設備之寫入授權。';
  }
  return '操作執行失敗，請稍後再試。';
}

class DeviceInfoSettingsScreen extends StatefulWidget {
  final String deviceDbId;
  final bool isRootOrOwner;
  final String accountType;

  const DeviceInfoSettingsScreen({
    super.key,
    required this.deviceDbId,
    required this.isRootOrOwner,
    required this.accountType,
  });

  @override
  State<DeviceInfoSettingsScreen> createState() => _DeviceInfoSettingsScreenState();
}

class _DeviceInfoSettingsScreenState extends State<DeviceInfoSettingsScreen> {
  static const double _kTopSpacingWide = 16.0;
  static const double _kTopSpacingCompact = 24.0;
  static const double _kDeviceCardOpacity = 0.76;
  static const double _kDeviceCardBorderOpacity = 0.16;

  static const Map<String, DistrictList> _taiwanLocations = {
    '基隆市': ['仁愛區', '信義區', '中正區', '中山區', '安樂區', '暖暖區', '七堵區'],
    '台北市': ['中正區', '大同區', '中山區', '松山區', '大安區', '萬華區', '信義區', '士林區', '北投區', '內湖區', '南港區', '文山區'],
    '新北市': ['板橋區', '三重區', '中和區', '永和區', '新莊區', '新店區', '樹林區', '鶯歌區', '三峽區', '淡水區', '汐止區', '瑞芳區', '土城區', '蘆洲區', '五股區', '泰山區', '林口區', '深坑區', '石碇區', '坪林區', '三芝區', '石門區', '八里區', '平溪區', '雙溪區', '貢寮區', '金山區', '萬里區', '烏來區'],
    '桃園市': ['桃園區', '中壢區', '大溪區', '楊梅區', '蘆竹區', '大園區', '龜山區', '八德區', '龍潭區', '平鎮區', '新屋區', '觀音區', '複興區'],
    '新竹市': ['東區', '北區', '香山區'],
    '新竹縣': ['竹北市', '竹東鎮', '新埔鎮', '關西鎮', '湖口鄉', '新豐鄉', '峨眉鄉', '寶山鄉', '北埔鄉', '芎林鄉', '橫山鄉', '尖石鄉', '五峰鄉'],
    '苗栗縣': ['苗栗市', '頭份市', '竹南鎮', '苑裡鎮', '通霄鎮', '後龍鎮', '卓蘭鎮', '大湖鄉', '公館鄉', '銅鑼鄉', '南庄鄉', '頭屋鄉', '三義鄉', '西湖鄉', '造橋鄉', '三灣鄉', '狮潭鄉', '泰安鄉'],
    '台中市': ['中區', '東區', '南區', '西區', '北區', '北屯區', '西屯區', '南屯區', '太平區', '大里區', '霧峰區', '烏日區', '豐原區', '后里區', '石岡區', '東勢區', '和平區', '新社區', '潭子區', '大雅區', '神岡區', '大肚區', '沙鹿區', '龍井區', '梧棲區', '清水區', '大甲區', '外埔區', '大安區'],
    '彰化縣': ['彰化市', '員林市', '鹿港鎮', '和美鎮', '北斗鎮', '溪湖鎮', '田中鎮', '二林鎮', '線西鄉', '伸港鄉', '福興鄉', '秀水鄉', '花壇鄉', '芬園鄉', '大村鄉', '埔鹽鄉', '埔心鄉', '永靖鄉', '社頭鄉', '二水鄉', '田尾鄉', '埤頭鄉', '芳苑鄉', '大城鄉', '竹塘鄉', '溪州鄉'],
    '南投縣': ['南投市', '埔里鎮', '草屯鎮', '竹山鎮', '集集鎮', '名間鄉', '鹿谷鄉', '中寮鄉', '魚池鄉', '國姓鄉', '水里鄉', '信義鄉', '仁愛鄉'],
    '雲林縣': ['斗六市', '斗南鎮', '虎尾鎮', '西螺鎮', '土庫鎮', '北港鎮', '古坑鄉', '大埤鄉', '莿桐鄉', '林內鄉', '二崙鄉', '崙背鄉', '麥寮鄉', '東勢鄉', '褒忠鄉', '臺西鄉', '元長鄉', '四湖鄉', '口湖鄉', '水林鄉'],
    '嘉義市': ['東區', '西區'],
    '嘉義縣': ['太保市', '朴子市', '布袋鎮', '大林鎮', '民雄鄉', '溪口鄉', '新港鄉', '六腳鄉', '東石鄉', '義竹鄉', '鹿草鄉', '水上鄉', '中埔鄉', '竹崎鄉', '梅山鄉', '番路鄉', '大埔鄉', '阿里山鄉'],
    '台南市': ['中西區', '東區', '南區', '北區', '安平區', '安南區', '永康區', '歸仁區', '新化區', '左鎮區', '玉井區', '楠西區', '南化區', '仁德區', '關廟區', '龍崎區', '官田區', '麻豆區', '佳里區', '西港區', '七股區', '將軍區', '學甲區', '北門區', '新營區', '後壁區', '白河區', '東山區', '六甲區', '下營區', '柳營區', '鹽水區'],
    '高雄市': ['鹽埕區', '鼓山區', '左營區', '楠梓區', '三民區', '新興區', '前金區', '苓雅區', '前鎮區', '旗津區', '小港區', '鳳山區', '林園區', '大寮區', '大樹區', '大社區', '仁武區', '鳥松區', '岡山區', '橋頭區', '燕巢區', '田寮區', '阿蓮區', '路竹區', '湖內區', '茄萣區', '永安區', '彌陀區', '梓官區', '旗山區', '美濃區', '六龜區', '甲仙區', '杉林區', '內門區', '態源區', '那瑪夏區'],
    '屏東縣': ['屏東市', '潮州鎮', '東港鎮', '恆春鎮', '萬丹鄉', '長治鄉', '麟洛鄉', '九如鄉', '里港鄉', '鹽埔鄉', '高樹鄉', '萬巒鄉', '內埔鄉', '竹田鄉', '新埤鄉', '枋寮鄉', '新園鄉', '崁頂鄉', '林邊鄉', '南州鄉', '佳冬鄉', '琉球鄉', '車城鄉', '滿州鄉', '枋山鄉', '三地門鄉', '霧臺鄉', '瑪家鄉', '泰武鄉', '來義鄉', '春日鄉', '獅子鄉', '牡丹鄉'],
    '宜蘭縣': ['宜蘭市', '羅東鎮', '蘇澳鎮', '頭城鎮', '礁溪鄉', '壯圍鄉', '員山鄉', '冬山鄉', '五結鄉', '三星鄉', '大同鄉', '南澳鄉'],
    '花蓮縣': ['花蓮市', '鳳林鎮', '玉里鎮', '新城鄉', '吉安鄉', '壽豐鄉', '光復鄉', '豐濱鄉', '瑞穗鄉', '富里鄉', '秀林鄉', '萬榮鄉', '卓溪鄉'],
    '台東縣': ['台東市', '成功鎮', '關山鎮', '卑南鄉', '大武鄉', '太麻里鄉', '東河鄉', '長濱鄉', '鹿野鄉', '池上鄉', '綠島鄉', '延平鄉', '海端鄉', '達仁鄉', '金峰鄉', '蘭嶼鄉'],
    '澎湖縣': ['馬公市', '湖西鄉', '白沙鄉', '西嶼鄉', '望安鄉', '七美鄉'],
    '金門縣': ['金城鎮', '金湖鎮', '金沙鎮', '金寧鄉', '烈嶼鄉', '烏坵鄉'],
    '連江縣': ['南竿鄉', '北竿鄉', '莒光鄉', '東引鄉'],
  };

  final TextEditingController _snController = TextEditingController();
  final TextEditingController _dateController = TextEditingController();

  String? _selectedCity;
  String? _selectedDistrict;
  bool _isSavingLocation = false;

  int _selectedTabIndex = 0; // 0: 逆變器, 1: 電池, 2: 安裝區域
  JsonMapList _batteries = [];
  int _batteryPage = 0;
  bool _isLoadingBatteries = true;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _fetchExistingDeviceSpecs();
  }

  @override
  void dispose() {
    _snController.dispose();
    _dateController.dispose();
    super.dispose();
  }

  void _showNotice(String msg, {Color bgColor = _kPrimaryBtnTeal}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
          backgroundColor: bgColor,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          duration: const Duration(milliseconds: 1200),
        ),
      );
  }

  InputDecoration _darkFieldDecoration({required String label, IconData? prefixIcon}) {
    return InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(color: _kAccentTeal, fontSize: 13),
      hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
      prefixIcon: prefixIcon != null ? Icon(prefixIcon, color: _kAccentTeal, size: 18) : null,
      filled: true,
      fillColor: _kInputFillBg,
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

  Future<void> _fetchExistingDeviceSpecs() async {
    try {
      if (widget.deviceDbId.isEmpty) {
        if (mounted) setState(() => _isLoadingBatteries = false);
        return;
      }

      final data = await _supabase
          .from('devices')
          .select('sn, address, created_at')
          .eq('id', widget.deviceDbId)
          .maybeSingle();

      if (data == null) {
        if (mounted) setState(() => _isLoadingBatteries = false);
        return;
      }

      _snController.text = (data['sn'] ?? '').toString();

      if (data['created_at'] != null) {
        final DateTime? dt = DateTime.tryParse(data['created_at'].toString());
        _dateController.text = dt != null
            ? '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}'
            : '尚未紀錄';
      } else {
        _dateController.text = '尚未紀錄';
      }

      final String addr = (data['address'] ?? '').toString();
      for (final city in _taiwanLocations.keys) {
        if (addr.contains(city)) {
          _selectedCity = city;
          for (final dist in _taiwanLocations[city]!) {
            if (addr.contains(dist)) {
              _selectedDistrict = dist;
              break;
            }
          }
          break;
        }
      }

      if (mounted) setState(() {});
      await _fetchBatteries();
    } catch (e) {
      debugPrint('讀取設備資訊失敗: $e');
      if (mounted) {
        setState(() {
          _dateController.text = '尚未紀錄';
          _isLoadingBatteries = false;
        });
      }
    }
  }

  Future<void> _fetchBatteries() async {
    if (_snController.text.isEmpty) {
      if (mounted) setState(() => _isLoadingBatteries = false);
      return;
    }
    if (mounted) setState(() => _isLoadingBatteries = true);
    try {
      final List batData = await _supabase
          .from('device_bat')
          .select('*')
          .eq('device_id', _snController.text)
          .order('created_at', ascending: true);

      if (mounted) {
        setState(() {
          _batteries = batData.map((item) => JsonMap.from(item as Map)).toList();
          _isLoadingBatteries = false;
        });
      }
    } catch (e) {
      debugPrint('讀取電池失敗: $e');
      if (mounted) setState(() => _isLoadingBatteries = false);
    }
  }

  Future<void> _saveDeviceLocation() async {
    if (widget.deviceDbId.isEmpty || _selectedCity == null || _selectedDistrict == null) {
      _showNotice('請選擇完整的縣市與行政區', bgColor: Colors.orange.shade800);
      return;
    }

    setState(() => _isSavingLocation = true);
    try {
      final String fullAddress = '$_selectedCity$_selectedDistrict';
      final List updated = await _supabase
        .from('devices')
        .update({'address': fullAddress})
        .eq('id', widget.deviceDbId)
        .select('id');
      if (updated.isEmpty) throw Exception('RLS_BLOCKED');

      await logUserAction('更改安裝區域', details: '將設備 ${_snController.text} 的安裝區域更改為: $fullAddress');
      _showNotice('區域設定完成');
    } catch (e) {
      _showNotice(_getFriendlyErrorMsg(e), bgColor: Colors.redAccent);
    } finally {
      if (mounted) setState(() => _isSavingLocation = false);
    }
  }

  Future<void> _deleteBattery(dynamic batId, String batSn) async {
    final bool? confirm = await showDialog<bool>(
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
              Icon(Icons.warning_amber_rounded, color: _kAccentRed, size: 22),
              SizedBox(width: 8),
              Text('電池模組移除確認', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Text(
            '確定要移除電池模組 $batSn 嗎？',
            style: const TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('取消', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('確定刪除', style: TextStyle(color: _kAccentRed, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      final List deleted = await _supabase
          .from('device_bat')
          .delete()
          .eq('id', batId)
          .select('id');
      if (deleted.isEmpty) throw Exception('RLS_BLOCKED');

      await logUserAction('刪除電池模組', details: '從設備 ${_snController.text} 移除電池: $batSn');
      _showNotice('電池模組已刪除');
      _fetchBatteries();
    } catch (e) {
      _showNotice('刪除失敗: ${_getFriendlyErrorMsg(e)}', bgColor: Colors.redAccent);
    }
  }

  Future<void> _showAddBatteryDialog() async {
    final List<String> tempBats = [];
    final TextEditingController snInputController = TextEditingController();
    bool isSavingBat = false;

    await showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.65),
      builder: (dialogContext) => StatefulBuilder(
        builder: (stateContext, setDialogState) {
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: AlertDialog(
              scrollable: true,
              backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
              elevation: 0,
              insetPadding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 24.0),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.16), width: 1.2),
              ),
              title: const Row(
                children: [
                  Icon(Icons.battery_charging_full_rounded, color: _kAccentTeal, size: 22),
                  SizedBox(width: 8),
                  Text('新增電池模組', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white)),
                ],
              ),
              content: SizedBox(
                width: MediaQuery.sizeOf(context).width * 0.9,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: snInputController,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white),
                      cursorColor: _kAccentTeal,
                      decoration: InputDecoration(
                        labelText: '電池模組序號 (SN)',
                        labelStyle: const TextStyle(color: _kAccentTeal, fontSize: 13),
                        filled: true,
                        fillColor: _kInputFillBg,
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.qr_code_scanner_rounded, color: _kAccentTeal),
                          onPressed: () async {
                            final String? scannedCode = await Navigator.push(
                              context,
                              MaterialPageRoute(builder: (_) => const ScannerScreen()),
                            );
                            if (scannedCode != null && scannedCode.trim().isNotEmpty) {
                              setDialogState(() => snInputController.text = scannedCode.trim());
                            }
                          },
                        ),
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
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _kPrimaryBtnTeal,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        elevation: 0,
                      ),
                      icon: const Icon(Icons.add_rounded, size: 20),
                      label: const Text('加入清單', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                      onPressed: () {
                        final String inputSn = snInputController.text.trim();
                        if (inputSn.isEmpty) return;

                        final bool isAlreadyBound = _batteries.any((bat) => bat['bat_sn'] == inputSn);
                        if (isAlreadyBound) {
                          _showNotice('此電池模組序號已綁定，請勿重複新增', bgColor: Colors.orange.shade800);
                          return;
                        }
                        if (tempBats.length >= 10) {
                          _showNotice('一次最多只能新增 10 組電池模組', bgColor: Colors.orange.shade800);
                          return;
                        }
                        if (tempBats.contains(inputSn)) {
                          _showNotice('此序號已在待存清單中', bgColor: Colors.orange.shade800);
                          return;
                        }

                        setDialogState(() {
                          tempBats.add(inputSn);
                          snInputController.clear();
                        });
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
                    ),
                    Text(
                      '待存清單 (${tempBats.length}/10)',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5, color: Colors.white70),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      height: 175,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: _kInputFillBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                      ),
                      child: tempBats.isEmpty
                          ? const Center(
                              child: Text('暫無資料，請掃描或手動輸入', style: TextStyle(color: Colors.white38, fontSize: 12.5)),
                            )
                          : Material(
                              type: MaterialType.transparency,
                              child: ListView.separated(
                                itemCount: tempBats.length,
                                separatorBuilder: (_, _) => Divider(height: 1, color: Colors.white.withValues(alpha: 0.06)),
                                itemBuilder: (ctx, i) => ListTile(
                                  dense: true,
                                  leading: CircleAvatar(
                                    radius: 11,
                                    backgroundColor: _kAccentTeal.withValues(alpha: 0.2),
                                    child: Text('${i + 1}', style: const TextStyle(fontSize: 10, color: _kAccentTeal, fontWeight: FontWeight.bold)),
                                  ),
                                  title: Text(tempBats[i], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: Colors.white)),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.remove_circle_outline_rounded, color: _kAccentRed, size: 18),
                                    onPressed: () => setDialogState(() => tempBats.removeAt(i)),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isSavingBat ? null : () => Navigator.pop(dialogContext),
                  child: const Text('取消', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _kPrimaryBtnTeal,
                    disabledBackgroundColor: Colors.white12,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: (isSavingBat || tempBats.isEmpty)
                      ? null
                      : () async {
                          setDialogState(() => isSavingBat = true);
                          final NavigatorState nav = Navigator.of(dialogContext);

                          try {
                            final JsonMapList insertData = tempBats
                                .map((sn) => {'device_id': _snController.text, 'bat_sn': sn})
                                .toList();

                            await _supabase.from('device_bat').insert(insertData);
                            await logUserAction('新增電池模組', details: '為設備 ${_snController.text} 新增 ${tempBats.length} 組電池');

                            nav.pop();
                            _showNotice('成功新增 ${tempBats.length} 組電池模組');
                            _fetchBatteries();
                          } catch (e) {
                            if (stateContext.mounted) {
                              setDialogState(() => isSavingBat = false);
                            }
                            _showNotice('新增失敗: ${_getFriendlyErrorMsg(e)}', bgColor: Colors.redAccent);
                          }
                        },
                  child: isSavingBat
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Text('確認新增', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          );
        },
      ),
    );

    Future.delayed(const Duration(milliseconds: 350), snInputController.dispose);
  }

  Widget _buildInverterTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _snController,
          readOnly: true,
          style: const TextStyle(fontSize: 14, color: Colors.white, fontWeight: FontWeight.w600),
          decoration: _darkFieldDecoration(label: '產品序號 (SN)', prefixIcon: Icons.qr_code_2_rounded),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _dateController,
          readOnly: true,
          style: const TextStyle(fontSize: 14, color: Colors.white, fontWeight: FontWeight.w600),
          decoration: _darkFieldDecoration(label: '啟用日期', prefixIcon: Icons.event_available_rounded),
        ),
      ],
    );
  }

  Widget _buildBatteryTab() {
    int totalPages = (_batteries.length / 5).ceil();
    if (totalPages == 0) totalPages = 1;
    if (_batteryPage >= totalPages) _batteryPage = totalPages - 1;
    if (_batteryPage < 0) _batteryPage = 0;

    final JsonMapList displayBats = _batteries.skip(_batteryPage * 5).take(5).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '電池模組列表 (${_batteries.length})',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: _kAccentTeal),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: _kPrimaryBtnTeal,
                disabledBackgroundColor: Colors.white12,
                foregroundColor: Colors.white,
                disabledForegroundColor: Colors.white38,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: Size.zero,
                elevation: 0,
              ),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('新增', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              onPressed: widget.isRootOrOwner ? _showAddBatteryDialog : null,
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_isLoadingBatteries)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator(color: _kAccentTeal)),
          )
        else if (_batteries.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: const Center(
              child: Text('目前尚未綁定任何電池模組', style: TextStyle(color: Colors.white54, fontSize: 13)),
            ),
          )
        else ...[
          Material(
            type: MaterialType.transparency,
            child: ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: displayBats.length,
              separatorBuilder: (_, _) => Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
              itemBuilder: (context, index) {
                final bat = displayBats[index];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(vertical: 2),
                  leading: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.asset('assets/images/bat_icon.png', fit: BoxFit.contain),
                    ),
                  ),
                  title: const Text('FT-IFS-B05', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.white)),
                  subtitle: Text('SN: ${bat['bat_sn']}', style: const TextStyle(fontSize: 12, color: Colors.white60)),
                  trailing: widget.isRootOrOwner
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, color: _kAccentRed),
                          onPressed: () => _deleteBattery(bat['id'], bat['bat_sn'].toString()),
                        )
                      : const SizedBox.shrink(),
                );
              },
            ),
          ),
          if (_batteries.length > 5)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: Icon(Icons.chevron_left_rounded, color: _batteryPage > 0 ? _kAccentTeal : Colors.white24),
                    onPressed: _batteryPage > 0 ? () => setState(() => _batteryPage--) : null,
                  ),
                  Text(
                    '${_batteryPage + 1} / $totalPages',
                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                  IconButton(
                    icon: Icon(Icons.chevron_right_rounded, color: _batteryPage < totalPages - 1 ? _kAccentTeal : Colors.white24),
                    onPressed: _batteryPage < totalPages - 1 ? () => setState(() => _batteryPage++) : null,
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildLocationTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<String>(
          initialValue: _selectedCity,
          dropdownColor: const Color(0xFF1E2631),
          iconEnabledColor: _kAccentTeal,
          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
          hint: const Text('請選擇所在縣市', style: TextStyle(color: Colors.white38, fontSize: 13.5)),
          items: _taiwanLocations.keys
              .map((city) => DropdownMenuItem<String>(value: city, child: Text(city, style: const TextStyle(color: Colors.white))))
              .toList(),
          onChanged: (val) {
            setState(() {
              _selectedCity = val;
              _selectedDistrict = null;
            });
          },
          decoration: _darkFieldDecoration(label: '縣 / 市', prefixIcon: Icons.location_city_rounded),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          key: ValueKey(_selectedCity),
          initialValue: _selectedDistrict,
          dropdownColor: const Color(0xFF1E2631),
          iconEnabledColor: _kAccentTeal,
          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
          hint: const Text('請選擇所在行政區', style: TextStyle(color: Colors.white38, fontSize: 13.5)),
          items: (_selectedCity == null ? const <String>[] : _taiwanLocations[_selectedCity]!)
              .map((dist) => DropdownMenuItem<String>(value: dist, child: Text(dist, style: const TextStyle(color: Colors.white))))
              .toList(),
          onChanged: (val) => setState(() => _selectedDistrict = val),
          decoration: _darkFieldDecoration(label: '行政區', prefixIcon: Icons.place_rounded),
        ),
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _kPrimaryBtnTeal,
              disabledBackgroundColor: Colors.white12,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
            onPressed: _isSavingLocation
                ? null
                : (widget.isRootOrOwner
                    ? _saveDeviceLocation
                    : () => _showNotice('權限不足，無法執行此功能', bgColor: Colors.orange.shade800)),
            child: Text(
              _isSavingLocation ? '儲存中...' : '儲存變更',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSegmentTab(int index, String label) {
    final bool isSelected = _selectedTabIndex == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedTabIndex = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 15),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: isSelected ? _kAccentTeal : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: isSelected ? _kAccentTeal : Colors.white54,
              fontSize: 13,
            ),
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
        backgroundColor: Colors.black,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.light,
          backgroundColor: Colors.transparent,
          elevation: 0,
          title: const Text('設備資訊', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 17, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
        ),
        body: SizedBox.expand(
          child: Stack(
            children: [
              Positioned.fill(
                child: Image.asset('assets/deviceinfo_full_bg.png', fit: BoxFit.cover),
              ),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        _kBgTop.withValues(alpha: 0.65),
                        _kBgBottom.withValues(alpha: 0.92),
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
                      ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                          child: Container(
                            decoration: BoxDecoration(
                              color: _kDarkCardBg.withValues(alpha: _kDeviceCardOpacity),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: _kDeviceCardBorderOpacity),
                                width: 1.2,
                              ),
                            ),
                            child: Column(
                              children: [
                                Container(
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.18),
                                    border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.10))),
                                  ),
                                  child: Row(
                                    children: [
                                      _buildSegmentTab(0, '儲能逆變器'),
                                      _buildSegmentTab(1, '電池模組'),
                                      _buildSegmentTab(2, '安裝區域'),
                                    ],
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.all(20.0),
                                  child: _selectedTabIndex == 0
                                      ? _buildInverterTab()
                                      : (_selectedTabIndex == 1 ? _buildBatteryTab() : _buildLocationTab()),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 40),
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