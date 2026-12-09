import 'dart:convert'; 
import 'dart:async'; 
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart'; 
import 'package:universal_html/html.dart' as html; 
import 'package:flutter/foundation.dart'; 
import 'package:mqtt_client/mqtt_client.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../utils/mqtt_factory.dart';

import 'device_list_screen.dart'; 
import 'dashboard/inner_dashboard.dart'; 
import '../main.dart'; 
import '../utils/audit_logger.dart';
import 'profile_screen.dart'; 
import '../widgets/web_session_timeout_listener.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dtu_connection_status_dialog.dart';


class WebAdminScreen extends StatefulWidget {
  const WebAdminScreen({super.key});

  @override
  State<WebAdminScreen> createState() => _WebAdminScreenState();
}

class _WebAdminScreenState extends State<WebAdminScreen> {
  int _selectedIndex = 0;
  String? _selectedDeviceDbId;
  bool _selectedDeviceIsOnline = false;
  String _selectedDeviceName = '';
  String _selectedDeviceSn = '';

  bool _isAdmin = false;
  bool _isRoot = false; 
  String _userRole = '一般使用者';
  String _nickname = '使用者'; 
  String? _avatarUrl;

  Timer? _loginTimer;
  DateTime? _loginTime;
  String _loginDurationStr = '00:00:00';
  String _currentTimeStr = ''; 
  String _appVersion = '讀取中...';

  RealtimeChannel? _profileChannel; 

  @override
  void initState() {
    super.initState();
    
    final now = DateTime.now();
    _currentTimeStr = "${now.year}/${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}";

    _initPackageInfo();
    _fetchUserProfile(); 
    _initLoginTimer(); 
    _setupProfileSubscription(); 

    if (GlobalDeviceState.deviceId != null) {
      _selectedDeviceDbId = GlobalDeviceState.deviceId;
      _selectedDeviceIsOnline = GlobalDeviceState.isOnline;
      _selectedDeviceName = GlobalDeviceState.customName;
      _selectedDeviceSn = GlobalDeviceState.sn;
    }
  }

  Future<void> _initPackageInfo() async {
    try {
      final PackageInfo info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() {
          _appVersion = 'v${info.version} (Build ${info.buildNumber})'; 
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _appVersion = '版本讀取失敗';
        });
      }
    }
  }

  void _setupProfileSubscription() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _profileChannel = Supabase.instance.client
        .channel('public:profiles:id=eq.${user.id}')
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'profiles',
          filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq, 
              column: 'id', 
              value: user.id),
          callback: (payload) {
            if (mounted) {
              final newRole = payload.newRecord['role'] ?? '一般使用者';
              setState(() {
                _userRole = newRole;
                _isAdmin = _userRole.contains('系統管理員') || _userRole == 'admin';
                _isRoot = _userRole == '系統管理員(root)';
                final fetchedUrl = payload.newRecord['avatar_url'];
                _avatarUrl = fetchedUrl != null ? '$fetchedUrl?v=${DateTime.now().millisecondsSinceEpoch}' : null;
                _nickname = payload.newRecord['nickname'] ?? '使用者';

                if (!_isAdmin && _selectedIndex == 2) {
                  _selectedIndex = 0;
                }
              });
            }
          },
        )
        .subscribe();
  }

  void _initLoginTimer() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user?.lastSignInAt != null) {
      _loginTime = DateTime.parse(user!.lastSignInAt!).toLocal();
    } else {
      _loginTime = DateTime.now();
    }

    _loginTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final now = DateTime.now();
      final timeStr = "${now.year}/${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}";

      if (_loginTime != null && mounted) {
        final diff = now.difference(_loginTime!);
        final h = diff.inHours.toString().padLeft(2, '0');
        final m = (diff.inMinutes % 60).toString().padLeft(2, '0');
        final s = (diff.inSeconds % 60).toString().padLeft(2, '0');
        setState(() {
          _loginDurationStr = '$h:$m:$s';
          _currentTimeStr = timeStr; 
        });
      }
    });
  }

  Future<void> _fetchUserProfile() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final data = await Supabase.instance.client
          .from('profiles')
          .select('role, avatar_url, nickname') 
          .eq('id', user.id)
          .maybeSingle();
      if (data != null && mounted) {
        setState(() {
          _userRole = data['role'] ?? '一般使用者';
          _isAdmin = _userRole.contains('系統管理員') || _userRole == 'admin';
          _isRoot = _userRole == '系統管理員(root)'; 
          final fetchedUrl = data['avatar_url'];
          _avatarUrl = fetchedUrl != null ? '$fetchedUrl?v=${DateTime.now().millisecondsSinceEpoch}' : null;
          _nickname = data['nickname'] ?? '使用者';
        });
      }
    } catch(e) {
      debugPrint('讀取使用者資料失敗: $e');
    }
  }

  Future<void> _handleLogout() async {
    GlobalDeviceState.clear();
    await logUserAction('登出', details: '使用者自 網頁版管理平台 登出');
    await Supabase.instance.client.auth.signOut();
    if (mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (context) => const RootScreen()),
        (route) => false,
      );
    }
  }

  @override
  void dispose() {
    _loginTimer?.cancel(); 
    _profileChannel?.unsubscribe(); 
    // 🎯 已移除舊版 GlobalDeviceState.needsNarrowPush 呼叫，消除編譯錯誤
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String userEmail = Supabase.instance.client.auth.currentUser?.email ?? '使用者帳號';

    return Scaffold(
      body: Stack(
        children: [
          Positioned(
            left: 250,
            top: 0,
            bottom: 0,
            right: 0,
            child: Container(
              color: (_selectedIndex == 1 || _selectedIndex == 2 || _selectedIndex == 3) ? Colors.white : Colors.grey.shade100, 
              child: _buildRightPanelContent(), 
            ),
          ),
          
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 250,
            child: Container(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black, Colors.teal],
                ),
                boxShadow: [
                  BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 20, offset: const Offset(8, 0)),
                ],
              ),
              child: Column(
                children: [
                  const SizedBox(height: 40),
                  const Text('FTESS Home', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.normal)),
                  const SizedBox(height: 4),
                  Text(_appVersion, style: const TextStyle(color: Colors.tealAccent, fontSize: 11, letterSpacing: 0.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 32),
                  
                  ListTile(
                    leading: Icon(Icons.dashboard, color: _selectedIndex == 0 ? Colors.tealAccent : Colors.white),
                    title: Text('設備列表', style: TextStyle(color: _selectedIndex == 0 ? Colors.tealAccent : Colors.white)),
                    selected: _selectedIndex == 0,
                    selectedTileColor: Colors.white.withValues(alpha: 0.15),
                    onTap: () {
                      setState(() { 
                        _selectedIndex = 0; 
                        _selectedDeviceDbId = null; 
                        GlobalDeviceState.clear(); 
                      });
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.apps_rounded, color: _selectedIndex == 1 ? Colors.tealAccent : Colors.white),
                    title: Text('系統功能', style: TextStyle(color: _selectedIndex == 1 ? Colors.tealAccent : Colors.white)),
                    selected: _selectedIndex == 1,
                    selectedTileColor: Colors.white.withValues(alpha: 0.15),
                    onTap: () {
                      setState(() { _selectedIndex = 1; });
                    },
                  ),
                  if (_isAdmin)
                    ListTile(
                      leading: Icon(Icons.settings_applications_rounded, color: _selectedIndex == 2 ? Colors.tealAccent : Colors.white),
                      title: Text('進階功能', style: TextStyle(color: _selectedIndex == 2 ? Colors.tealAccent : Colors.white)),
                      selected: _selectedIndex == 2,
                      selectedTileColor: Colors.white.withValues(alpha: 0.15),
                      onTap: () {
                        setState(() { _selectedIndex = 2; });
                      },
                    ),
                  const Spacer(), 
                  const Divider(color: Colors.white24, height: 1),
                  
                  Material(
                    color: _selectedIndex == 3 ? Colors.white.withValues(alpha: 0.15) : Colors.transparent,
                    child: PopupMenuButton<String>(
                      offset: const Offset(0, -160),
                      position: PopupMenuPosition.over,
                      color: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      onSelected: (value) async {
                        if (value == 'profile') {
                          setState(() {
                            _selectedIndex = 3; 
                            _selectedDeviceDbId = null;
                            GlobalDeviceState.clear();
                          });
                        } else if (value == 'idle_timeout') {
                          _showIdleTimeoutSettingsDialog();
                        } else if (value == 'logout') {
                          await _handleLogout();
                        }
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: 'profile',
                          child: Row(
                            children: [
                              Icon(Icons.person_rounded, color: Colors.teal, size: 20),
                              SizedBox(width: 8),
                              Text('關於我', style: TextStyle(fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'idle_timeout',
                          child: Row(
                            children: [
                              Icon(Icons.timer_outlined, color: Colors.amber, size: 20),
                              SizedBox(width: 8),
                              Text('閒置逾時設定', style: TextStyle(fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                        const PopupMenuDivider(),
                        const PopupMenuItem(
                          value: 'logout',
                          child: Row(
                            children: [
                              Icon(Icons.logout_rounded, color: Colors.redAccent, size: 20),
                              SizedBox(width: 8),
                              Text('登出系統', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 16,
                              backgroundColor: Colors.white24,
                              backgroundImage: _avatarUrl != null ? NetworkImage(_avatarUrl!) : null,
                              child: _avatarUrl == null ? const Icon(Icons.person, size: 20, color: Colors.white) : null,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(userEmail, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis),
                                  const SizedBox(height: 4),
                                  Text(_userRole, style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                  const SizedBox(height: 2),
                                  Text('已登入時間: $_loginDurationStr', style: const TextStyle(color: Colors.tealAccent, fontSize: 10)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  const Divider(color: Colors.white24, height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      _currentTimeStr,
                      style: const TextStyle(
                        color: Colors.white54, 
                        fontSize: 11, 
                        letterSpacing: 1.5,
                        fontFamily: 'Courier', 
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRightPanelContent() {
    if (_selectedIndex == 3) {
      return Navigator(
        key: const ValueKey('web_profile_nav'),
        onGenerateRoute: (settings) => MaterialPageRoute(
          builder: (context) => ProfileScreen(
            nickname: _nickname,
            accountType: _userRole,
            userEmail: Supabase.instance.client.auth.currentUser?.email ?? '',
            avatarUrl: _avatarUrl,
            onLogout: _handleLogout,
            onProfileDataChanged: _fetchUserProfile, 
          ),
        ),
      );
    }
    if (_selectedIndex == 2 && _isAdmin) {
      return _buildAdvancedFeaturesView(); 
    }
    if (_selectedIndex == 1) {
      return _buildSystemSettingsView(); 
    }

    if (_selectedDeviceDbId != null) {
      // 🎯 使用局部 Navigator 包裝逆變器儀表板，讓網頁版點擊「電價方案」或「時間電價排程」時，
      // 頁面也只會在右側區域內開啟，不會覆蓋左側的深色管理選單！
      return Navigator(
        key: ValueKey('web_nav_$_selectedDeviceDbId'),
        onGenerateRoute: (settings) {
          return MaterialPageRoute(
            builder: (context) => InnerDashboardNavigation(
              customInverterName: _selectedDeviceName,
              isInverterOnline: _selectedDeviceIsOnline,
              deviceDbId: _selectedDeviceDbId!,
              inverterSn: _selectedDeviceSn, 
              accountType: _userRole, 
            ),
          );
        },
      );
    } else {
      return DeviceListScreen(
        accountType: _userRole, 
        onSelectedInverterChanged: (String deviceDbId, bool isOnline, String customName, String sn) {
          setState(() {
            _selectedDeviceDbId = deviceDbId;
            _selectedDeviceIsOnline = isOnline;
            _selectedDeviceName = customName;
            _selectedDeviceSn = sn;
          });
        },
      );
    }
  }

  Widget _buildSystemSettingsView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(40.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('系統功能', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Colors.black87)),
          const SizedBox(height: 40),
          
          Wrap(
            spacing: 24, 
            runSpacing: 24, 
            children: [
              _buildSettingCard(
                title: '系統紀錄',
                subtitle: '匯出指定時段的設備運作數據',
                icon: Icons.history_edu_rounded,
                color: Colors.purple,
                onTap: () => _showExportLogsDialog(),
              ),
              ValueListenableBuilder<int>(
                valueListenable: WebSessionTimeoutListener.timeoutMinutesNotifier,
                builder: (context, currentMinutes, _) {
                  final bool isPresentationMode = currentMinutes <= 0;
                  // 🎯 靜態展示模式顯示綠色 (Colors.teal)，一般計時模式顯示橘色 (Colors.orange.shade800)
                  // 💡 若想固定單一顏色，直接將下方 accentColor 改為 Colors.teal 或 Colors.orange.shade800 即可
                  final Color accentColor = isPresentationMode ? Colors.teal : Colors.orange.shade800;

                  return _buildSettingCard(
                    title: '閒置逾時設定',
                    subtitle: '自訂未操作自動登出時間',
                    statusText: '目前：${WebSessionTimeoutListener.formatTimeoutLabel(currentMinutes)}',
                    statusColor: accentColor,
                    icon: isPresentationMode ? Icons.tv_rounded : Icons.timer_outlined,
                    color: accentColor,
                    onTap: () => _showIdleTimeoutSettingsDialog(),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedFeaturesView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(40.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('進階功能', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Colors.black87)),
          const SizedBox(height: 40),
          
          Wrap(
            spacing: 24, 
            runSpacing: 24, 
            children: [
              _buildSettingCard(
                title: '使用者操作紀錄',
                subtitle: '查詢全站使用者的操作紀錄',
                icon: Icons.manage_search_rounded,
                color: Colors.indigo,
                onTap: () => _showAuditLogsDialog(),
              ),
              if (_isRoot)
                _buildSettingCard(
                  title: '管理員權限',
                  subtitle: '指派或撤銷系統管理員身分',
                  icon: Icons.admin_panel_settings_rounded,
                  color: Colors.blueAccent,
                  onTap: () => _showAdminPromotionDialog(),
                ),
              _buildSettingCard(
                title: '全域公告',
                subtitle: '發送重要官方通知及管理歷史資訊',
                icon: Icons.campaign_rounded,
                color: Colors.orange,
                onTap: () => _showGlobalPushDialog(),
              ),
              _buildSettingCard(
                title: '遠端偵錯',
                subtitle: '逆變器遠端指令發送與回傳結果檢視',
                icon: Icons.terminal_rounded,
                color: Colors.teal,
                onTap: () => _showRemoteDiagnosticsDialog(),
              ),
              _buildSettingCard(
                title: 'DTU連線狀態',
                subtitle: '檢視所有DTU連線狀態與心跳訊號',
                icon: Icons.hub_rounded,
                color: Colors.cyan.shade700,
                onTap: () => _showDtuConnectionStatusDialog(),
              ),
              if (_isRoot)
                _buildSettingCard(
                  title: '設備所有權強制移轉',
                  subtitle: '強制轉移指定設備之所有權',
                  icon: Icons.gavel_rounded,
                  color: Colors.redAccent,
                  onTap: () => _showForceTransferDialog(),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSettingCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    String? statusText,
    Color? statusColor,
  }) {
    return Container(
      width: 300,
      constraints: const BoxConstraints(minHeight: 212), // 🎯 統一卡片高度，確保單行與雙行說明卡片大小完全一致
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08), 
            blurRadius: 15, 
            offset: const Offset(0, 5), 
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent, 
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, size: 32, color: color),
                ),
                const SizedBox(height: 24),
                Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.black87)),
                const SizedBox(height: 8),
                Text(subtitle, style: const TextStyle(fontSize: 13, color: Colors.black54, height: 1.5)),
                if (statusText != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    statusText,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: statusColor ?? Colors.teal,
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showAuditLogsDialog() {
    final TextEditingController emailFilterController = TextEditingController();
    bool isLoading = true;
    bool isDownloading = false;
    List<dynamic> logs = [];
    bool isInitialized = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          
          Future<void> loadData() async {
            setDialogState(() => isLoading = true);
            try {
              var query = Supabase.instance.client
                  .from('user_activity_logs')
                  .select();

              final filterText = emailFilterController.text.trim();
              if (filterText.isNotEmpty) {
                query = query.ilike('user_email', '%$filterText%');
              }

              final data = await query.order('created_at', ascending: false).limit(1000);
              
              if (dialogContext.mounted) {
                setDialogState(() {
                  logs = data;
                  isLoading = false;
                });
              }
            } catch (e) {
              debugPrint('讀取日誌失敗: $e');
              if (dialogContext.mounted) {
                setDialogState(() => isLoading = false);
              }
            }
          }

          if (!isInitialized) {
            isInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              loadData();
            });
          }

          return AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                const Icon(Icons.manage_search_rounded, color: Colors.indigo, size: 28),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('使用者操作紀錄', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18))
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    elevation: 0,
                  ),
                  onPressed: isDownloading || logs.isEmpty ? null : () async {
                    setDialogState(() => isDownloading = true);
                    try {
                      List<String> headers = ['時間', '使用者帳號', '操作類型', '詳細內容'];
                      List<String> csvRows = [headers.join(',')];

                      for (var log in logs) {
                        final DateTime time = DateTime.parse(log['created_at']).toLocal();
                        final String timeStr = "${time.year}/${time.month.toString().padLeft(2,'0')}/${time.day.toString().padLeft(2,'0')} ${time.hour.toString().padLeft(2,'0')}:${time.minute.toString().padLeft(2,'0')}";
                        
                        String details = log['details']?.toString().replaceAll('"', '""') ?? '';
                        if (details.contains(',')) details = '"$details"';

                        csvRows.add([
                          timeStr,
                          log['user_email'],
                          log['action'],
                          details
                        ].join(','));
                      }

                      String csvContent = '\uFEFF${csvRows.join('\n')}'; 
                      final bytes = utf8.encode(csvContent);

                      if (kIsWeb) {
                        html.AnchorElement(href: html.Url.createObjectUrlFromBlob(html.Blob([bytes])))
                          ..setAttribute("download", "FTESS_系統操作紀錄.csv")
                          ..click();
                      }

                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✅ 操作紀錄已成功匯出！'), backgroundColor: Colors.teal));
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('匯出失敗: $e'), backgroundColor: Colors.redAccent));
                      }
                    } finally {
                      if (dialogContext.mounted) {
                        setDialogState(() => isDownloading = false);
                      }
                    }
                  },
                  icon: isDownloading 
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Icon(Icons.download_rounded, size: 16, color: Colors.white),
                  label: const Text('匯出 CSV', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            content: SizedBox(
              width: 800,
              height: 500,
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: emailFilterController,
                          decoration: InputDecoration(
                            labelText: '搜尋條件',
                            hintText: '請輸入使用者帳號',
                            prefixIcon: const Icon(Icons.search, color: Colors.indigo),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Colors.indigo, width: 2)),
                            isDense: true,
                          ),
                          onSubmitted: (_) => loadData(), 
                        ),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.indigo,
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          elevation: 0,
                        ),
                        onPressed: () => loadData(),
                        child: const Text('搜尋', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: isLoading 
                      ? const Center(child: CircularProgressIndicator(color: Colors.indigo))
                      : logs.isEmpty
                        ? const Center(child: Text('查無任何操作紀錄', style: TextStyle(color: Colors.black54)))
                        : Container(
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.grey.shade300),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: ListView.separated(
                                itemCount: logs.length,
                                separatorBuilder: (context, index) => const Divider(height: 1, color: Colors.black12),
                                itemBuilder: (context, index) {
                                  final log = logs[index];
                                  final DateTime time = DateTime.parse(log['created_at']).toLocal();
                                  final String timeStr = "${time.year}/${time.month.toString().padLeft(2,'0')}/${time.day.toString().padLeft(2,'0')} ${time.hour.toString().padLeft(2,'0')}:${time.minute.toString().padLeft(2,'0')}";
                                  
                                  Color actionColor = Colors.grey;
                                  if (log['action'].toString().contains('登入') || log['action'].toString().contains('登出')) actionColor = Colors.teal;
                                  if (log['action'].toString().contains('設備') || log['action'].toString().contains('參數') || log['action'].toString().contains('電價')) actionColor = Colors.orange;
                                  if (log['action'].toString().contains('權限')) actionColor = Colors.blueAccent;
                                  if (log['action'].toString().contains('刪除') || log['action'].toString().contains('強制移轉')) actionColor = Colors.redAccent;

                                  return ListTile(
                                    tileColor: index.isEven ? Colors.white : Colors.grey.shade50,
                                    leading: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: actionColor.withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: actionColor.withValues(alpha: 0.5)),
                                      ),
                                      child: Text(log['action'], style: TextStyle(color: actionColor, fontSize: 12, fontWeight: FontWeight.bold)),
                                    ),
                                    title: Text(log['user_email'], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                    subtitle: Text(log['details'] ?? '', style: const TextStyle(color: Colors.black87, fontSize: 13)),
                                    trailing: Text(timeStr, style: const TextStyle(color: Colors.black54, fontSize: 12)),
                                  );
                                },
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('關閉', style: TextStyle(color: Colors.grey)),
              ),
            ],
          );
        }
      ),
    );
  }

  void _showAdminPromotionDialog() {
    final TextEditingController emailController = TextEditingController();
    bool isProcessing = false;
    bool isLoadingList = true;
    List<Map<String, dynamic>> adminList = [];
    bool isInitialized = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          
          Future<void> loadAdmins() async {
            setDialogState(() => isLoadingList = true);
            try {
              final res = await Supabase.instance.client.rpc('get_admin_users');
              if (dialogContext.mounted) {
                setDialogState(() {
                  adminList = List<Map<String, dynamic>>.from(res);
                  isLoadingList = false;
                });
              }
            } catch (e) {
              debugPrint('讀取管理員清單失敗: $e');
              if (dialogContext.mounted) setDialogState(() => isLoadingList = false);
            }
          }

          if (!isInitialized) {
            isInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              loadAdmins();
            });
          }

          Future<void> changeAdminRole(bool makeAdmin, {String? targetEmail}) async {
            final email = targetEmail ?? emailController.text.trim();
            if (email.isEmpty) {
              ScaffoldMessenger.of(context).clearSnackBars(); 
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('請輸入欲設定的帳號信箱'), backgroundColor: Colors.orange));
              return;
            }

            if (!makeAdmin) {
              final confirm = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  title: const Text('撤銷權限確認', style: TextStyle(fontWeight: FontWeight.bold)),
                  content: Text('確定要將 $email 降級為一般使用者嗎？\n對方將立即失去全系統設備的檢視與操作權限。', style: const TextStyle(height: 1.5)),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消', style: TextStyle(color: Colors.grey))),
                    TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('確定', style: TextStyle(color: Colors.red))),
                  ],
                )
              );
              if (confirm != true) return;
            }

            setDialogState(() => isProcessing = true);

            try {
              final rpcName = makeAdmin ? 'promote_to_admin_by_email' : 'demote_from_admin_by_email';
              final response = await Supabase.instance.client.rpc(
                rpcName,
                params: {'target_email': email},
              );

              if (!dialogContext.mounted || !context.mounted) return;

              if (response['success'] == true) {
                await logUserAction(
                  '權限變動', 
                  details: '將帳號 $email ${makeAdmin ? '升級為系統管理員' : '降級為一般使用者'}'
                );
                
                emailController.clear();
                await loadAdmins(); 
                
                if (!dialogContext.mounted || !context.mounted) return;
                ScaffoldMessenger.of(context).clearSnackBars(); 
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(response['message']), backgroundColor: Colors.teal));
              } else {
                ScaffoldMessenger.of(context).clearSnackBars(); 
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(response['message']), backgroundColor: Colors.redAccent));
              }
            } catch (e) {
              if (dialogContext.mounted && context.mounted) {
                ScaffoldMessenger.of(context).clearSnackBars(); 
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('發生錯誤: $e'), backgroundColor: Colors.redAccent));
              }
            } finally {
              if (dialogContext.mounted) setDialogState(() => isProcessing = false);
            }
          }

          return AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Row(
              children: [
                Icon(Icons.admin_panel_settings_rounded, color: Colors.blueAccent, size: 28),
                SizedBox(width: 8),
                Text('管理員權限', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              ],
            ),
            content: SizedBox(
              width: 550, 
              height: 500, 
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Colors.blueAccent.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(12)),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.info_outline_rounded, color: Colors.blueAccent, size: 20),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text('升級權限，該帳號將獲得系統管理員權限；若撤銷權限，該帳號將恢復一般使用者權限。', style: TextStyle(fontSize: 12, color: Colors.blueAccent, height: 1.5)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: emailController,
                          keyboardType: TextInputType.emailAddress,
                          decoration: InputDecoration(
                            labelText: '輸入欲設定的帳號 (電子郵件)',
                            hintText: 'example@email.com',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Colors.blueAccent, width: 2)),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.blueAccent,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          elevation: 0,
                        ),
                        onPressed: isProcessing ? null : () => changeAdminRole(true),
                        icon: isProcessing 
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                          : const Icon(Icons.add_moderator_rounded, size: 16, color: Colors.white),
                        label: const Text('升級權限', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Divider(height: 1, color: Colors.black12),
                  const SizedBox(height: 16),
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('系統管理員列表', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.black87)),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: isLoadingList 
                      ? const Center(child: CircularProgressIndicator(color: Colors.blueAccent))
                      : adminList.isEmpty
                        ? const Center(child: Text('目前無其他系統管理員', style: TextStyle(color: Colors.black38)))
                        : Container(
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.grey.shade300),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: ListView.separated(
                                padding: EdgeInsets.zero,
                                itemCount: adminList.length,
                                separatorBuilder: (context, index) => const Divider(height: 1, color: Colors.black12),
                                itemBuilder: (context, index) {
                                  final admin = adminList[index];
                                  return ListTile(
                                    tileColor: index.isEven ? Colors.white : Colors.grey.shade50,
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                    leading: CircleAvatar(
                                      backgroundColor: Colors.blueAccent.withValues(alpha: 0.1),
                                      child: const Icon(Icons.admin_panel_settings_rounded, color: Colors.blueAccent, size: 20),
                                    ),
                                    title: Text(admin['email'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                    subtitle: Padding(
                                      padding: const EdgeInsets.only(top: 4.0),
                                      child: Text(admin['role'] ?? '系統管理員', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                                    ),
                                    trailing: TextButton.icon(
                                      icon: const Icon(Icons.remove_moderator_rounded, size: 16),
                                      label: const Text('撤銷權限', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                                      style: TextButton.styleFrom(
                                        foregroundColor: Colors.redAccent,
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                        backgroundColor: Colors.redAccent.withValues(alpha: 0.1),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                      ),
                                      onPressed: isProcessing ? null : () => changeAdminRole(false, targetEmail: admin['email']),
                                    ),
                                  );
                                }
                              )
                            )
                          )
                  )
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isProcessing ? null : () => Navigator.pop(dialogContext),
                child: const Text('關閉', style: TextStyle(color: Colors.grey)),
              ),
            ],
          );
        }
      ),
    );
  }

  void _showGlobalPushDialog() {
    final TextEditingController titleController = TextEditingController();
    final TextEditingController bodyController = TextEditingController();
    bool isSending = false;
    bool isLoadingList = true;
    List<Map<String, dynamic>> broadcasts = [];
    bool isInitialized = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {

          Future<void> loadBroadcasts() async {
            setDialogState(() => isLoadingList = true);
            try {
              final data = await Supabase.instance.client
                  .from('system_broadcasts')
                  .select()
                  .order('created_at', ascending: false);
              if (dialogContext.mounted) {
                setDialogState(() {
                  broadcasts = List<Map<String, dynamic>>.from(data);
                  isLoadingList = false;
                });
              }
            } catch (e) {
              debugPrint('讀取公告失敗: $e');
              if (dialogContext.mounted) setDialogState(() => isLoadingList = false);
            }
          }

          if (!isInitialized) {
            isInitialized = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              loadBroadcasts();
            });
          }

          Future<void> deleteBroadcast(String id) async {
            final confirm = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                title: const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
                    SizedBox(width: 8),
                    Text('刪除公告確認', style: TextStyle(fontWeight: FontWeight.bold)),
                  ],
                ),
                content: const Text('確定要刪除這筆公告嗎？\n刪除後，所有使用者端將不再顯示此筆公告。', style: TextStyle(height: 1.5)),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消', style: TextStyle(color: Colors.grey))),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, elevation: 0),
                    onPressed: () => Navigator.pop(context, true), 
                    child: const Text('確定', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))
                  ),
                ]
              )
            );

            if (confirm == true) {
              setDialogState(() => isLoadingList = true);
              try {
                await Supabase.instance.client.from('system_broadcasts').delete().eq('id', id);
                await loadBroadcasts(); 
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✅ 公告已成功刪除'), backgroundColor: Colors.teal));
                }
              } catch (e) {
                debugPrint('刪除公告失敗: $e');
                setDialogState(() => isLoadingList = false);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('刪除失敗: $e'), backgroundColor: Colors.redAccent));
                }
              }
            }
          }

          return AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Row(
              children: [
                Icon(Icons.campaign_rounded, color: Colors.orange, size: 28),
                SizedBox(width: 8),
                Text('全域公告', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              ],
            ),
            content: SizedBox(
              width: 550,  
              height: 600, 
              child: Column(
                children: [
                  TextField(
                    controller: titleController,
                    decoration: InputDecoration(
                      labelText: '公告標題',
                      hintText: '請輸入公告標題',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Colors.orange, width: 2)),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: bodyController,
                    maxLines: 4,
                    decoration: InputDecoration(
                      labelText: '公告內容',
                      hintText: '請輸入欲發佈的內容',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Colors.orange, width: 2)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.orange,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        elevation: 0,
                      ),
                      onPressed: isSending ? null : () async {
                        final String title = titleController.text.trim();
                        final String message = bodyController.text.trim();

                        if (title.isEmpty || message.isEmpty) {
                          ScaffoldMessenger.of(context).clearSnackBars();
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('標題與內容不能為空'), backgroundColor: Colors.redAccent));
                          return;
                        }

                        setDialogState(() => isSending = true);

                        try {
                          await Supabase.instance.client.from('system_broadcasts').insert({
                            'title': title,
                            'message': message,
                          });

                          await Supabase.instance.client.functions.invoke(
                            'broadcast-notification', 
                            body: { 'title': title, 'body': message }
                          );
                          
                          await logUserAction('發送全域公告', details: '標題: $title');
                          
                          titleController.clear();
                          bodyController.clear();
                          await loadBroadcasts();

                          if (context.mounted) {
                            ScaffoldMessenger.of(context).clearSnackBars();
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('系統公告已成功發佈'), backgroundColor: Colors.teal));
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).clearSnackBars();
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('公告發送失敗: $e'), backgroundColor: Colors.redAccent));
                          }
                        } finally {
                          if (dialogContext.mounted) setDialogState(() => isSending = false);
                        }
                      },
                      icon: isSending 
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : const Icon(Icons.send_rounded, size: 16, color: Colors.white),
                      label: const Text('發送', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Divider(height: 1, color: Colors.black12),
                  const SizedBox(height: 16),
                  
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('歷史公告列表', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.black87)),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: isLoadingList 
                      ? const Center(child: CircularProgressIndicator(color: Colors.orange))
                      : broadcasts.isEmpty
                        ? const Center(child: Text('目前無任何公告紀錄', style: TextStyle(color: Colors.black38)))
                        : Container(
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.grey.shade300),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: ListView.separated(
                                padding: EdgeInsets.zero,
                                itemCount: broadcasts.length,
                                separatorBuilder: (context, index) => const Divider(height: 1, color: Colors.black12),
                                itemBuilder: (context, index) {
                                  final b = broadcasts[index];
                                  final time = DateTime.parse(b['created_at'].toString()).toLocal();
                                  final timeStr = "${time.year}/${time.month.toString().padLeft(2,'0')}/${time.day.toString().padLeft(2,'0')} ${time.hour.toString().padLeft(2,'0')}:${time.minute.toString().padLeft(2,'0')}";
                                  
                                  return ListTile(
                                    onTap: () {
                                      titleController.text = b['title'] ?? '';
                                      bodyController.text = b['message'] ?? '';
                                    },
                                    tileColor: index.isEven ? Colors.white : Colors.grey.shade50,
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                    title: Text(b['title'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                    subtitle: Padding(
                                      padding: const EdgeInsets.only(top: 4.0),
                                      child: Text(b['message'] ?? '', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: Colors.black54)),
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(timeStr, style: const TextStyle(fontSize: 11, color: Colors.black45)),
                                        const SizedBox(width: 8),
                                        IconButton(
                                          icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent, size: 20),
                                          onPressed: () => deleteBroadcast(b['id'].toString()),
                                          tooltip: '刪除此公告',
                                        )
                                      ]
                                    )
                                  );
                                }
                              )
                            )
                          )
                  )
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('關閉', style: TextStyle(color: Colors.grey)),
              ),
            ],
          );
        }
      ),
    );
  }

  void _showForceTransferDialog() {
    TextEditingController? snController;
    final TextEditingController emailController = TextEditingController();
    bool isProcessing = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Row(
              children: [
                Icon(Icons.warning_rounded, color: Colors.redAccent, size: 28),
                SizedBox(width: 8),
                Text('設備所有權強制移轉', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.redAccent)),
              ],
            ),
            content: SizedBox(
              width: 450,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '警告：此操作將無條件立即轉移指定設備之所有權至新帳號，並強制清除該設備的所有歷史分享紀錄。請謹慎操作！', 
                    style: TextStyle(fontSize: 13, color: Colors.redAccent, height: 1.5, fontWeight: FontWeight.bold)
                  ),
                  const SizedBox(height: 20),
                  
                  Autocomplete<String>(
                    optionsBuilder: (TextEditingValue textEditingValue) async {
                      if (textEditingValue.text.isEmpty) return const Iterable<String>.empty();
                      try {
                        final res = await Supabase.instance.client
                            .from('devices')
                            .select('sn')
                            .ilike('sn', '%${textEditingValue.text}%')
                            .limit(10);
                        return (res as List).map((e) => e['sn'].toString());
                      } catch (e) {
                        return const Iterable<String>.empty();
                      }
                    },
                    fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
                      snController = controller; 
                      return TextField(
                        controller: controller,
                        focusNode: focusNode,
                        decoration: InputDecoration(
                          labelText: '逆變器序號 (SN)',
                          hintText: '請輸入逆變器序號',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Colors.redAccent, width: 2)),
                        ),
                      );
                    },
                    optionsViewBuilder: (context, onSelected, options) {
                      return Align(
                        alignment: Alignment.topLeft,
                        child: Material(
                          elevation: 4,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 200, maxWidth: 418), 
                            child: ListView.builder(
                              padding: EdgeInsets.zero,
                              shrinkWrap: true,
                              itemCount: options.length,
                              itemBuilder: (BuildContext context, int index) {
                                final String option = options.elementAt(index);
                                return InkWell(
                                  onTap: () => onSelected(option),
                                  child: Padding(
                                    padding: const EdgeInsets.all(16.0),
                                    child: Text(option, style: const TextStyle(fontWeight: FontWeight.bold)),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                  
                  TextField(
                    controller: emailController,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: '接收者帳號 (電子郵件)',
                      hintText: '請輸入接收者的註冊信箱',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Colors.redAccent, width: 2)),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isProcessing ? null : () => Navigator.pop(dialogContext),
                child: const Text('取消', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  elevation: 0,
                ),
                onPressed: isProcessing ? null : () async {
                  final targetSn = snController?.text.trim() ?? '';
                  final targetEmail = emailController.text.trim();
                  
                  if (targetSn.isEmpty || targetEmail.isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('序號與接收者帳號均不得為空'), backgroundColor: Colors.orange));
                    return;
                  }

                  setDialogState(() => isProcessing = true);

                  try {
                    final deviceData = await Supabase.instance.client
                        .from('devices')
                        .select('id')
                        .eq('sn', targetSn)
                        .maybeSingle();

                    if (!dialogContext.mounted || !context.mounted) return; 

                    if (deviceData == null) {
                       ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('查無此設備序號，請重新確認'), backgroundColor: Colors.redAccent));
                       setDialogState(() => isProcessing = false);
                       return;
                    }

                    final int deviceId = deviceData['id'];

                    final response = await Supabase.instance.client.rpc(
                      'force_transfer_device_ownership',
                      params: {
                        'p_device_id': deviceId, 
                        'p_target_email': targetEmail
                      },
                    );

                    if (!dialogContext.mounted || !context.mounted) return; 

                    if (response['success'] == true) {
                      await logUserAction(
                        '強制移轉設備', 
                        details: '將設備 (SN: $targetSn) 強制移轉給 $targetEmail'
                      );
                      if (!dialogContext.mounted || !context.mounted) return;
                      Navigator.pop(dialogContext);
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(response['message'] ?? '設備移轉成功！'), backgroundColor: Colors.teal));
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(response['message'] ?? '設備移轉失敗'), backgroundColor: Colors.redAccent));
                      setDialogState(() => isProcessing = false);
                    }
                  } catch (e) {
                    if (dialogContext.mounted && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('發生錯誤: $e'), backgroundColor: Colors.redAccent));
                      setDialogState(() => isProcessing = false);
                    }
                  }
                },
                child: isProcessing 
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Text('強制移轉', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              )
            ],
          );
        }
      ),
    );
  }

// 🎯 自訂網頁版「逾時未操作時間 / 靜態展示模式」設定視窗
  void _showIdleTimeoutSettingsDialog() {
    const List<int> presetMinutes = [5, 15, 30, 60, 240, 0]; // 0 代表永不逾時(展示模式)
    final int initialVal = WebSessionTimeoutListener.timeoutMinutesNotifier.value;
    final bool isInitialCustom = !presetMinutes.contains(initialVal);

    int selectedOption = isInitialCustom ? -1 : initialVal; // -1 代表自訂分鐘數
    final TextEditingController customMinutesController = TextEditingController(
      text: isInitialCustom ? initialVal.toString() : '120',
    );

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          Widget buildOptionChip(int value, String label, {IconData? icon}) {
            final bool isSelected = selectedOption == value;
            return ChoiceChip(
              avatar: icon != null
                  ? Icon(icon, size: 16, color: isSelected ? Colors.white : Colors.teal)
                  : null,
              label: Text(
                label,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.black87,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  fontSize: 13,
                ),
              ),
              selected: isSelected,
              selectedColor: Colors.teal,
              backgroundColor: Colors.grey.shade100,
              showCheckmark: false,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: isSelected ? Colors.teal : Colors.grey.shade300),
              ),
              onSelected: (_) {
                setDialogState(() {
                  selectedOption = value;
                });
              },
            );
          }

          return AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Row(
              children: [
                Icon(Icons.timer_outlined, color: Colors.teal, size: 26),
                SizedBox(width: 8),
                Text('閒置逾時未操作設定', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              ],
            ),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '請選擇無操作時的等待時間（長時間靜態展示時，建議選用「永不逾時」）：',
                    style: TextStyle(fontSize: 13, color: Colors.black54, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      buildOptionChip(5, '5 分鐘 (預設)'),
                      buildOptionChip(15, '15 分鐘'),
                      buildOptionChip(30, '30 分鐘'),
                      buildOptionChip(60, '1 小時'),
                      buildOptionChip(240, '4 小時'),
                      buildOptionChip(0, '永不逾時 (靜態展示模式)', icon: Icons.tv_rounded),
                      buildOptionChip(-1, '自訂時間', icon: Icons.edit_outlined),
                    ],
                  ),
                  if (selectedOption == -1) ...[
                    const SizedBox(height: 18),
                    TextField(
                      controller: customMinutesController,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: '自訂閒置分鐘 (1 ~ 1440 分鐘)',
                        hintText: '例：120 代表 2 小時',
                        suffixText: '分鐘',
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Colors.teal, width: 2),
                        ),
                      ),
                    ),
                  ],
                  if (selectedOption == 0) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.teal.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.teal.withValues(alpha: 0.3)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.info_outline_rounded, color: Colors.teal, size: 18),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '提醒您：開啟靜態展示模式後，系統將保持常駐登入，展示結束後請記得手動登出或調回預設時間。',
                              style: TextStyle(fontSize: 12, color: Colors.teal, height: 1.4),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.teal,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  elevation: 0,
                ),
                onPressed: () async {
                  int targetMinutes = selectedOption;
                  if (selectedOption == -1) {
                    final int? parsed = int.tryParse(customMinutesController.text.trim());
                    if (parsed == null || parsed < 1 || parsed > 1440) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('請輸入 1 至 1440 之間的有效分鐘數'),
                          backgroundColor: Colors.orange,
                        ),
                      );
                      return;
                    }
                    targetMinutes = parsed;
                  }

                  await WebSessionTimeoutListener.setTimeoutMinutes(targetMinutes);
                  final String label = WebSessionTimeoutListener.formatTimeoutLabel(targetMinutes);
                  await logUserAction('變更閒置逾時設定', details: '設定網頁閒置時間為：$label');

                  if (!dialogContext.mounted || !mounted) return;
                  Navigator.pop(dialogContext);
                  ScaffoldMessenger.of(context).clearSnackBars();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('✅ 已將閒置逾時時間設定為：$label'),
                      backgroundColor: Colors.teal,
                    ),
                  );
                },
                child: const Text('儲存設定', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );
  }


  void _showExportLogsDialog() {
    DateTime startDate = DateTime.now().subtract(const Duration(days: 7));
    DateTime endDate = DateTime.now();
    bool isDownloading = false;
    TextEditingController? snController;
    DateTime? earliestDataDate; 

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Row(
              children: [
                Icon(Icons.history_edu_rounded, color: Colors.purple, size: 28),
                SizedBox(width: 8),
                Text('匯出系統紀錄', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              ],
            ),
            content: SizedBox(
              width: 450,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Autocomplete<String>(
                    optionsBuilder: (TextEditingValue textEditingValue) async {
                      if (textEditingValue.text.isEmpty) return const Iterable<String>.empty();
                      try {
                        if (_isAdmin) {
                          final res = await Supabase.instance.client
                              .from('devices')
                              .select('sn')
                              .ilike('sn', '%${textEditingValue.text}%')
                              .limit(10);
                          return (res as List).map((e) => e['sn'].toString());
                        } else {
                          final res = await Supabase.instance.client.rpc('get_accessible_devices');
                          return (res as List)
                              .map((e) => e['sn'].toString())
                              .where((sn) => sn.toLowerCase().contains(textEditingValue.text.toLowerCase()))
                              .take(10);
                        }
                      } catch (e) {
                        return const Iterable<String>.empty();
                      }
                    },
                    onSelected: (String selection) async {
                      try {
                        final earliestRes = await Supabase.instance.client
                            .from('telemetry_test')
                            .select('created_at')
                            .eq('device_id', selection)
                            .order('created_at', ascending: true)
                            .limit(1);
                            
                        if (earliestRes.isNotEmpty) {
                          String rawTime = earliestRes.first['created_at'].toString();
                          if (rawTime.length >= 19) {
                            setDialogState(() { earliestDataDate = DateTime.parse(rawTime.substring(0, 19)); });
                          }
                        }
                      } catch(e) {
                         debugPrint('查詢最早日期失敗');
                      }
                    },
                    fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
                      snController = controller; 
                      focusNode.addListener(() async {
                         if (!focusNode.hasFocus && controller.text.isNotEmpty) {
                            try {
                              final earliestRes = await Supabase.instance.client
                                  .from('telemetry_test')
                                  .select('created_at')
                                  .eq('device_id', controller.text)
                                  .order('created_at', ascending: true)
                                  .limit(1);
                                  
                              if (earliestRes.isNotEmpty) {
                                String rawTime = earliestRes.first['created_at'].toString();
                                if (rawTime.length >= 19) {
                                  setDialogState(() { earliestDataDate = DateTime.parse(rawTime.substring(0, 19)); });
                                }
                              }
                            } catch(e) {
                              debugPrint('焦點離開時查詢最早日期失敗: $e');
                            }
                         }
                      });

                      return TextField(
                        controller: controller,
                        focusNode: focusNode,
                        decoration: InputDecoration(
                          labelText: '逆變器序號 (SN)',
                          hintText: '請輸入逆變器序號',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Colors.purple, width: 2)),
                        ),
                      );
                    },
                    optionsViewBuilder: (context, onSelected, options) {
                      return Align(
                        alignment: Alignment.topLeft,
                        child: Material(
                          elevation: 4,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 200, maxWidth: 418), 
                            child: ListView.builder(
                              padding: EdgeInsets.zero,
                              shrinkWrap: true,
                              itemCount: options.length,
                              itemBuilder: (BuildContext context, int index) {
                                final String option = options.elementAt(index);
                                return InkWell(
                                  onTap: () => onSelected(option),
                                  child: Padding(
                                    padding: const EdgeInsets.all(16.0),
                                    child: Text(option, style: const TextStyle(fontWeight: FontWeight.bold)),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                  
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () async {
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: startDate,
                              firstDate: earliestDataDate ?? DateTime(2020),
                              lastDate: endDate,
                            );
                            if (picked != null) setDialogState(() => startDate = picked);
                          },
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: '起始日期',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: Text('${startDate.year}/${startDate.month}/${startDate.day}', style: const TextStyle(fontSize: 14)),
                          ),
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12.0),
                        child: Icon(Icons.arrow_forward_rounded, color: Colors.black38, size: 16),
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: () async {
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: endDate,
                              firstDate: startDate,
                              lastDate: DateTime.now(),
                            );
                            if (picked != null) setDialogState(() => endDate = picked);
                          },
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: '結束日期',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: Text('${endDate.year}/${endDate.month}/${endDate.day}', style: const TextStyle(fontSize: 14)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.table_chart_rounded, color: Colors.green, size: 20),
                        SizedBox(width: 8),
                        Text('匯出格式：.CSV', style: TextStyle(color: Colors.black87, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isDownloading ? null : () => Navigator.pop(dialogContext),
                child: const Text('取消', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.purple,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  elevation: 0,
                ),
                onPressed: isDownloading ? null : () async {
                  final targetSn = snController?.text.trim() ?? '';
                  if (targetSn.isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('請輸入逆變器序號'), backgroundColor: Colors.redAccent));
                    return;
                  }

                  setDialogState(() => isDownloading = true);

                  try {
                    if (!_isAdmin) {
                      final check = await Supabase.instance.client.rpc('get_accessible_devices');
                      if (!context.mounted) return; 
                      
                      final allowedSns = (check as List).map((e) => e['sn'].toString()).toList();
                      if (!allowedSns.contains(targetSn)) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('權限不足，您只能匯出擁有的設備紀錄'), backgroundColor: Colors.redAccent));
                        setDialogState(() => isDownloading = false);
                        return;
                      }
                    }

                    final startDay = DateTime(startDate.year, startDate.month, startDate.day, 0, 0, 0);
                    final startIso = startDay.toIso8601String();
                    
                    final endDay = DateTime(endDate.year, endDate.month, endDate.day, 23, 59, 59);
                    final endIso = endDay.toIso8601String();

                    Future<List<dynamic>> fetchAllPages(String tableName, String selectFields) async {
                      List<dynamic> allData = [];
                      int offset = 0;
                      const int limitSize = 1000;
                      bool hasMore = true;

                      while (hasMore) {
                        final chunk = await Supabase.instance.client
                            .from(tableName)
                            .select(selectFields)
                            .eq('device_id', targetSn)
                            .gte('created_at', startIso)
                            .lte('created_at', endIso)
                            .order('created_at', ascending: true)
                            .range(offset, offset + limitSize - 1); 

                        allData.addAll(chunk);
                        if (chunk.length < limitSize) {
                          hasMore = false; 
                        } else {
                          offset += limitSize; 
                        }
                      }
                      return allData;
                    }

                    final testData = await fetchAllPages(
                      'telemetry_test', 
                      'created_at, battery_voltage, battery_capacity, battery_current, ac_in_v_r, ac_in_v_s, ac_in_freq, ac_out_v_r, ac_out_v_s'
                    );

                    final invPsData = await fetchAllPages(
                      'telemetry_inv_ps', 
                      'created_at, solar1_input_power, solar2_input_power, ac_in_total_active_power, ac_out_total_active_power, ac_out_power_percentage'
                    );

                    Map<String, Map<String, dynamic>> combined = {};

                    void mergeData(List<dynamic> rows) {
                      for (var row in rows) {
                        String timeStr = row['created_at'].toString();
                        if (timeStr.length >= 16) {
                          String key = timeStr.substring(0, 16);
                          if (!combined.containsKey(key)) combined[key] = {'created_at': timeStr};
                          combined[key]!.addAll(row);
                        }
                      }
                    }

                    mergeData(testData);
                    mergeData(invPsData);

                    if (!dialogContext.mounted || !context.mounted) return;

                    if (combined.isEmpty) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('該區間無任何運作紀錄'), backgroundColor: Colors.orange));
                      setDialogState(() => isDownloading = false);
                      return;
                    }

                    List<String> headers = [
                      '時間', '電池電壓(V)', '電池容量(%)', '電池電流(A)',
                      'L1市電電壓(V)', 'L2市電電壓(V)', '市電頻率(Hz)',
                      'L1輸出電壓(V)', 'L2輸出電壓(V)',
                      'PV1輸入功率(W)', 'PV2輸入功率(W)',
                      '市電總輸入功率(W)', '總輸出功率(W)', '負載量(%)'
                    ];
                    
                    List<String> csvRows = [headers.join(',')];
                    var sortedKeys = combined.keys.toList()..sort();
                    
                    Map<String, String> lastValues = {};

                    for (var key in sortedKeys) {
                      var row = combined[key]!;
                      
                      String getValue(String colName) {
                        if (row[colName] != null && row[colName].toString().isNotEmpty) {
                          lastValues[colName] = row[colName].toString();
                        }
                        return lastValues[colName] ?? '';
                      }

                      String formattedTime = key.replaceAll('T', ' ');

                      csvRows.add([
                        formattedTime,
                        getValue('battery_voltage'),
                        getValue('battery_capacity'),
                        getValue('battery_current'),
                        getValue('ac_in_v_r'),
                        getValue('ac_in_v_s'),
                        getValue('ac_in_freq'),
                        getValue('ac_out_v_r'),
                        getValue('ac_out_v_s'),
                        getValue('solar1_input_power'),
                        getValue('solar2_input_power'),
                        getValue('ac_in_total_active_power'),
                        getValue('ac_out_total_active_power'),
                        getValue('ac_out_power_percentage')
                      ].join(','));
                    }

                    String csvContent = '\uFEFF${csvRows.join('\n')}';
                    final bytes = utf8.encode(csvContent);

                    if (kIsWeb) {
                      html.AnchorElement(
                        href: html.Url.createObjectUrlFromBlob(html.Blob([bytes]))
                      )
                        ..setAttribute("download", "FTESS_系統紀錄_$targetSn.csv")
                        ..click();
                    } else {
                      final base64Str = base64Encode(bytes);
                      final url = Uri.parse('data:text/csv;charset=utf-8;base64,$base64Str');
                      try {
                        await launchUrl(url, webOnlyWindowName: '_blank');
                      } catch (e) {
                        debugPrint('開啟下載失敗: $e');
                      }
                    }

                    if (!dialogContext.mounted || !context.mounted) return;
                    Navigator.pop(dialogContext);

                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text('✅ 設備 $targetSn 的紀錄已成功下載！'), 
                      backgroundColor: Colors.teal,
                      duration: const Duration(seconds: 4),
                    ));

                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('匯出失敗: $e'), backgroundColor: Colors.redAccent));
                    }
                  } finally {
                    if (dialogContext.mounted) {
                      setDialogState(() => isDownloading = false);
                    }
                  }
                },
                child: isDownloading 
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Text('下載', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              )
            ],
          );
        }
      ),
    );
  }

  void _showRemoteDiagnosticsDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => RemoteDiagnosticsDialog(isAdmin: _isAdmin), 
    );
  }
  
  void _showDtuConnectionStatusDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const DtuConnectionStatusDialog(),
    );
  }

}

class RemoteDiagnosticsDialog extends StatefulWidget {
  final bool isAdmin;
  const RemoteDiagnosticsDialog({super.key, required this.isAdmin});

  @override
  State<RemoteDiagnosticsDialog> createState() => _RemoteDiagnosticsDialogState();
}

class _RemoteDiagnosticsDialogState extends State<RemoteDiagnosticsDialog> {
  TextEditingController? _snController;
  final TextEditingController _commandController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  String _selectedFormat = 'Plaintext';
  String? _connectedSn;
  bool _isConnecting = false;
  bool _isConnected = false;
  bool _isSending = false;

  bool _filterRoutine = true;
  DateTime? _lastManualSendTime;

  final List<String> _terminalLines = [];
  MqttClient? _mqttClient;

  StreamSubscription<AuthState>? _authStateSubscription;

  static const String _lastCmdPrefsKey = 'remote_diag_last_command';
  static const String _lastFmtPrefsKey = 'remote_diag_last_format';

  // 🎯 常用偵錯指令清單 (自動推斷型別，避免角括號在複製時遺失)
  static const _quickCommands = [
    {'label': '韌體版本 (VFWT)', 'cmd': '^P005VFWT', 'sendImmediately': true},
    {'label': '一般數據 (GS)', 'cmd': '^P003GS', 'sendImmediately': true},
    {'label': '功率狀態 (PS)', 'cmd': '^P003PS', 'sendImmediately': true},
    {'label': '電池設定 (BATS)', 'cmd': '^P005BATS', 'sendImmediately': true},
    {'label': '警告狀態 (WS)', 'cmd': '^P003WS', 'sendImmediately': true},
    {'label': '故障告警 (CFS)', 'cmd': '^P004CFS', 'sendImmediately': true},
    {'label': '查詢內部狀態 (INGS)', 'cmd': '^P005INGS', 'sendImmediately': true},
  ];

  @override
  void initState() {
    super.initState();
    _appendToTerminal('[系統] 等待輸入逆變器序號並建立連線...');
    _loadLastCommand();

    _authStateSubscription = Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.signedOut) {
        _mqttClient?.disconnect();
        if (mounted) {
          Navigator.of(context).pop();
        }
      }
    });
  }

  Future<void> _loadLastCommand() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedCmd = prefs.getString(_lastCmdPrefsKey);
      final savedFmt = prefs.getString(_lastFmtPrefsKey);
      if (!mounted) return;
      setState(() {
        if (savedFmt != null && (savedFmt == 'Plaintext' || savedFmt == 'Hex')) {
          _selectedFormat = savedFmt;
        }
        if (savedCmd != null && savedCmd.isNotEmpty) {
          _commandController.text = savedCmd;
        }
      });
    } catch (e) {
      debugPrint('讀取歷史偵錯指令失敗: $e');
    }
  }

  @override
  void dispose() {
    _authStateSubscription?.cancel();
    _commandController.dispose();
    _scrollController.dispose();
    _mqttClient?.disconnect();
    super.dispose();
  }

  void _appendToTerminal(String message) {
    if (!mounted) return;
    final now = DateTime.now();
    final timestamp = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
                      '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    setState(() {
      _terminalLines.add('$timestamp $message');
    });
    Future.delayed(const Duration(milliseconds: 100), () {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _connectToMqtt(String targetSn) async {
    if (targetSn.isEmpty) {
      _appendToTerminal('[系統] ⚠️ 請先輸入逆變器序號');
      return;
    }

    if (!widget.isAdmin) {
      try {
        final check = await Supabase.instance.client.rpc('get_accessible_devices');
        final allowedSns = (check as List).map((e) => e['sn'].toString()).toList();
        if (!allowedSns.contains(targetSn)) {
          _appendToTerminal('[系統] ❌ 權限不足，無法連線至非您擁有的設備');
          return;
        }
      } catch (e) {
        _appendToTerminal('[系統] ❌ 權限驗證失敗');
        return;
      }
    }

    if (_isConnected) {
      _mqttClient?.disconnect();
      setState(() => _isConnected = false);
    }

    setState(() {
      _isConnecting = true;
      _connectedSn = targetSn;
    });

    _appendToTerminal('[系統] 正在與設備「$targetSn」建立連線中...');

    final clientId = 'flutter_admin_${DateTime.now().millisecondsSinceEpoch}';

    _mqttClient = getMqttClient(clientId);

    _mqttClient!.logging(on: false);
    _mqttClient!.keepAlivePeriod = 60;

    final connMessage = MqttConnectMessage()
        .authenticateAs('FTESS', '84268760')
        .withClientIdentifier(clientId)
        .startClean();
    _mqttClient!.connectionMessage = connMessage;

    try {
      await _mqttClient!.connect();
      if (_mqttClient!.connectionStatus!.state == MqttConnectionState.connected) {
        final topic = 'inverter/telemetry/$targetSn';
        _mqttClient!.subscribe(topic, MqttQos.atMostOnce);

        setState(() {
          _isConnected = true;
          _isConnecting = false;
        });
        _appendToTerminal('[系統] ✅ 已成功連線至設備「$targetSn」');

        _mqttClient!.updates!.listen((List<MqttReceivedMessage<MqttMessage?>>? c) {
          final recMess = c![0].payload as MqttPublishMessage;
          final payloadString = String.fromCharCodes(recMess.payload.message);

          bool isRoutine = payloadString.startsWith('^D107') ||
                           payloadString.startsWith('^D050') ||
                           payloadString.startsWith('^D119') ||
                           payloadString.startsWith('^D092') ||
                           payloadString.startsWith('^D102') ||
                           payloadString.startsWith('^D008') ||
                           payloadString.startsWith('^D037');

          bool isInGracePeriod = false;
          if (_lastManualSendTime != null) {
            final diff = DateTime.now().difference(_lastManualSendTime!);
            if (diff.inMilliseconds < 2500) {
              isInGracePeriod = true;
            }
          }

          if (_filterRoutine && isRoutine && !isInGracePeriod) {
            return;
          }

          String prefix = (isRoutine && !isInGracePeriod) ? '[輪詢數據]' : '[指令回覆訊息]';
          _appendToTerminal('$prefix $payloadString');
        });
      }
    } catch (e) {
      _mqttClient?.disconnect();
      setState(() {
        _isConnecting = false;
        _isConnected = false;
      });
      _appendToTerminal('[系統] ❌ 設備連線失敗: $e');
    }
  }

  Future<void> _sendCommand() async {
    if (!_isConnected || _connectedSn == null) {
      _appendToTerminal('[系統] ⚠ 請先連線至逆變器，才能發送指令');
      return;
    }

    String cmd = _commandController.text.trim();
    if (cmd.isEmpty) return;

    final builder = MqttClientPayloadBuilder();

    if (_selectedFormat == 'Hex') {
      try {
        String cleanHex = cmd.replaceAll(RegExp(r'\s+'), '');
        if (cleanHex.length % 2 != 0) throw Exception('Hex 長度錯誤');

        List<int> bytes = [];
        for (int i = 0; i < cleanHex.length; i += 2) {
          bytes.add(int.parse(cleanHex.substring(i, i + 2), radix: 16));
        }
        String hexString = String.fromCharCodes(bytes);
        builder.addString(hexString);
      } catch (e) {
        _appendToTerminal('[系統] ❌ Hex 格式解析失敗，請確認內容是否為十六進位');
        return;
      }
    } else {
      String parsedCmd = cmd.replaceAll('<cr>', '\r').replaceAll('\\r', '\r');

      if (!parsedCmd.endsWith('\r')) {
        parsedCmd += '\r';
      }

      List<int> bytes = utf8.encode(parsedCmd);
      String safePayload = String.fromCharCodes(bytes);
      builder.addString(safePayload);
    }

    _appendToTerminal('[發送指令] $cmd');
    setState(() {
      _isSending = true;
      _lastManualSendTime = DateTime.now();
    });

    try {
      final commandTopic = 'inverter/command/$_connectedSn';
      _mqttClient!.publishMessage(commandTopic, MqttQos.atMostOnce, builder.payload!);

      _appendToTerminal('[系統] 📡 指令已發送，等待設備回傳...');

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastCmdPrefsKey, cmd);
      await prefs.setString(_lastFmtPrefsKey, _selectedFormat);
    } catch (e) {
      _appendToTerminal('[系統] ❌ 指令發送失敗: $e');
    } finally {
      if (mounted) {
        setState(() => _isSending = false);
      }
    }
  }

  void _onTapQuickCommand(String cmd, {bool sendImmediately = true}) {
    setState(() {
      _selectedFormat = 'Plaintext';
      _commandController.text = cmd;
      _commandController.selection = TextSelection.fromPosition(
        TextPosition(offset: cmd.length),
      );
    });

    if (_isConnected && !_isSending && sendImmediately) {
      _sendCommand();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Row(
        children: [
          Icon(Icons.terminal_rounded, color: Colors.teal, size: 28),
          SizedBox(width: 8),
          Text('遠端偵錯控制台', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
        ],
      ),
      content: SizedBox(
        width: 650,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Autocomplete<String>(
                    optionsBuilder: (TextEditingValue textEditingValue) async {
                      if (textEditingValue.text.isEmpty) return const Iterable<String>.empty();
                      try {
                        if (widget.isAdmin) {
                          final res = await Supabase.instance.client
                              .from('devices')
                              .select('sn')
                              .ilike('sn', '%${textEditingValue.text}%')
                              .limit(10);
                          return (res as List).map((e) => e['sn'].toString());
                        } else {
                          final res = await Supabase.instance.client.rpc('get_accessible_devices');
                          return (res as List)
                              .map((e) => e['sn'].toString())
                              .where((sn) => sn.toLowerCase().contains(textEditingValue.text.toLowerCase()))
                              .take(10);
                        }
                      } catch (e) {
                        return const Iterable<String>.empty();
                      }
                    },
                    onSelected: (String selection) {
                      _connectToMqtt(selection);
                    },
                    fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
                      _snController = controller;
                      return TextField(
                        controller: controller,
                        focusNode: focusNode,
                        enabled: !_isConnected && !_isConnecting,
                        decoration: InputDecoration(
                          labelText: '逆變器序號 (SN)',
                          hintText: '輸入並選擇以連線...',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Colors.teal, width: 2)),
                        ),
                        onSubmitted: (val) => _connectToMqtt(val),
                      );
                    },
                    optionsViewBuilder: (context, onSelected, options) {
                      return Align(
                        alignment: Alignment.topLeft,
                        child: Material(
                          elevation: 4,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 200, maxWidth: 300),
                            child: ListView.builder(
                              padding: EdgeInsets.zero,
                              shrinkWrap: true,
                              itemCount: options.length,
                              itemBuilder: (context, index) {
                                final option = options.elementAt(index);
                                return InkWell(
                                  onTap: () => onSelected(option),
                                  child: Padding(
                                    padding: const EdgeInsets.all(16.0),
                                    child: Text(option, style: const TextStyle(fontWeight: FontWeight.bold)),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isConnected ? Colors.redAccent : Colors.teal,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    elevation: 0,
                  ),
                  onPressed: _isConnecting ? null : () {
                    if (_isConnected) {
                      _mqttClient?.disconnect();
                      setState(() => _isConnected = false);
                      _appendToTerminal('[系統] 🛑 已手動中斷連線');
                    } else {
                      _connectToMqtt(_snController?.text.trim() ?? '');
                    }
                  },
                  icon: _isConnecting
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : Icon(_isConnected ? Icons.link_off_rounded : Icons.link_rounded, size: 18, color: Colors.white),
                  label: Text(_isConnected ? '斷開' : '連線', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                )
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _commandController,
                    enabled: _isConnected,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: '發送指令',
                      hintText: _selectedFormat == 'Hex' ? '例如: 5E 50 30...' : '例如: ^P003WS',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Colors.teal, width: 2)),
                      suffixIcon: _commandController.text.isNotEmpty
                          ? IconButton(
                              tooltip: '清空指令',
                              icon: const Icon(Icons.clear_rounded, size: 16, color: Colors.black38),
                              onPressed: !_isConnected
                                  ? null
                                  : () {
                                      _commandController.clear();
                                      setState(() {});
                                    },
                            )
                          : null,
                    ),
                    onSubmitted: (_) => _sendCommand(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 1,
                  child: DropdownButtonFormField<String>(
                    key: ValueKey(_selectedFormat),
                    initialValue: _selectedFormat,
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    items: ['Plaintext', 'Hex'].map((fmt) => DropdownMenuItem(value: fmt, child: Text(fmt, style: const TextStyle(fontSize: 13)))).toList(),
                    onChanged: (val) => setState(() => _selectedFormat = val!),
                  ),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.teal,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    elevation: 0,
                  ),
                  onPressed: (_isSending || !_isConnected) ? null : _sendCommand,
                  icon: _isSending
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : const Icon(Icons.send_rounded, size: 18, color: Colors.white),
                  label: const Text('發送', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                )
              ],
            ),

            const SizedBox(height: 10),

            // 🎯 常用指令快捷按鈕列
            const SizedBox(height: 16), // 與上方兩列間距統一為 16

            // 🎯 方案 A：採用 InputDecorator，呈現與上方欄位一致的左上角壓線標籤外框
            InputDecorator(
              decoration: InputDecoration(
                labelText: '快捷指令',
                labelStyle: const TextStyle(fontSize: 14),
                floatingLabelBehavior: FloatingLabelBehavior.always, // 強制讓標題固定浮在左上角壓線處
                isDense: true,
                contentPadding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Colors.black38, width: 1.0),
                ),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _quickCommands.map((item) {
                  final String label = item['label'] as String;
                  final String cmd = item['cmd'] as String;
                  final bool autoSend = (item['sendImmediately'] as bool?) ?? true;

                  return Tooltip(
                    message: _isConnected
                        ? (autoSend ? '點擊立即發送 $cmd' : '點擊帶入 $cmd')
                        : '點擊 $cmd（連線後可發送）',
                    child: ActionChip(
                      label: Text(
                        label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _isConnected ? Colors.teal.shade800 : Colors.black54,
                        ),
                      ),
                      backgroundColor: _isConnected
                          ? Colors.teal.withValues(alpha: 0.08)
                          : Colors.grey.shade50,
                      side: BorderSide(
                        color: _isConnected
                            ? Colors.teal.withValues(alpha: 0.35)
                            : Colors.grey.shade300,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                      visualDensity: const VisualDensity(horizontal: -2, vertical: -3),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                      onPressed: _isSending
                          ? null
                          : () => _onTapQuickCommand(cmd, sendImmediately: autoSend),
                    ),
                  );
                }).toList(),
              ),
            ),

            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SizedBox(
                  height: 24,
                  width: 24,
                  child: Checkbox(
                    value: _filterRoutine,
                    activeColor: Colors.teal,
                    onChanged: (val) => setState(() => _filterRoutine = val ?? true),
                  ),
                ),
                const SizedBox(width: 8),
                const Text('過濾背景輪詢數據 (僅顯示手動指令回覆)', style: TextStyle(fontSize: 12, color: Colors.black54)),
              ],
            ),
            const SizedBox(height: 8),

            Container(
              width: double.infinity,
              height: 300,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E1E),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.black87, width: 2),
              ),
              child: ListView.builder(
                controller: _scrollController,
                itemCount: _terminalLines.length,
                itemBuilder: (context, index) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4.0),
                    child: SelectableText(
                      _terminalLines[index],
                      style: const TextStyle(
                        fontFamily: 'Courier',
                        color: Colors.greenAccent,
                        fontSize: 13,
                        height: 1.4
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('關閉', style: TextStyle(color: Colors.grey)),
        ),
      ],
    );
  }
}