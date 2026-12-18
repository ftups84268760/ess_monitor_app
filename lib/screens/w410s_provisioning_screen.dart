import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'scanner_screen.dart';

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
const Color _kAccentAmber = Color(0xFFFBBF24);
const Color _kAccentGreen = Color(0xFF4ADE80);
const Color _kAccentRed = Color(0xFFF87171);

// 🎯 區網搜尋到的 DTU 設備資料模型（對齊 Windows 版 FTESS DTU Tool）
class DiscoveredDtuItem {
  final String ip;
  String mac;
  String model;
  String version;
  bool isTesting;
  bool? isConnectionOk; // null: 未測試, true: 連線正常, false: 無法連線

  DiscoveredDtuItem({
    required this.ip,
    this.mac = '',
    this.model = 'DTU 模組',
    this.version = '',
    this.isTesting = false,
    this.isConnectionOk,
  });
}

class W410sProvisioningScreen extends StatefulWidget {
  const W410sProvisioningScreen({super.key});

  @override
  State<W410sProvisioningScreen> createState() => _W410sProvisioningScreenState();
}

class _W410sProvisioningScreenState extends State<W410sProvisioningScreen> {
  int _currentStep = 0;

  final TextEditingController _inverterSnController = TextEditingController();
  final TextEditingController _dtuSnController = TextEditingController();
  final TextEditingController _dtuIpController = TextEditingController();

  // 🎯 控制輸入框焦點與防重複彈窗旗標（嚴格 14 碼檢核）
  final FocusNode _inverterSnFocusNode = FocusNode();
  final FocusNode _dtuSnFocusNode = FocusNode();
  bool _isSnAlertDialogShowing = false;

  double _provisioningProgress = 0.0;
  String _provisioningStatusText = '等待開始...';

  // 🎯 本機 Wi-Fi IP 與同網段 DTU 搜尋狀態
  String _localIpAddress = '讀取中...';
  Timer? _ipRefreshTimer;
  bool _isSearchingDtus = false;
  bool _hasSearchedOnce = false;
  final List<DiscoveredDtuItem> _discoveredDtus = [];
  String? _selectedDtuIp;

  @override
  void initState() {
    super.initState();
    _fetchLocalIpAddress();
    if (!kIsWeb) {
      _ipRefreshTimer = Timer.periodic(const Duration(seconds: 4), (_) {
        _fetchLocalIpAddress();
      });
    }

    // 監聽 1：點擊或跳到「DTU 序號」欄位時，立即檢查「逆變器序號」是否滿 14 碼
    _dtuSnFocusNode.addListener(() {
      if (_dtuSnFocusNode.hasFocus) {
        final String invSn = _inverterSnController.text.trim();
        if (invSn.length != 14) {
          _validateInverterSnLength(invSn);
        }
      }
    });

    // 監聽 2：「逆變器序號」有輸入內容且游標離開時，若非 14 碼自動提醒
    _inverterSnFocusNode.addListener(() {
      if (!_inverterSnFocusNode.hasFocus && !_dtuSnFocusNode.hasFocus) {
        final String invSn = _inverterSnController.text.trim();
        if (invSn.isNotEmpty && invSn.length != 14) {
          _validateInverterSnLength(invSn);
        }
      }
    });
  }

  @override
  void dispose() {
    _ipRefreshTimer?.cancel();
    _inverterSnFocusNode.dispose();
    _dtuSnFocusNode.dispose();
    _inverterSnController.dispose();
    _dtuSnController.dispose();
    _dtuIpController.dispose();
    super.dispose();
  }

  BoxDecoration _obsidianCardDecoration({double radius = 16}) {
    return BoxDecoration(
      color: _kDarkCardBg.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.35),
          blurRadius: 14,
          offset: const Offset(0, 4),
        ),
      ],
    );
  }

  void _showSnackBar(String message, {Color bgColor = _kPrimaryBtnTeal}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          backgroundColor: bgColor,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          duration: const Duration(seconds: 3),
        ),
      );
  }

  // ==========================================
  // 🎯 1. 抓取手機本機 Wi-Fi IPv4 位址
  // ==========================================
  Future<void> _fetchLocalIpAddress() async {
    if (kIsWeb) {
      if (mounted && _localIpAddress != '瀏覽器模式不支援區網UDP') {
        setState(() => _localIpAddress = '瀏覽器模式不支援區網UDP');
      }
      return;
    }

    try {
      final List<NetworkInterface> interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );

      String? wifiIp;
      for (final interface in interfaces) {
        final String lower = interface.name.toLowerCase();
        if (lower.contains('wlan') || lower.contains('en0') || lower.contains('ap')) {
          if (interface.addresses.isNotEmpty) {
            wifiIp = interface.addresses.first.address;
            break;
          }
        }
      }

      if (wifiIp == null) {
        for (final interface in interfaces) {
          final String lower = interface.name.toLowerCase();
          // 避開行動數據網卡 (pdp_ip / rmnet / ccmni)，優先取區網介面
          if (lower.contains('pdp_ip') ||
              lower.contains('rmnet') ||
              lower.contains('ccmni') ||
              lower.contains('virtual')) {
            continue;
          }
          if (interface.addresses.isNotEmpty) {
            wifiIp = interface.addresses.first.address;
            break;
          }
        }
      }

      final String resolved = wifiIp ?? '未連接 Wi-Fi';
      if (mounted && _localIpAddress != resolved) {
        setState(() => _localIpAddress = resolved);
      }
    } catch (e) {
      if (mounted && _localIpAddress != '無法取得 IP') {
        setState(() => _localIpAddress = '無法取得 IP');
      }
    }
  }

  // ==========================================
  // 🎯 2. 同網段 DTU 模組廣播搜尋（對齊 Windows 版雙協定與 MAC 辨識）
  // ==========================================
  bool _isMacAddress(String value) {
    final String cleaned = value.replaceAll(RegExp(r'[:\-]'), '').trim();
    return RegExp(r'^[0-9A-Fa-f]{12}$').hasMatch(cleaned);
  }

  String _formatMacAddress(String rawMac) {
    final String cleaned = rawMac.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    return cleaned.length == 12 ? cleaned : rawMac.trim();
  }

  int _compareIpAddress(String a, String b) {
    final List<int> partsA = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final List<int> partsB = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (int i = 0; i < 4 && i < partsA.length && i < partsB.length; i++) {
      if (partsA[i] != partsB[i]) return partsA[i].compareTo(partsB[i]);
    }
    return a.compareTo(b);
  }

  void _upsertDiscoveredDtu({
    required String ip,
    String mac = '',
    String model = '',
    String version = '',
  }) {
    if (!mounted) return;
    setState(() {
      final int existingIndex = _discoveredDtus.indexWhere((item) => item.ip == ip);
      if (existingIndex >= 0) {
        final DiscoveredDtuItem existing = _discoveredDtus[existingIndex];
        if (mac.isNotEmpty) existing.mac = mac;
        if (model.isNotEmpty) existing.model = model;
        if (version.isNotEmpty) existing.version = version;
      } else {
        _discoveredDtus.add(
          DiscoveredDtuItem(
            ip: ip,
            mac: mac,
            model: model.isNotEmpty ? model : 'DTU 模組',
            version: version,
          ),
        );
        _discoveredDtus.sort((a, b) => _compareIpAddress(a.ip, b.ip));
      }
    });
  }

    Future<void> _searchLanDtus() async {
    if (kIsWeb) {
      _showSnackBar(
        '網頁版瀏覽器受安全限制無法發送區網 UDP 廣播，請使用手機 App 或 Windows 工具',
        bgColor: Colors.orange.shade800,
      );
      return;
    }
    if (_isSearchingDtus) return;

    FocusScope.of(context).unfocus();
    setState(() {
      _isSearchingDtus = true;
      _hasSearchedOnce = true;
      _discoveredDtus.clear();
      _selectedDtuIp = null;
    });

    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? sub;
    bool hitIosLocalNetworkBlock = false;

    try {
      // 1. 優先抓取手機 Wi-Fi (en0 / wlan0) 網段前綴 (例如 192.168.3)
      final List<NetworkInterface> interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );

      final Set<String> localIps = {};
      final Set<String> subnetPrefixes = {};

      for (final interface in interfaces) {
        final String lowerName = interface.name.toLowerCase();
        if (lowerName.contains('loopback') ||
            lowerName.contains('pdp_ip') ||
            lowerName.contains('rmnet') ||
            lowerName.contains('ccmni') ||
            lowerName.contains('utun') ||
            lowerName.contains('ipsec') ||
            lowerName.contains('llw') ||
            lowerName.contains('awdl')) {
          continue;
        }
        for (final addr in interface.addresses) {
          localIps.add(addr.address);
          final List<String> parts = addr.address.split('.');
          if (parts.length == 4) {
            subnetPrefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
          }
        }
      }

      final List<String> fallbackParts = _localIpAddress.split('.');
      if (subnetPrefixes.isEmpty && fallbackParts.length == 4) {
        subnetPrefixes.add('${fallbackParts[0]}.${fallbackParts[1]}.${fallbackParts[2]}');
      }

      if (subnetPrefixes.isEmpty) {
        _showSnackBar('請先將手機連接至與 DTU 相同的 Wi-Fi 網路', bgColor: Colors.orange.shade800);
        return;
      }

      final RegExp ipv4Regex = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      socket.readEventsEnabled = true;

      final RawDatagramSocket activeSocket = socket;

      // 🎯 關鍵修正 1：必須在 listen 加上 onError 與 cancelOnError: false！
      // Dart 的 RawDatagramSocket.send 失敗時會走非同步 Stream error，不加 onError 會直接變成 Unhandled Exception！
      sub = activeSocket.listen(
        (RawSocketEvent event) {
          if (event != RawSocketEvent.read) return;

          while (true) {
            final Datagram? datagram = activeSocket.receive();
            if (datagram == null) break;

            final String senderIp = datagram.address.address;
            if (localIps.contains(senderIp)) continue;

            final Uint8List rawBytes = datagram.data;
            if (rawBytes.isEmpty) continue;
            debugPrint('📡 [DTU Search] 收到來自 $senderIp:${datagram.port} (${rawBytes.length} bytes)');

            // (A) 解析 Port 1500 二進位搜尋封包回覆 (0xFF 開頭)
            if (rawBytes[0] == 0xFF && rawBytes.length >= 15) {
              final Uint8List macBytes = rawBytes.sublist(9, 15);
              final String macStr = macBytes
                  .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
                  .join('');

              String modelName = '';
              if (rawBytes.length >= 35) {
                final List<int> nameBytes =
                    rawBytes.sublist(19, 35).takeWhile((b) => b != 0).toList();
                modelName = utf8.decode(nameBytes, allowMalformed: true).trim();
              }

              _upsertDiscoveredDtu(ip: senderIp, mac: macStr, model: modelName);
              continue;
            }

            // (B) 解析 Port 48899 ASCII 搜尋封包回覆
            final String resp = utf8.decode(rawBytes, allowMalformed: true).trim();
            if (resp.isEmpty || resp == 'WWW.USR.CN') continue;

            if (datagram.port == 48899) {
              try {
                activeSocket.send(utf8.encode('AT+ENTM\r\n'), datagram.address, 48899);
              } catch (_) {}
            }

            if (resp.contains(',')) {
              final List<String> parts = resp.split(',');
              final String parsedIp = ipv4Regex.hasMatch(parts[0].trim())
                  ? parts[0].trim()
                  : senderIp;

              String parsedModel = '';
              String parsedMac = '';

              if (parts.length >= 3) {
                final String field1 = parts[1].trim();
                final String field2 = parts[2].trim();

                if (_isMacAddress(field2) && !_isMacAddress(field1)) {
                  parsedModel = field1;
                  parsedMac = _formatMacAddress(field2);
                } else if (_isMacAddress(field1) && !_isMacAddress(field2)) {
                  parsedMac = _formatMacAddress(field1);
                  parsedModel = field2;
                } else {
                  parsedModel = field1;
                  parsedMac = _formatMacAddress(field2);
                }
              } else if (parts.length == 2) {
                final String field1 = parts[1].trim();
                if (_isMacAddress(field1)) {
                  parsedMac = _formatMacAddress(field1);
                } else {
                  parsedModel = field1;
                }
              }

              final String parsedVer = parts.length >= 4 ? parts[3].trim() : '';

              _upsertDiscoveredDtu(
                ip: parsedIp,
                mac: parsedMac,
                model: parsedModel,
                version: parsedVer,
              );
            } else if (resp.contains('+OK')) {
              _upsertDiscoveredDtu(ip: senderIp);
            }
          }
        },
        onError: (Object error) {
          // 攔截 iOS errno = 65 (No route to host)，防止轉為 Unhandled Exception 崩潰
          if (error.toString().contains('errno = 65')) {
            hitIosLocalNetworkBlock = true;
          }
          debugPrint('⚠️ [UDP Socket 非同步提示]: $error');
        },
        cancelOnError: false,
      );

      final List<int> magic48899 = utf8.encode('WWW.USR.CN');
      const List<int> magic1500 = [0xFF, 0x01, 0x01, 0x02];

      // 🎯 關鍵修正 2：在 iOS 實機上「不要」發送 255.255.255.255（雙網卡下必觸發 errno = 65），
      // 僅針對明確的 Wi-Fi 子網段廣播位址 (如 192.168.3.255) 發送，讓核心精準走 en0 網卡！
      final Set<String> broadcastTargets = {
        if (!Platform.isIOS) '255.255.255.255',
        for (final prefix in subnetPrefixes) '$prefix.255',
      };

      void safeUdpSend(List<int> payload, InternetAddress addr, int port) {
        try {
          activeSocket.send(payload, addr, port);
        } catch (_) {}
      }

      // 若輸入框已填寫目標 IP，優先對該 IP 發送單播探測
      final String typedIp = _dtuIpController.text.trim();
      if (ipv4Regex.hasMatch(typedIp)) {
        final InternetAddress directAddr = InternetAddress(typedIp);
        safeUdpSend(magic48899, directAddr, 48899);
        safeUdpSend(magic1500, directAddr, 1500);
      }

      // 第 1 輪：發送子網段廣播（同時觸發 iOS 首次區域網路權限詢問視窗）
      for (final targetStr in broadcastTargets) {
        final InternetAddress targetAddr = InternetAddress(targetStr);
        safeUdpSend(magic48899, targetAddr, 48899);
        safeUdpSend(magic1500, targetAddr, 1500);
      }

      await Future.delayed(const Duration(milliseconds: 350));

      // 第 2 輪：若第 1 輪尚未搜到設備且沒有被 iOS 權限擋死，才啟動同網段單播補掃
      if (_discoveredDtus.isEmpty && !hitIosLocalNetworkBlock) {
        for (final prefix in subnetPrefixes) {
          for (int host = 1; host <= 254; host++) {
            if (hitIosLocalNetworkBlock) break;
            final String targetIp = '$prefix.$host';
            if (localIps.contains(targetIp)) continue;

            final InternetAddress unicastAddr = InternetAddress(targetIp);
            safeUdpSend(magic48899, unicastAddr, 48899);

            if (host % 24 == 0) {
              await Future.delayed(const Duration(milliseconds: 12));
            }
          }
        }
      }

      // 第 3 輪：最後補發一次子網段廣播
      await Future.delayed(const Duration(milliseconds: 300));
      hitIosLocalNetworkBlock = false; // 重置旗標測試使用者是否剛剛按下了「允許」
      for (final targetStr in broadcastTargets) {
        final InternetAddress targetAddr = InternetAddress(targetStr);
        safeUdpSend(magic48899, targetAddr, 48899);
        safeUdpSend(magic1500, targetAddr, 1500);
      }

      await Future.delayed(const Duration(milliseconds: 1200));

      // 若全程仍被 iOS 核心拒絕路由且無任何設備，貼心提示開啟系統區域網路開關
      if (_discoveredDtus.isEmpty && hitIosLocalNetworkBlock && mounted) {
        _showSnackBar(
          'iOS 封鎖了區網連線，請至「iPhone 設定 > 隱私權與安全性 > 區域網路」開啟 FTESS Home 權限',
          bgColor: Colors.orange.shade900,
        );
      }
    } catch (e) {
      debugPrint('❌ 搜尋同網段 DTU 發生錯誤: $e');
    } finally {
      await sub?.cancel();
      socket?.close();
      if (mounted) {
        setState(() => _isSearchingDtus = false);
      }
    }
  }



  Future<void> _openSpecificDtuWebPage(String ip) async {
    final String trimmedIp = ip.trim();
    if (trimmedIp.isEmpty) {
      _showSnackBar('請先輸入或選擇 DTU 的 IP 位址', bgColor: Colors.orange.shade800);
      return;
    }
    final Uri url = Uri.parse('http://$trimmedIp');
    try {
      if (await canLaunchUrl(url)) {
        await launchUrl(url, mode: LaunchMode.externalApplication);
      } else {
        _showSnackBar('無法開啟網頁: http://$trimmedIp', bgColor: Colors.redAccent);
      }
    } catch (e) {
      _showSnackBar('開啟設定頁面發生錯誤: $e', bgColor: Colors.redAccent);
    }
  }

  Future<bool> _probeDtuOnline(String ip) async {
    if (kIsWeb) return false;
    try {
      final Socket socket = await Socket.connect(ip, 80, timeout: const Duration(seconds: 2));
      socket.destroy();
      return true;
    } catch (_) {
      try {
        final List<String> pingArgs = Platform.isWindows
            ? ['-n', '1', '-w', '2000', ip]
            : ['-c', '1', '-W', '2', ip];
        final ProcessResult result = await Process.run('ping', pingArgs);
        if (result.exitCode == 0) return true;
      } catch (_) {}
    }
    return false;
  }

  Future<void> _testListItemDtuConnection(DiscoveredDtuItem item) async {
    if (item.isTesting) return;

    setState(() => item.isTesting = true);
    try {
      final bool isOnline = await _probeDtuOnline(item.ip);
      if (mounted) {
        setState(() => item.isConnectionOk = isOnline);
        if (isOnline) {
          _showSnackBar('可正常連線至 DTU (${item.ip})');
        } else {
          _showSnackBar('無法連線至 DTU (${item.ip})，請確認手機與 DTU 在同一網段', bgColor: Colors.redAccent);
        }
      }
    } finally {
      if (mounted) setState(() => item.isTesting = false);
    }
  }

  // ==========================================
  // 🎯 3. 逆變器序號嚴格 14 碼審核與相機掃描
  // ==========================================
  bool _validateInverterSnLength(String inverterSn) {
    if (inverterSn.length != 14) {
      if (!_isSnAlertDialogShowing) {
        _showInvalidInverterSnDialog(inverterSn);
      }
      return false;
    }
    return true;
  }

  void _showInvalidInverterSnDialog(String currentSn) {
    _isSnAlertDialogShowing = true;
    final int len = currentSn.length;
    final String statusDesc = len == 0
        ? '尚未輸入逆變器序號（目前為 0 碼）'
        : (len < 14 ? '未滿 14 碼（目前僅 $len 碼）' : '超過 14 碼（目前為 $len 碼）');

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: _kAccentAmber.withValues(alpha: 0.55), width: 1.3),
          ),
          title: const Row(
            children: [
              Icon(Icons.error_outline_rounded, color: _kAccentAmber, size: 22),
              SizedBox(width: 8),
              Text(
                '逆變器序號錯誤',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ],
          ),
          content: Text(
            '您輸入的序號：${currentSn.isEmpty ? "(空)" : currentSn}\n'
            '審核結果：$statusDesc\n\n'
            '請確認逆變器序號是否正確（標準為 14 碼）',
            style: const TextStyle(color: Colors.white70, height: 1.5, fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('確定', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    ).whenComplete(() {
      _isSnAlertDialogShowing = false;
      if (mounted) {
        _inverterSnFocusNode.requestFocus();
      }
    });
  }

  Future<void> _scanQRCode(TextEditingController targetController) async {
    final String? scannedCode = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );

    if (scannedCode != null && scannedCode.isNotEmpty) {
      String cleanedCode = scannedCode.trim();
      final String upperCode = cleanedCode.toUpperCase();

      if (upperCode.contains('SN:')) {
        final int startIndex = upperCode.indexOf('SN:') + 3;
        final int endIndex = upperCode.indexOf(',', startIndex);
        if (endIndex == -1) {
          cleanedCode = cleanedCode.substring(startIndex).trim();
        } else {
          cleanedCode = cleanedCode.substring(startIndex, endIndex).trim();
        }
      }

      setState(() {
        targetController.text = cleanedCode;
      });

      if (targetController == _inverterSnController && !_validateInverterSnLength(cleanedCode)) {
        return;
      }
      _showSnackBar('掃描成功');
    }
  }

  // ==========================================
  // 🎯 4. 檢查重複、UDP AT 配網與雲端寫入流程
  // ==========================================
  Future<bool> _checkIfDeviceExists(String inverterSn) async {
    try {
      final List data = await Supabase.instance.client
          .from('devices')
          .select('sn')
          .eq('sn', inverterSn)
          .limit(1);
      return data.isNotEmpty;
    } catch (e) {
      debugPrint('檢查設備是否存在失敗: $e');
      return false;
    }
  }

  void _showDeviceExistsDialog() {
    showDialog(
      context: context,
      builder: (dialogCtx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: _kAccentAmber.withValues(alpha: 0.45), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: _kAccentAmber),
              SizedBox(width: 8),
              Text('設備已存在', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
            ],
          ),
          content: const Text(
            '此逆變器序號已經存在！\n請重新確認是否掃描或輸入正確。',
            style: TextStyle(color: Colors.white70, height: 1.5, fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('我知道了', style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool> _registerDeviceToCloud(String inverterSn, String dtuSn) async {
    try {
      final SupabaseClient supabase = Supabase.instance.client;
      final User? user = supabase.auth.currentUser;
      if (user == null) return false;

      await supabase.from('devices').upsert({
        'user_id': user.id,
        'sn': inverterSn,
        'dtu_sn': dtuSn,
        'name': '儲能主機_$inverterSn',
        'address': '尚未設定',
        'electricity_tariff': '一般累進表燈(住商)',
        'is_online': false,
        'tou_settings': {
          'isSeasonModeEnabled': false,
          'summerStartMonth': 6,
          'summerEndMonth': 9,
          'winterSlot0': {'state': 1, 'start': '00:00', 'end': '00:00'},
          'winterSlot1': {'state': 1, 'start': '00:00', 'end': '00:00'},
          'summerSlot0': {'state': 1, 'start': '00:00', 'end': '00:00'},
          'summerSlot1': {'state': 1, 'start': '00:00', 'end': '00:00'},
        },
        'notification_settings': {
          'grid_off': true,
          'battery_full': true,
          'battery_low': true,
          'load_full': true,
          'load_overload': true,
        },
        'alert_states': {
          'is_grid_off': false,
          'is_battery_full': false,
          'is_battery_low': false,
          'is_load_full': false,
          'is_load_overload': false,
        },
      }, onConflict: 'sn');

      return true;
    } catch (e) {
      debugPrint('設備註冊失敗: $e');
      return false;
    }
  }

  Future<bool> _configureW410sViaUDP(String ip, String inverterSn) async {
    RawDatagramSocket? udpSocket;
    StreamSubscription<RawSocketEvent>? subscription;

    try {
      final InternetAddress dtuAddress = InternetAddress(ip);
      final List<String> ipParts = ip.split('.');
      if (ipParts.length == 4) {
        ipParts[3] = '255';
      }
      final InternetAddress broadcastAddress = InternetAddress(ipParts.join('.'));

      udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      udpSocket.readEventsEnabled = true;
      udpSocket.broadcastEnabled = true;

      final List<String> receiveBuffer = [];

            subscription = udpSocket.listen(
        (RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            while (true) {
              final Datagram? datagram = udpSocket?.receive();
              if (datagram == null) break;
              final String resp = utf8.decode(datagram.data, allowMalformed: true);
              receiveBuffer.add(resp);
            }
          }
        },
        onError: (Object err) {
          debugPrint('⚠️ [UDP 配網非同步提示]: $err');
        },
        cancelOnError: false,
      );


      Future<void> sendAT(String cmd, {bool expectOk = true, InternetAddress? targetIp}) async {
        receiveBuffer.clear();
        final InternetAddress target = targetIp ?? dtuAddress;
        udpSocket!.send(utf8.encode(cmd), target, 48899);

        int elapsed = 0;
        bool isSuccess = false;

        while (elapsed < 3000) {
          await Future.delayed(const Duration(milliseconds: 100));
          elapsed += 100;

          if (receiveBuffer.isNotEmpty) {
            if (!expectOk || receiveBuffer.any((msg) => msg.contains('+OK'))) {
              isSuccess = true;
              break;
            }
          }
        }

        if (!isSuccess) {
          if (receiveBuffer.isEmpty) {
            throw Exception('指令逾時無回應 ($cmd)');
          } else {
            throw Exception('指令執行失敗或未包含 +OK: ${receiveBuffer.join(" | ")}');
          }
        }
      }

      setState(() => _provisioningStatusText = '正在喚醒 DTU 設定模式...');
      for (int i = 0; i < 3; i++) {
        udpSocket.send(utf8.encode('WWW.USR.CN'), broadcastAddress, 48899);
        await Future.delayed(const Duration(milliseconds: 300));
      }
      await Future.delayed(const Duration(milliseconds: 1500));

      setState(() => _provisioningStatusText = '正在寫入雲端加密連線參數...');
      await sendAT('AT+MQTTEN=ON\r\n');
      await sendAT('AT+MQTTVER=4\r\n');
      await sendAT('AT+MQTTCID=$inverterSn\r\n');
      await sendAT('AT+MQTTSER=vb6a817a.ala.eu-central-1.emqxsl.com,8883\r\n');
      await sendAT('AT+MQTTAUTH=ON\r\n');
      await sendAT('AT+MQTTUSER=FTESS\r\n');
      await sendAT('AT+MQTTPSW=84268760\r\n');
      await sendAT('AT+MQTTSSL=ON,2,0\r\n');

      setState(() => _provisioningStatusText = '正在綁定逆變器資料傳輸 Topic...');
      await sendAT('AT+MQTTPUB=1,ON,inverter/telemetry/$inverterSn,0,1,0,OFF,1\r\n');
      await sendAT('AT+MQTTSUB=1,ON,inverter/command/$inverterSn,0,0,&#44,1\r\n');

      setState(() => _provisioningStatusText = '設定完成，正在重啟 DTU...');
      await sendAT('AT+Z\r\n', expectOk: false);

      return true;
    } catch (e) {
      debugPrint('配置失敗: $e');
      throw Exception('與 DTU 通訊失敗 ($e)');
    } finally {
      await subscription?.cancel();
      udpSocket?.close();
    }
  }

  Future<void> _startProvisioningFlow() async {
    if (kIsWeb) {
      _showSnackBar('請使用手機 App 或 Windows 配網工具執行區網 UDP 寫入', bgColor: Colors.orange.shade800);
      return;
    }

    final String ip = _dtuIpController.text.trim();
    final String inverterSn = _inverterSnController.text.trim();
    final String dtuSn = _dtuSnController.text.trim();

    if (ip.isEmpty || inverterSn.isEmpty || dtuSn.isEmpty) {
      _showSnackBar('請確認 DTU 的 IP 位址與兩組設備序號皆已填寫', bgColor: Colors.orange.shade800);
      return;
    }

    // 🎯 對齊 Windows 版：提交前嚴格執行 14 碼逆變器序號檢核
    if (!_validateInverterSnLength(inverterSn)) {
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _currentStep = 1;
      _provisioningProgress = 0.1;
      _provisioningStatusText = '正在檢查設備序號是否重複...';
    });

    final bool isExist = await _checkIfDeviceExists(inverterSn);
    if (isExist) {
      setState(() {
        _currentStep = 0;
        _provisioningProgress = 0.0;
      });
      _showDeviceExistsDialog();
      return;
    }

    try {
      setState(() {
        _provisioningProgress = 0.3;
        _provisioningStatusText = 'Step 1: DTU 設定中...';
      });

      await _configureW410sViaUDP(ip, inverterSn);

      setState(() {
        _provisioningProgress = 0.8;
        _provisioningStatusText = 'Step 2: 雲端設備註冊中...';
      });

      final bool isRegistered = await _registerDeviceToCloud(inverterSn, dtuSn);
      if (!isRegistered) throw Exception('資料庫註冊失敗，請檢查手機網路連線');

      setState(() {
        _provisioningProgress = 1.0;
        _provisioningStatusText = '配置完成，設備已完成註冊。';
      });

      _showFinalSuccessDialog(inverterSn);
    } catch (e) {
      _showSnackBar('配網失敗: $e', bgColor: Colors.redAccent);
      setState(() {
        _currentStep = 0;
        _provisioningProgress = 0.0;
      });
    }
  }

  void _showFinalSuccessDialog(String inverterSn) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: AlertDialog(
          backgroundColor: const Color(0xFF141B24).withValues(alpha: 0.94),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: _kAccentTeal.withValues(alpha: 0.45), width: 1.2),
          ),
          title: const Row(
            children: [
              Icon(Icons.rocket_launch_rounded, color: _kAccentTeal),
              SizedBox(width: 8),
              Text('DTU 配置完成', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('已成功寫入參數並完成雲端註冊！', style: TextStyle(color: Colors.white70, fontSize: 13.5)),
              const SizedBox(height: 14),
              const Text('已綁定設備上報 Topic:', style: TextStyle(color: _kAccentTeal, fontSize: 12.5, fontWeight: FontWeight.bold)),
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _kAccentTeal.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: _kAccentTeal.withValues(alpha: 0.30)),
                ),
                child: Text(
                  'inverter/telemetry/$inverterSn',
                  style: const TextStyle(color: _kAccentTeal, fontSize: 12.5, fontFamily: 'monospace', fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          actions: [
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: _kAccentAmber,
                side: BorderSide(color: _kAccentAmber.withValues(alpha: 0.6)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () => _openSpecificDtuWebPage(_dtuIpController.text.trim()),
              child: const Text('前往 DTU 網頁', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _kPrimaryBtnTeal,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () {
                Navigator.pop(dialogCtx);
                Navigator.pop(context);
              },
              child: const Text('完成並返回', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
            ),
          ],
        ),
      ),
    );
  }

  // ==========================================
  // 🎨 UI 建構（曜石黑風格 ＋ 窄版/寬版自適應佈局）
  // ==========================================
  InputDecoration _obsidianInputDecoration({
    required String label,
    String? hint,
    required IconData prefixIcon,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: const TextStyle(color: Colors.white60, fontSize: 13),
      hintStyle: const TextStyle(color: Colors.white30, fontSize: 12.5),
      contentPadding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
      filled: true,
      fillColor: _kInputFillBg,
      prefixIcon: Icon(prefixIcon, color: _kAccentTeal, size: 20),
      suffixIcon: suffixIcon,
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

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.light,
          title: const Text('IFS儲能系統新增 / 註冊', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          backgroundColor: _kAppBarBg.withValues(alpha: 0.92),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 17, color: Colors.white),
            onPressed: () => Navigator.pop(context),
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
          child: SafeArea(
            child: Column(
              children: [
                // 頂部雙步驟進度條
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                  decoration: BoxDecoration(
                    color: _kAppBarBg.withValues(alpha: 0.65),
                    border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08))),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _buildStepIndicator(0, '1. 設備參數', _currentStep == 0),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        child: Icon(Icons.chevron_right_rounded, color: Colors.white30, size: 18),
                      ),
                      _buildStepIndicator(1, '2. 自動配置', _currentStep == 1),
                    ],
                  ),
                ),

                // 主內容區（寬螢幕最大 680px 置中對齊，支援窄版與寬版手機）
                Expanded(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: Padding(
                        padding: const EdgeInsets.all(16.0),
                        child: IndexedStack(
                          index: _currentStep,
                          children: [
                            _buildInputConfig(),
                            _buildStepProvisioningStatus(),
                          ],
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
    );
  }

  Widget _buildStepIndicator(int stepIndex, String title, bool isActive) {
    final bool isPassed = _currentStep > stepIndex;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isActive ? _kAccentTeal : (isPassed ? _kAccentGreen : Colors.white24),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          title,
          style: TextStyle(
            fontSize: 12.5,
            color: isActive ? _kAccentTeal : (isPassed ? Colors.white70 : Colors.white38),
            fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _buildInputConfig() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool isCompactHeight = constraints.maxHeight < 540;

        final List<Widget> topFormWidgets = [
          // 頂部註冊說明與本機 Wi-Fi IP 狀態列
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: _kAccentTeal.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _kAccentTeal.withValues(alpha: 0.28)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.info_outline_rounded, size: 16, color: _kAccentTeal),
                    const SizedBox(width: 6),
                    const Text(
                      '設備註冊說明',
                      style: TextStyle(color: _kAccentTeal, fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    const Icon(Icons.wifi_rounded, size: 13.5, color: Colors.white54),
                    const SizedBox(width: 4),
                    Text(
                      '本機IP: $_localIpAddress',
                      style: const TextStyle(fontSize: 11.5, color: Colors.white70, fontWeight: FontWeight.w600),
                    ),
                    InkWell(
                      onTap: _fetchLocalIpAddress,
                      borderRadius: BorderRadius.circular(10),
                      child: const Padding(
                        padding: EdgeInsets.only(left: 5, top: 2, bottom: 2),
                        child: Icon(Icons.refresh_rounded, size: 14, color: _kAccentTeal),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                const Text(
                  '請確認手機 IP 與 DTU 位於相同網段，並輸入「逆變器序號」、「DTU序號」進行註冊。',
                  style: TextStyle(color: Colors.white70, fontSize: 11.5, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Step 1: 逆變器序號 (嚴格 14 碼檢核)
          TextField(
            controller: _inverterSnController,
            focusNode: _inverterSnFocusNode,
            textInputAction: TextInputAction.next,
            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
            cursorColor: _kAccentTeal,
            onSubmitted: (value) {
              if (_validateInverterSnLength(value.trim())) {
                _dtuSnFocusNode.requestFocus();
              }
            },
            decoration: _obsidianInputDecoration(
              label: 'Step 1: 輸入或掃描逆變器序號 (SN)',
              prefixIcon: Icons.solar_power_rounded,
              suffixIcon: IconButton(
                tooltip: '開啟相機掃描條碼',
                icon: const Icon(Icons.qr_code_scanner_rounded, color: _kAccentTeal, size: 21),
                onPressed: () => _scanQRCode(_inverterSnController),
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Step 2: DTU 序號
          TextField(
            controller: _dtuSnController,
            focusNode: _dtuSnFocusNode,
            textInputAction: TextInputAction.next,
            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
            cursorColor: _kAccentTeal,
            decoration: _obsidianInputDecoration(
              label: 'Step 2: 輸入或掃描 DTU 序號 (SN)',
              prefixIcon: Icons.qr_code_2_rounded,
              suffixIcon: IconButton(
                tooltip: '開啟相機掃描條碼',
                icon: const Icon(Icons.qr_code_scanner_rounded, color: _kAccentTeal, size: 21),
                onPressed: () => _scanQRCode(_dtuSnController),
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Step 3: DTU IP (可手動輸入或由下方區網搜尋自動帶入)
          TextField(
            controller: _dtuIpController,
            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
            cursorColor: _kAccentTeal,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (val) {
              final String trimmed = val.trim();
              if (_selectedDtuIp != null && _selectedDtuIp != trimmed) {
                setState(() => _selectedDtuIp = null);
              }
            },
            decoration: _obsidianInputDecoration(
              label: 'Step 3: DTU IP (手機與 DTU 需在同一網段)',
              hint: '請輸入 DTU IP 或由下方搜尋清單點選',
              prefixIcon: Icons.router_rounded,
            ),
          ),
          const SizedBox(height: 12),

          // DTU 同網段搜尋工具列（對齊 Windows 版）
          Row(
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: _kAccentTeal,
                  side: BorderSide(color: _kAccentTeal.withValues(alpha: 0.75)),
                  backgroundColor: _kAccentTeal.withValues(alpha: 0.08),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                ),
                onPressed: _isSearchingDtus ? null : _searchLanDtus,
                icon: _isSearchingDtus
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(color: _kAccentTeal, strokeWidth: 2),
                      )
                    : const Icon(Icons.radar_rounded, size: 17),
                label: Text(
                  _isSearchingDtus ? '搜尋中...' : '搜尋DTU模組',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _isSearchingDtus
                      ? '正在發送區網廣播掃描設備...'
                      : (_discoveredDtus.isNotEmpty
                          ? '找到 ${_discoveredDtus.length} 台 DTU（點擊項目自動帶入 IP）'
                          : (_hasSearchedOnce ? '未搜尋到 DTU，請確認同網段連線' : '點擊按鈕掃描同網段內的 DTU')),
                  style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ];

        final Widget submitButton = ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: _kPrimaryBtnTeal,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            elevation: 0,
          ),
          onPressed: _startProvisioningFlow,
          child: const Text('設備新增註冊', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        );

        // 當鍵盤彈出或小尺寸手機高度不足時，自動轉為平滑捲動佈局防溢位
        if (isCompactHeight) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...topFormWidgets,
                      SizedBox(
                        height: 175,
                        child: _buildDiscoveredDtuListContainer(),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              submitButton,
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...topFormWidgets,
            Expanded(child: _buildDiscoveredDtuListContainer()),
            const SizedBox(height: 14),
            submitButton,
          ],
        );
      },
    );
  }

  Widget _buildDiscoveredDtuListContainer() {
    return Container(
      decoration: _obsidianCardDecoration(radius: 14),
      child: _buildDiscoveredDtuListBody(),
    );
  }

  Widget _buildDiscoveredDtuListBody() {
    if (_isSearchingDtus && _discoveredDtus.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(color: _kAccentTeal, strokeWidth: 2.3),
            ),
            SizedBox(height: 10),
            Text('正在搜尋同網段中的 DTU 模組...', style: TextStyle(color: Colors.white54, fontSize: 12)),
          ],
        ),
      );
    }

    if (_discoveredDtus.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _hasSearchedOnce ? Icons.search_off_rounded : Icons.lan_outlined,
                color: Colors.white24,
                size: 22,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _hasSearchedOnce
                      ? '未搜尋到 DTU 模組，請確認手機 Wi-Fi 與 DTU 位於相同網段'
                      : '尚未執行搜尋，請點擊上方「搜尋DTU模組」按鈕',
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(10),
      itemCount: _discoveredDtus.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final DiscoveredDtuItem dtu = _discoveredDtus[index];
        final bool isSelected = _selectedDtuIp == dtu.ip;

        final List<String> subInfoParts = [];
        if (dtu.model.isNotEmpty) subInfoParts.add('模組: ${dtu.model}');
        if (dtu.mac.isNotEmpty) subInfoParts.add('MAC: ${dtu.mac}');
        if (dtu.version.isNotEmpty) subInfoParts.add('韌體: ${dtu.version}');
        final String subInfoText = subInfoParts.join('  •  ');

        return Material(
          color: isSelected
              ? _kAccentTeal.withValues(alpha: 0.13)
              : _kInputFillBg.withValues(alpha: 0.78),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
            side: BorderSide(
              color: isSelected ? _kAccentTeal : Colors.white.withValues(alpha: 0.10),
              width: isSelected ? 1.3 : 1.0,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: () {
              setState(() {
                _selectedDtuIp = dtu.ip;
                _dtuIpController.text = dtu.ip;
              });
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        isSelected ? Icons.check_circle_rounded : Icons.router_rounded,
                        color: isSelected ? _kAccentTeal : Colors.white54,
                        size: 19,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                dtu.ip,
                                style: TextStyle(
                                  color: isSelected ? _kAccentTeal : Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  fontFamily: 'monospace',
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (dtu.isConnectionOk != null) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: (dtu.isConnectionOk! ? _kAccentGreen : _kAccentRed)
                                      .withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: (dtu.isConnectionOk! ? _kAccentGreen : _kAccentRed)
                                        .withValues(alpha: 0.55),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  dtu.isConnectionOk! ? '連線正常' : '無法連線',
                                  style: TextStyle(
                                    color: dtu.isConnectionOk! ? _kAccentGreen : _kAccentRed,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (!isSelected)
                        const Text(
                          '點擊選取',
                          style: TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                    ],
                  ),
                  if (subInfoText.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Padding(
                      padding: const EdgeInsets.only(left: 29),
                      child: Text(
                        subInfoText,
                        style: const TextStyle(color: Colors.white54, fontSize: 11, height: 1.3),
                      ),
                    ),
                  ],
                  // 選取後展開操作列（使用 Wrap 自適應手機窄版與摺疊機寬版，絕不破版）
                  if (isSelected) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.only(left: 29),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: BorderSide(color: Colors.white.withValues(alpha: 0.28)),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
                            ),
                            onPressed: () => _openSpecificDtuWebPage(dtu.ip),
                            icon: const Icon(Icons.open_in_browser_rounded, size: 14, color: _kAccentAmber),
                            label: const Text('開啟設定頁', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                          ),
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _kPrimaryBtnTeal,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
                            ),
                            onPressed: dtu.isTesting ? null : () => _testListItemDtuConnection(dtu),
                            icon: dtu.isTesting
                                ? const SizedBox(
                                    width: 13,
                                    height: 13,
                                    child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                  )
                                : const Icon(Icons.network_check_rounded, size: 14),
                            label: Text(
                              dtu.isTesting ? '測試中...' : '測試DTU連線',
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStepProvisioningStatus() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: 120,
                height: 120,
                child: CircularProgressIndicator(
                  value: _provisioningProgress,
                  strokeWidth: 8,
                  backgroundColor: Colors.white10,
                  valueColor: const AlwaysStoppedAnimation<Color>(_kAccentTeal),
                ),
              ),
              Text(
                '${(_provisioningProgress * 100).toInt()} %',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),
          Text(
            _provisioningStatusText,
            style: const TextStyle(color: _kAccentTeal, fontSize: 14, fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
