import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WebSessionTimeoutListener extends StatefulWidget {
  final Widget child;
  final Duration duration;
  final VoidCallback onTimeout;

  const WebSessionTimeoutListener({
    super.key,
    required this.child,
    required this.duration,
    required this.onTimeout,
  });

  // 🎯 本機儲存 Key 與全域即時狀態通知器 (0 = 永不逾時/展示模式，大於 0 = 閒置分鐘數)
  static const String _prefsKey = 'web_idle_timeout_minutes';
  static final ValueNotifier<int> timeoutMinutesNotifier = ValueNotifier<int>(5);
  static bool _isInitialized = false;

  // 讀取瀏覽器已儲存的逾時設定
  static Future<void> ensureInitialized({int fallbackMinutes = 5}) async {
    if (_isInitialized) return;
    _isInitialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey(_prefsKey)) {
        timeoutMinutesNotifier.value = prefs.getInt(_prefsKey) ?? fallbackMinutes;
      } else {
        timeoutMinutesNotifier.value = fallbackMinutes;
      }
    } catch (_) {
      timeoutMinutesNotifier.value = fallbackMinutes;
    }
  }

  // 更新並儲存自訂的逾時分鐘數 (傳入 0 代表永不自動登出)
  static Future<void> setTimeoutMinutes(int minutes) async {
    final int sanitized = minutes < 0 ? 0 : minutes;
    _isInitialized = true;
    timeoutMinutesNotifier.value = sanitized;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefsKey, sanitized);
    } catch (e) {
      debugPrint('儲存閒置逾時設定失敗: $e');
    }
  }

  // 格式化顯示目前的設定狀態文字
  static String formatTimeoutLabel(int minutes) {
    if (minutes <= 0) return '永不逾時 (靜態展示模式)';
    if (minutes >= 60 && minutes % 60 == 0) {
      return '${minutes ~/ 60} 小時 ($minutes 分鐘)';
    }
    return '$minutes 分鐘';
  }

  @override
  State<WebSessionTimeoutListener> createState() => _WebSessionTimeoutListenerState();
}

class _WebSessionTimeoutListenerState extends State<WebSessionTimeoutListener> {
  Timer? _idleTimer;
  Timer? _warningCountdownTimer;
  bool _isWarningDialogShowing = false;

  @override
  void initState() {
    super.initState();
    WebSessionTimeoutListener.timeoutMinutesNotifier.addListener(_onTimeoutSettingChanged);
    _initTimerFromPrefs();
  }

  Future<void> _initTimerFromPrefs() async {
    final int fallback = widget.duration.inMinutes > 0 ? widget.duration.inMinutes : 5;
    await WebSessionTimeoutListener.ensureInitialized(fallbackMinutes: fallback);
    if (mounted) {
      _startIdleTimer();
    }
  }

  void _onTimeoutSettingChanged() {
    if (!mounted) return;
    _startIdleTimer();
  }

  void _startIdleTimer() {
    // 只有網頁版才啟用閒置偵測
    if (!kIsWeb) return;

    // 如果警告對話框正在顯示，不重置計時器
    if (_isWarningDialogShowing) return;

    _idleTimer?.cancel();
    _warningCountdownTimer?.cancel();

    final int timeoutMinutes = WebSessionTimeoutListener.timeoutMinutesNotifier.value;

    // 🎯 若設定為 0 (永不逾時 / 靜態展示模式)，直接停止計時，不會跳出視窗也不會登出
    if (timeoutMinutes <= 0) return;

    _idleTimer = Timer(Duration(minutes: timeoutMinutes), _showTimeoutWarningDialog);
  }

  void _handleUserInteraction([_]) {
    _startIdleTimer();
  }

  void _showTimeoutWarningDialog() {
    if (!mounted || _isWarningDialogShowing) return;

    final int configuredMinutes = WebSessionTimeoutListener.timeoutMinutesNotifier.value;
    if (configuredMinutes <= 0) return;

    setState(() {
      _isWarningDialogShowing = true;
    });

    int remainingSeconds = 15;
    StateSetter? dialogSetState;

    _warningCountdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (remainingSeconds > 1) {
        remainingSeconds--;
        if (dialogSetState != null) {
          dialogSetState!(() {});
        }
      } else {
        timer.cancel();
        if (mounted && _isWarningDialogShowing) {
          Navigator.of(context).pop();
          setState(() {
            _isWarningDialogShowing = false;
          });
          widget.onTimeout();
        }
      }
    });

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            dialogSetState = setDialogState;

            return AlertDialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
                  SizedBox(width: 8),
                  Text('是否繼續使用？', style: TextStyle(fontWeight: FontWeight.bold)),
                ],
              ),
              content: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '您已閒置超過 $configuredMinutes 分鐘。\n\n若未進行任何操作，將在 '),
                    TextSpan(
                      text: '$remainingSeconds',
                      style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold, fontSize: 18),
                    ),
                    const TextSpan(text: ' 秒後自動登出確保資訊安全，請問是否繼續使用？'),
                  ],
                ),
                style: const TextStyle(height: 1.5, fontSize: 14),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    _warningCountdownTimer?.cancel();
                    Navigator.of(dialogContext).pop();
                    setState(() {
                      _isWarningDialogShowing = false;
                    });
                    widget.onTimeout();
                  },
                  child: const Text('立即登出', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.teal,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    elevation: 0,
                  ),
                  onPressed: () {
                    _warningCountdownTimer?.cancel();
                    Navigator.of(dialogContext).pop();
                    setState(() {
                      _isWarningDialogShowing = false;
                    });
                    _startIdleTimer();
                  },
                  child: const Text('繼續使用', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  void dispose() {
    WebSessionTimeoutListener.timeoutMinutesNotifier.removeListener(_onTimeoutSettingChanged);
    _idleTimer?.cancel();
    _warningCountdownTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) {
      return widget.child;
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handleUserInteraction,
      onPointerMove: _handleUserInteraction,
      onPointerUp: _handleUserInteraction,
      onPointerHover: _handleUserInteraction,
      onPointerSignal: _handleUserInteraction,
      child: widget.child,
    );
  }
}