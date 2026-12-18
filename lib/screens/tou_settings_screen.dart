import 'dart:async';
import 'dart:ui';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/audit_logger.dart';

typedef JsonMap = Map<String, dynamic>;

const Color _kBgTop = Color(0xFF0A0E14);
const Color _kBgBottom = Color(0xFF030406);
const Color _kAppBarBg = Color(0xFF0F141C);
const Color _kDarkCardBg = Color(0xFF1E2631);
const Color _kInputFillBg = Color(0xFF141A23);
const Color _kAccentTeal = Color(0xFF2DD4BF);
const Color _kPrimaryBtnTeal = Color(0xFF0D9488);
const Color _kAccentAmber = Color(0xFFFBBF24);
const Color _kAccentBlue = Color(0xFF60A5FA);
const Color _kSwitchHourGreen = Color(0xFF4ADE80);
const Color _kIdleTrackBg = Color(0xFF334155);
const double _kCardOpacity = 0.78;
const double _kCardBorderOpacity = 0.14;

// ==========================================
// 📊 1. 排程與台電電價雙圓角長條結構與精密小時尺
// ==========================================
class _TouTimelineSegment {
  final int startMin; // 0 ~ 1440
  final int endMin;   // 0 ~ 1440
  final int state;    // 0: 待機/關閉, 1: 充電, 2: 放電
  final int slotNum;  // 0: 未指定, 1: 時段1, 2: 時段2, 3: 重疊

  const _TouTimelineSegment({
    required this.startMin,
    required this.endMin,
    required this.state,
    required this.slotNum,
  });

  int get durationMin => endMin - startMin;

  Color get barColor {
    if (state == 1) return _kPrimaryBtnTeal;
    if (state == 2) return const Color(0xFFF59E0B);
    return _kIdleTrackBg;
  }

  // 👇 「充電」與「放電」字體顏色統一為純白 Colors.white
  Color get innerTextColor {
    if (state == 1 || state == 2) return Colors.white;
    return Colors.white54;
  }

  String get actionLabel {
    if (state == 1) return '充電';
    if (state == 2) return '放電';
    return '待機';
  }

  String get shortChar => state == 1 ? '充' : (state == 2 ? '放' : '');
}

enum _RefTariffTier { offPeak, halfPeak, peak, flat }

class _RefTariffSegment {
  final int startHour; // 0 ~ 24
  final int endHour;   // 0 ~ 24
  final _RefTariffTier tier;

  const _RefTariffSegment({
    required this.startHour,
    required this.endHour,
    required this.tier,
  });

  int get durationHours => endHour - startHour;

  String get label {
    switch (tier) {
      case _RefTariffTier.offPeak:
        return '離峰';
      case _RefTariffTier.halfPeak:
        return '半尖峰';
      case _RefTariffTier.peak:
        return '尖峰';
      case _RefTariffTier.flat:
        return '單一費率';
    }
  }

  Color get barColor {
    switch (tier) {
      case _RefTariffTier.offPeak:
        return const Color(0xFFCBD5E1);
      case _RefTariffTier.halfPeak:
        return const Color(0xFFF59E0B);
      case _RefTariffTier.peak:
        return const Color(0xFFEF4444);
      case _RefTariffTier.flat:
        return const Color(0xFF475569);
    }
  }

  Color get textColor =>
      tier == _RefTariffTier.offPeak ? const Color(0xFF0F172A) : Colors.white;
}

class _TouAnimBarSlot {
  final double startMin;
  final double endMin;
  final Color color;

  const _TouAnimBarSlot({
    required this.startMin,
    required this.endMin,
    required this.color,
  });

  static _TouAnimBarSlot lerp(_TouAnimBarSlot a, _TouAnimBarSlot b, double t) {
    return _TouAnimBarSlot(
      startMin: a.startMin + (b.startMin - a.startMin) * t,
      endMin: a.endMin + (b.endMin - a.endMin) * t,
      color: Color.lerp(a.color, b.color, t) ?? b.color,
    );
  }
}

class _TouTrianglePointerPainter extends CustomPainter {
  final Color color;
  final bool pointDown;

  const _TouTrianglePointerPainter({required this.color, this.pointDown = true});

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final Path path = Path();
    if (pointDown) {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width / 2, size.height)
        ..close();
    } else {
      path
        ..moveTo(size.width / 2, 0)
        ..lineTo(0, size.height)
        ..lineTo(size.width, size.height)
        ..close();
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _TouTrianglePointerPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.pointDown != pointDown;
}

class _TouRulerLabelBox {
  final int hour;
  final TextPainter tp;
  double left;

  _TouRulerLabelBox({
    required this.hour,
    required this.tp,
    required this.left,
  });

  double get width => tp.width;
  double get right => left + tp.width;
}

// 繪製 00 ~ 24 小時精密刻度尺（排程與電價交界小時 100% 必顯且標示為 #4ADE80 翠綠粗體）
class _TouHourlyRulerPainter extends CustomPainter {
  final Set<int> switchingHours;

  const _TouHourlyRulerPainter({required this.switchingHours});

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    if (w <= 0) return;

    final Paint majorTickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.40)
      ..strokeWidth = 1.05;
    final Paint minorTickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.16)
      ..strokeWidth = 0.85;
    final Paint switchTickPaint = Paint()
      ..color = _kSwitchHourGreen
      ..strokeWidth = 1.45;

    // 1. 繪製 0 ~ 24 共 25 條每小時實體刻度線
    for (int h = 0; h <= 24; h++) {
      final double x = (h / 24.0) * w;
      final bool isSwitch = switchingHours.contains(h) && h > 0 && h < 24;
      final bool isMajor = h % 3 == 0;

      final double len = isSwitch ? 6.2 : (isMajor ? 5.0 : 2.8);
      final Paint p = isSwitch
          ? switchTickPaint
          : (isMajor ? majorTickPaint : minorTickPaint);
      canvas.drawLine(Offset(x, 0), Offset(x, len), p);
    }

    // 2. 所有切換交界小時（如 06, 08, 10, 11, 14）與 00, 24 皆列為最高優先必顯，絕不漏顯示
    final List<int> mandatoryHours = {
      0,
      24,
      ...switchingHours.where((h) => h > 0 && h < 24),
    }.toList()
      ..sort();

    bool hasAdjacentMandatory = false;
    for (int i = 0; i < mandatoryHours.length - 1; i++) {
      if (mandatoryHours[i + 1] - mandatoryHours[i] <= 1) {
        hasAdjacentMandatory = true;
        break;
      }
    }

    final double hourPx = w / 24.0;
    final double baseFontSize =
        (hasAdjacentMandatory && hourPx < 12.5) ? 8.6 : 9.6;

    TextPainter buildTp(int h, {required bool isSwitch, required bool isEndpoint}) {
      return TextPainter(
        text: TextSpan(
          text: h.toString().padLeft(2, '0'),
          style: TextStyle(
            color: isSwitch
                ? _kSwitchHourGreen
                : (isEndpoint ? Colors.white70 : Colors.white38),
            fontSize: baseFontSize,
            fontWeight: isSwitch
                ? FontWeight.w800
                : (isEndpoint ? FontWeight.w700 : FontWeight.w500),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    }

    double idealLeft(int h, double tpWidth) {
      if (h == 0) return 0.0;
      if (h == 24) return (w - tpWidth).clamp(0.0, w);
      return ((h / 24.0) * w - tpWidth / 2).clamp(0.0, (w - tpWidth).clamp(0.0, w));
    }

    final List<_TouRulerLabelBox> placed = mandatoryHours.map((h) {
      final bool isSwitch = switchingHours.contains(h) && h > 0 && h < 24;
      final bool isEndpoint = h == 0 || h == 24;
      final TextPainter tp = buildTp(h, isSwitch: isSwitch, isEndpoint: isEndpoint);
      return _TouRulerLabelBox(hour: h, tp: tp, left: idealLeft(h, tp.width));
    }).toList();

    // 像素級間距推開演算法：確保如 10 與 11 緊鄰時兩者皆清晰並排顯示不重疊
    const double minGapPx = 1.6;
    for (int iter = 0; iter < 4; iter++) {
      for (int i = 0; i < placed.length - 1; i++) {
        final double overlap = (placed[i].right + minGapPx) - placed[i + 1].left;
        if (overlap > 0) {
          if (placed[i].hour == 0) {
            placed[i + 1].left += overlap;
          } else if (placed[i + 1].hour == 24) {
            placed[i].left -= overlap;
          } else {
            placed[i].left -= overlap / 2;
            placed[i + 1].left += overlap / 2;
          }
        }
      }
      if (placed.isNotEmpty) {
        if (placed.first.left < 0) placed.first.left = 0;
        if (placed.last.right > w) placed.last.left = (w - placed.last.width).clamp(0.0, w);
      }
    }

    // 3. 在寬裕空檔補入偶數小時背景刻度，若靠近必顯交界小時則自動禮讓
    final int step = w >= 500 ? 1 : 2;
    const double fillerMarginPx = 3.5;
    for (int h = step; h < 24; h += step) {
      if (mandatoryHours.contains(h)) continue;
      final TextPainter tp = buildTp(h, isSwitch: false, isEndpoint: false);
      final double left = idealLeft(h, tp.width);
      final double right = left + tp.width;

      final bool hitsExisting = placed.any(
        (box) => (right + fillerMarginPx) > box.left && (left - fillerMarginPx) < box.right,
      );
      if (!hitsExisting) {
        placed.add(_TouRulerLabelBox(hour: h, tp: tp, left: left));
      }
    }

    for (final box in placed) {
      box.tp.paint(canvas, Offset(box.left, 7.8));
    }
  }

  @override
  bool shouldRepaint(covariant _TouHourlyRulerPainter oldDelegate) =>
      !setEquals(oldDelegate.switchingHours, switchingHours);
}

// 雙軌同規格圓角長條元件：上方「排程圓角長條」＋ 下方「電價圓角長條」＋ 翠綠交界小時刻度
class _AlignedScheduleAndTariffBlock extends StatefulWidget {
  final String badgeText;
  final String badgeSubNote;
  final Color badgeColor;
  final List<_TouTimelineSegment> scheduleSegments;
  final List<_RefTariffSegment> tariffSegments;
  final bool showLiveMarker;
  final double timeFraction;

  const _AlignedScheduleAndTariffBlock({
    required this.badgeText,
    required this.badgeSubNote,
    required this.badgeColor,
    required this.scheduleSegments,
    required this.tariffSegments,
    required this.showLiveMarker,
    required this.timeFraction,
  });

  @override
  State<_AlignedScheduleAndTariffBlock> createState() =>
      _AlignedScheduleAndTariffBlockState();
}

class _AlignedScheduleAndTariffBlockState
    extends State<_AlignedScheduleAndTariffBlock>
    with SingleTickerProviderStateMixin {
  static const int _kMaxSlots = 7;
  late final AnimationController _controller;
  late final CurvedAnimation _curve;
  late List<_TouAnimBarSlot> _fromSlots;
  late List<_TouAnimBarSlot> _toSlots;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _curve = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    _toSlots = _normalizeSegments(widget.scheduleSegments);
    _fromSlots = _toSlots;
    _controller.value = 1.0;
  }

  @override
  void didUpdateWidget(covariant _AlignedScheduleAndTariffBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_signature(oldWidget.scheduleSegments) !=
        _signature(widget.scheduleSegments)) {
      _fromSlots = _currentSlots();
      _toSlots = _normalizeSegments(widget.scheduleSegments);
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  String _signature(List<_TouTimelineSegment> list) => list
      .map((s) => '${s.startMin}-${s.endMin}-${s.state}-${s.slotNum}')
      .join('|');

  String _tariffSignature(List<_RefTariffSegment> list) =>
      list.map((s) => '${s.startHour}-${s.endHour}-${s.tier.index}').join('|');

  List<_TouAnimBarSlot> _normalizeSegments(List<_TouTimelineSegment> segs) {
    final List<_TouAnimBarSlot> normalized = [];
    for (int i = 0; i < _kMaxSlots; i++) {
      if (i < segs.length) {
        normalized.add(
          _TouAnimBarSlot(
            startMin: segs[i].startMin.toDouble(),
            endMin: segs[i].endMin.toDouble(),
            color: segs[i].barColor,
          ),
        );
      } else {
        final Color fallback = segs.isNotEmpty ? segs.last.barColor : _kIdleTrackBg;
        normalized.add(
          _TouAnimBarSlot(startMin: 1440.0, endMin: 1440.0, color: fallback),
        );
      }
    }
    return normalized;
  }

  List<_TouAnimBarSlot> _currentSlots() {
    final double t = _curve.value;
    return List.generate(
      _kMaxSlots,
      (i) => _TouAnimBarSlot.lerp(_fromSlots[i], _toSlots[i], t),
    );
  }

  int _minutesToBoundaryHour(int mins) {
    if (mins <= 2) return 0;
    if (mins >= 1435) return 24;
    return (mins / 60.0).round();
  }

  @override
  Widget build(BuildContext context) {
    // 排程與電價統一採用完全相同的 20px 高度與 6px 圓角規格
    const double barHeight = 20.0;
    const double trackGap = 6.0;
    const double dualTracksTotalHeight = barHeight * 2 + trackGap;
    const double rulerHeight = 21.0;
    const BorderRadius unifiedBarRadius = BorderRadius.all(Radius.circular(6));

    final String schedSig = _signature(widget.scheduleSegments);
    final String tariffSig = _tariffSignature(widget.tariffSegments);

    // 收集排程與電價的所有內部切換交界小時（1 ~ 23）
    final Set<int> switchingHours = {};
    for (final s in widget.scheduleSegments) {
      if (s.state != 0) {
        final int sh = _minutesToBoundaryHour(s.startMin);
        final int eh = _minutesToBoundaryHour(s.endMin);
        if (sh > 0 && sh < 24) switchingHours.add(sh);
        if (eh > 0 && eh < 24) switchingHours.add(eh);
      }
    }
    for (final ts in widget.tariffSegments) {
      if (ts.startHour > 0 && ts.startHour < 24) switchingHours.add(ts.startHour);
      if (ts.endHour > 0 && ts.endHour < 24) switchingHours.add(ts.endHour);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. 置頂季節／全年標章列
        Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: widget.badgeColor.withValues(
                  alpha: widget.showLiveMarker ? 0.95 : 0.76,
                ),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(
                  color: widget.showLiveMarker
                      ? Colors.white.withValues(alpha: 0.65)
                      : Colors.white.withValues(alpha: 0.14),
                ),
              ),
              child: Text(
                widget.badgeText,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.3,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              widget.badgeSubNote,
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 2. 左側「排程 / 電價」標籤 ＋ 右側同款雙圓角長條與共用小時刻度尺
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(
              width: 30,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: barHeight,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '排程',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(height: trackGap),
                  SizedBox(
                    height: barHeight,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '電價',
                        style: TextStyle(
                          color: Colors.white54,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),

            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double barWidth = constraints.maxWidth;
                  final double markerX =
                      (widget.timeFraction * barWidth).clamp(1.5, barWidth - 1.5);

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: dualTracksTotalHeight,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // (A) 上軌：排程圓角長條（與下方電價長條完全同規格圓角無框設計）
                                SizedBox(
                                  height: barHeight,
                                  child: ClipRRect(
                                    borderRadius: unifiedBarRadius,
                                    child: Stack(
                                      children: [
                                        Positioned.fill(
                                          child: ColoredBox(
                                            color: _kIdleTrackBg,
                                            child: AnimatedBuilder(
                                              animation: _curve,
                                              builder: (context, _) {
                                                final List<_TouAnimBarSlot> slots =
                                                    _currentSlots();
                                                return Stack(
                                                  children: [
                                                    for (int i = 0; i < _kMaxSlots; i++)
                                                      if (slots[i].endMin - slots[i].startMin >
                                                          0.5)
                                                        Positioned(
                                                          left: (slots[i].startMin / 1440.0) *
                                                              barWidth,
                                                          width: ((slots[i].endMin -
                                                                          slots[i].startMin) /
                                                                      1440.0) *
                                                                  barWidth +
                                                              0.6,
                                                          top: 0,
                                                          bottom: 0,
                                                          child: ColoredBox(
                                                            color: slots[i].color,
                                                          ),
                                                        ),
                                                    for (int i = 0; i < _kMaxSlots - 1; i++)
                                                      if (slots[i].endMin > 5 &&
                                                          slots[i].endMin < 1435)
                                                        Positioned(
                                                          left: (slots[i].endMin / 1440.0) *
                                                                  barWidth -
                                                              0.5,
                                                          width: 1.0,
                                                          top: 0,
                                                          bottom: 0,
                                                          child: ColoredBox(
                                                            color: Colors.black
                                                                .withValues(alpha: 0.28),
                                                          ),
                                                        ),
                                                  ],
                                                );
                                              },
                                            ),
                                          ),
                                        ),
                                        Positioned.fill(
                                          child: AnimatedSwitcher(
                                            duration: const Duration(milliseconds: 220),
                                            child: SizedBox.expand(
                                              key: ValueKey('sched_lbl_$schedSig'),
                                              child: Stack(
                                                children: widget.scheduleSegments.map((seg) {
                                                  final double left =
                                                      (seg.startMin / 1440.0) * barWidth;
                                                  final double width =
                                                      (seg.durationMin / 1440.0) * barWidth;

                                                  String displayLabel = '';
                                                  if (seg.state == 0) {
                                                    if (seg.durationMin == 1440 &&
                                                        width >= 80) {
                                                      displayLabel = '待機';
                                                    }
                                                  } else if (width >= 32) {
                                                    displayLabel = seg.actionLabel;
                                                  } else if (width >= 16) {
                                                    displayLabel = seg.shortChar;
                                                  }

                                                  if (displayLabel.isEmpty) {
                                                    return const SizedBox.shrink();
                                                  }

                                                  return Positioned(
                                                    left: left,
                                                    width: width,
                                                    top: 0,
                                                    bottom: 0,
                                                    child: Center(
                                                      child: Text(
                                                        displayLabel,
                                                        softWrap: false,
                                                        overflow: TextOverflow.clip,
                                                        style: TextStyle(
                                                          color: seg.innerTextColor,
                                                          fontSize: 10.5,
                                                          fontWeight: FontWeight.w800,
                                                          height: 1.0,
                                                          shadows: seg.state == 0
                                                              ? null
                                                              : [
                                                                  Shadow(
                                                                    color: Colors.black
                                                                        .withValues(alpha: 0.32),
                                                                    blurRadius: 2,
                                                                    offset: const Offset(0, 0.8),
                                                                  ),
                                                                ],
                                                        ),
                                                      ),
                                                    ),
                                                  );
                                                }).toList(),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                const SizedBox(height: trackGap),

                                // (B) 下軌：所選電價圓角長條（僅顯示 離峰 / 半尖峰 / 尖峰，不顯示金額）
                                SizedBox(
                                  height: barHeight,
                                  child: ClipRRect(
                                    borderRadius: unifiedBarRadius,
                                    child: AnimatedSwitcher(
                                      duration: const Duration(milliseconds: 240),
                                      child: Row(
                                        key: ValueKey('tariff_ref_$tariffSig'),
                                        children: List.generate(
                                          widget.tariffSegments.length,
                                          (idx) {
                                            final _RefTariffSegment tSeg =
                                                widget.tariffSegments[idx];
                                            final double segPxWidth =
                                                (tSeg.durationHours / 24.0) * barWidth;
                                            final bool canFitText = segPxWidth >= 24;

                                            return Expanded(
                                              flex: tSeg.durationHours,
                                              child: Container(
                                                height: barHeight,
                                                alignment: Alignment.center,
                                                decoration: BoxDecoration(
                                                  color: tSeg.barColor
                                                      .withValues(alpha: 0.90),
                                                  border: idx > 0
                                                      ? Border(
                                                          left: BorderSide(
                                                            color: Colors.black
                                                                .withValues(alpha: 0.28),
                                                            width: 1.0,
                                                          ),
                                                        )
                                                      : null,
                                                ),
                                                child: !canFitText
                                                    ? null
                                                    : Text(
                                                        tSeg.label,
                                                        softWrap: false,
                                                        overflow: TextOverflow.clip,
                                                        style: TextStyle(
                                                          color: tSeg.textColor,
                                                          fontSize: 10.5,
                                                          fontWeight: FontWeight.w800,
                                                          height: 1.0,
                                                        ),
                                                      ),
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            // (C) 貫穿雙軌的即時時間座落點指針
                            if (widget.showLiveMarker) ...[
                              Positioned(
                                left: markerX - 1.2,
                                top: -2,
                                bottom: -2,
                                child: Container(
                                  width: 2.4,
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(2),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(alpha: 0.85),
                                        blurRadius: 3,
                                        spreadRadius: 0.5,
                                      ),
                                      BoxShadow(
                                        color: _kAccentTeal.withValues(alpha: 0.90),
                                        blurRadius: 6,
                                        spreadRadius: 0.8,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              Positioned(
                                left: markerX - 4.0,
                                top: -4,
                                child: const CustomPaint(
                                  size: Size(8, 4.5),
                                  painter: _TouTrianglePointerPainter(
                                    color: _kAccentTeal,
                                    pointDown: true,
                                  ),
                                ),
                              ),
                              Positioned(
                                left: markerX - 4.0,
                                bottom: -4,
                                child: const CustomPaint(
                                  size: Size(8, 4.5),
                                  painter: _TouTrianglePointerPainter(
                                    color: _kAccentTeal,
                                    pointDown: false,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),

                      // (D) 共用底部 24H 小時刻度尺（所有交界小時 100% 顯示為翠綠粗體）
                      const SizedBox(height: 3),
                      SizedBox(
                        height: rulerHeight,
                        child: CustomPaint(
                          painter: _TouHourlyRulerPainter(
                            switchingHours: switchingHours,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ==========================================
// ⚙️ 2. TOU 時段模型與設定主頁面
// ==========================================
class TouPeriod {
  final int a;
  final int b;
  int state;
  TimeOfDay startTime;
  TimeOfDay endTime;

  TouPeriod({
    required this.a,
    required this.b,
    this.state = 0,
    this.startTime = const TimeOfDay(hour: 0, minute: 0),
    this.endTime = const TimeOfDay(hour: 0, minute: 0),
  });

  int get startMinutes => startTime.hour * 60 + startTime.minute;
  int get endMinutes => endTime.hour * 60 + endTime.minute;

  static String format24h(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  String toCommandString() {
    final String start =
        '${startTime.hour.toString().padLeft(2, '0')}${startTime.minute.toString().padLeft(2, '0')}';
    final String end =
        '${endTime.hour.toString().padLeft(2, '0')}${endTime.minute.toString().padLeft(2, '0')}';
    return '^S019TOU$a,$b,$state,$start,$end\r';
  }

  JsonMap toJson() => {
        'state': state,
        'start': format24h(startTime),
        'end': format24h(endTime),
      };

  void loadFromJson(dynamic raw) {
    if (raw is! Map) return;
    if (raw['state'] != null) {
      state = int.tryParse(raw['state'].toString()) ?? 0;
    }
    if (raw['start'] != null) {
      final List<String> parts = raw['start'].toString().split(':');
      if (parts.length == 2) {
        startTime = TimeOfDay(
          hour: int.tryParse(parts[0]) ?? 0,
          minute: int.tryParse(parts[1]) ?? 0,
        );
      }
    }
    if (raw['end'] != null) {
      final List<String> parts = raw['end'].toString().split(':');
      if (parts.length == 2) {
        endTime = TimeOfDay(
          hour: int.tryParse(parts[0]) ?? 0,
          minute: int.tryParse(parts[1]) ?? 0,
        );
      }
    }
  }
}

class TouSettingsScreen extends StatefulWidget {
  final String deviceDbId;
  final bool isRootOrOwner;

  const TouSettingsScreen({
    super.key,
    required this.deviceDbId,
    required this.isRootOrOwner,
  });

  @override
  State<TouSettingsScreen> createState() => _TouSettingsScreenState();
}

class _TouSettingsScreenState extends State<TouSettingsScreen> {
  bool _isLoading = true;
  bool _isSending = false;

  bool _isSeasonModeEnabled = false;
  int _summerStartMonth = 6;
  int _summerEndMonth = 9;

  String _deviceTariff = '一般累進表燈(住商)';
  int _previewTariffDayTab = 0;

  final TouPeriod _summerSlot0 = TouPeriod(a: 1, b: 0);
  final TouPeriod _summerSlot1 = TouPeriod(a: 1, b: 1);
  final TouPeriod _winterSlot0 = TouPeriod(a: 0, b: 0);
  final TouPeriod _winterSlot1 = TouPeriod(a: 0, b: 1);

  DateTime _now = DateTime.now();
  Timer? _clockTimer;

  SupabaseClient get _supabase => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _fetchTouAndTariffSettings();
    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      final DateTime current = DateTime.now();
      if (current.minute != _now.minute && mounted) {
        setState(() => _now = current);
      }
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  int _todayDayTabFor(String tariff) {
    final int wd = DateTime.now().weekday;
    if (tariff.startsWith('標準型')) {
      if (wd <= 5) return 0;
      if (wd == 6) return 1;
      return 2;
    }
    if (tariff.startsWith('簡易型')) {
      return wd <= 5 ? 0 : 1;
    }
    return 0;
  }

  List<String> _dayTabLabelsFor(String tariff) {
    if (tariff.startsWith('標準型')) return const ['平日', '週六', '週日'];
    if (tariff.startsWith('簡易型')) return const ['平日', '假日'];
    return const [];
  }

  List<_RefTariffSegment> _getRefTariffSegments({
    required String tariff,
    required bool isSummer,
    required int dayTab,
  }) {
    if (tariff == '簡易型(二段式)') {
      if (dayTab == 1) {
        return const [
          _RefTariffSegment(startHour: 0, endHour: 24, tier: _RefTariffTier.offPeak),
        ];
      }
      return isSummer
          ? const [
              _RefTariffSegment(startHour: 0, endHour: 9, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 9, endHour: 24, tier: _RefTariffTier.peak),
            ]
          : const [
              _RefTariffSegment(startHour: 0, endHour: 6, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 6, endHour: 11, tier: _RefTariffTier.peak),
              _RefTariffSegment(startHour: 11, endHour: 14, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 14, endHour: 24, tier: _RefTariffTier.peak),
            ];
    }

    if (tariff == '簡易型(三段式)') {
      if (dayTab == 1) {
        return const [
          _RefTariffSegment(startHour: 0, endHour: 24, tier: _RefTariffTier.offPeak),
        ];
      }
      return isSummer
          ? const [
              _RefTariffSegment(startHour: 0, endHour: 9, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 9, endHour: 16, tier: _RefTariffTier.halfPeak),
              _RefTariffSegment(startHour: 16, endHour: 24, tier: _RefTariffTier.peak),
            ]
          : const [
              _RefTariffSegment(startHour: 0, endHour: 6, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 6, endHour: 11, tier: _RefTariffTier.halfPeak),
              _RefTariffSegment(startHour: 11, endHour: 14, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 14, endHour: 24, tier: _RefTariffTier.halfPeak),
            ];
    }

    if (tariff == '標準型(二段式)') {
      if (dayTab == 2) {
        return const [
          _RefTariffSegment(startHour: 0, endHour: 24, tier: _RefTariffTier.offPeak),
        ];
      }
      if (dayTab == 1) {
        return isSummer
            ? const [
                _RefTariffSegment(startHour: 0, endHour: 9, tier: _RefTariffTier.offPeak),
                _RefTariffSegment(startHour: 9, endHour: 24, tier: _RefTariffTier.halfPeak),
              ]
            : const [
                _RefTariffSegment(startHour: 0, endHour: 6, tier: _RefTariffTier.offPeak),
                _RefTariffSegment(startHour: 6, endHour: 11, tier: _RefTariffTier.halfPeak),
                _RefTariffSegment(startHour: 11, endHour: 14, tier: _RefTariffTier.offPeak),
                _RefTariffSegment(startHour: 14, endHour: 24, tier: _RefTariffTier.halfPeak),
              ];
      }
      return isSummer
          ? const [
              _RefTariffSegment(startHour: 0, endHour: 9, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 9, endHour: 24, tier: _RefTariffTier.peak),
            ]
          : const [
              _RefTariffSegment(startHour: 0, endHour: 6, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 6, endHour: 11, tier: _RefTariffTier.peak),
              _RefTariffSegment(startHour: 11, endHour: 14, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 14, endHour: 24, tier: _RefTariffTier.peak),
            ];
    }

    if (tariff == '標準型(三段式)') {
      if (dayTab == 2) {
        return const [
          _RefTariffSegment(startHour: 0, endHour: 24, tier: _RefTariffTier.offPeak),
        ];
      }
      if (dayTab == 1) {
        return isSummer
            ? const [
                _RefTariffSegment(startHour: 0, endHour: 9, tier: _RefTariffTier.offPeak),
                _RefTariffSegment(startHour: 9, endHour: 24, tier: _RefTariffTier.halfPeak),
              ]
            : const [
                _RefTariffSegment(startHour: 0, endHour: 6, tier: _RefTariffTier.offPeak),
                _RefTariffSegment(startHour: 6, endHour: 11, tier: _RefTariffTier.halfPeak),
                _RefTariffSegment(startHour: 11, endHour: 14, tier: _RefTariffTier.offPeak),
                _RefTariffSegment(startHour: 14, endHour: 24, tier: _RefTariffTier.halfPeak),
              ];
      }
      return isSummer
          ? const [
              _RefTariffSegment(startHour: 0, endHour: 9, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 9, endHour: 16, tier: _RefTariffTier.halfPeak),
              _RefTariffSegment(startHour: 16, endHour: 24, tier: _RefTariffTier.peak),
            ]
          : const [
              _RefTariffSegment(startHour: 0, endHour: 6, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 6, endHour: 11, tier: _RefTariffTier.halfPeak),
              _RefTariffSegment(startHour: 11, endHour: 14, tier: _RefTariffTier.offPeak),
              _RefTariffSegment(startHour: 14, endHour: 24, tier: _RefTariffTier.halfPeak),
            ];
    }

    return const [
      _RefTariffSegment(startHour: 0, endHour: 24, tier: _RefTariffTier.flat),
    ];
  }

  void _showNotice(String message, {Color bgColor = _kPrimaryBtnTeal}) {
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
          duration: const Duration(milliseconds: 1200),
        ),
      );
  }

  String _friendlyError(dynamic e) {
    final String msg = e.toString();
    debugPrint('🔒 [TOU Error]: $msg');

    if (msg.contains('SocketException') ||
        msg.contains('Failed host lookup') ||
        msg.contains('TimeoutException')) {
      return '無法連線至雲端伺服器，請檢查您的 Wi-Fi 或網路連線狀態。';
    }
    if (msg.contains('RLS_BLOCKED') ||
        msg.contains('PGRST116') ||
        msg.contains('42501') ||
        msg.contains('permission denied')) {
      return '資料庫儲存受限：請確認帳號擁有該設備之寫入授權。';
    }
    if (msg.contains('DEVICE_CMD_FAILED')) {
      return '雲端派發指令至逆變器失敗，請確認設備目前是否在線。';
    }
    return '設定同步失敗，請稍後再試。';
  }

  BoxDecoration _obsidianCardDecoration({double radius = 16}) {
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

  Future<void> _fetchTouAndTariffSettings() async {
    try {
      if (widget.deviceDbId.isEmpty) return;

      final data = await _supabase
          .from('devices')
          .select('tou_settings, electricity_tariff')
          .eq('id', widget.deviceDbId)
          .maybeSingle();

      if (data != null && mounted) {
        setState(() {
          _deviceTariff =
              (data['electricity_tariff'] ?? '一般累進表燈(住商)').toString();
          _previewTariffDayTab = _todayDayTabFor(_deviceTariff);

          final settings = data['tou_settings'];
          if (settings is Map) {
            _isSeasonModeEnabled = settings['isSeasonModeEnabled'] ?? false;
            _summerStartMonth = settings['summerStartMonth'] ?? 6;
            _summerEndMonth = settings['summerEndMonth'] ?? 9;

            _summerSlot0.loadFromJson(settings['summerSlot0']);
            _summerSlot1.loadFromJson(settings['summerSlot1']);
            _winterSlot0.loadFromJson(settings['winterSlot0']);
            _winterSlot1.loadFromJson(settings['winterSlot1']);
          }
        });
      }
    } catch (e) {
      _showNotice(_friendlyError(e), bgColor: Colors.redAccent);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  (List<_TouTimelineSegment>, bool) _buildTimelineForPair(
    TouPeriod slot0,
    TouPeriod slot1,
  ) {
    final List<int> minuteStates = List<int>.filled(1440, 0);
    final List<int> minuteOwner = List<int>.filled(1440, 0);
    bool hasOverlap = false;

    void applyPeriod(TouPeriod p, int slotIdx) {
      if (p.state == 0) return;
      final int s = p.startMinutes;
      final int e = p.endMinutes;

      if (s == e) {
        for (int m = 0; m < 1440; m++) {
          if (minuteStates[m] != 0) hasOverlap = true;
          minuteStates[m] = p.state;
          minuteOwner[m] = minuteOwner[m] == 0 ? slotIdx : 3;
        }
      } else if (s < e) {
        for (int m = s; m < e; m++) {
          if (minuteStates[m] != 0) hasOverlap = true;
          minuteStates[m] = p.state;
          minuteOwner[m] = minuteOwner[m] == 0 ? slotIdx : 3;
        }
      } else {
        for (int m = s; m < 1440; m++) {
          if (minuteStates[m] != 0) hasOverlap = true;
          minuteStates[m] = p.state;
          minuteOwner[m] = minuteOwner[m] == 0 ? slotIdx : 3;
        }
        for (int m = 0; m < e; m++) {
          if (minuteStates[m] != 0) hasOverlap = true;
          minuteStates[m] = p.state;
          minuteOwner[m] = minuteOwner[m] == 0 ? slotIdx : 3;
        }
      }
    }

    applyPeriod(slot0, 1);
    applyPeriod(slot1, 2);

    final List<_TouTimelineSegment> segments = [];
    int segStart = 0;
    int curState = minuteStates[0];
    int curOwner = minuteOwner[0];

    for (int m = 1; m < 1440; m++) {
      if (minuteStates[m] != curState || minuteOwner[m] != curOwner) {
        segments.add(_TouTimelineSegment(
          startMin: segStart,
          endMin: m,
          state: curState,
          slotNum: curOwner,
        ));
        segStart = m;
        curState = minuteStates[m];
        curOwner = minuteOwner[m];
      }
    }
    segments.add(_TouTimelineSegment(
      startMin: segStart,
      endMin: 1440,
      state: curState,
      slotNum: curOwner,
    ));

    return (segments, hasOverlap);
  }

  String _getStateDescription(int state) {
    switch (state) {
      case 0:
        return '此組時段不生效；若兩組時段皆設為關閉，電池僅透過太陽能充電且不主動放電。';
      case 1:
        return '此組時段內，由「市電 ＋ 太陽能」同時對儲能電池進行充電儲備。';
      case 2:
        return '此組時段內，由「儲能電池 ＋ 太陽能」優先對家庭負載供電以節省尖峰電費。';
      default:
        return '';
    }
  }

  Color _getStateColor(int state) {
    if (state == 1) return _kAccentTeal;
    if (state == 2) return _kAccentAmber;
    return Colors.white54;
  }

  Future<void> _selectTime(BuildContext context, TouPeriod period, bool isStart) async {
    final TimeOfDay initialTime = isStart ? period.startTime : period.endTime;
    DateTime tempTime = DateTime(2020, 1, 1, initialTime.hour, initialTime.minute);

    await showCupertinoModalPopup(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (BuildContext builderContext) {
        return ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              height: 276,
              decoration: BoxDecoration(
                color: const Color(0xFF141A24).withValues(alpha: 0.94),
                border: Border(
                  top: BorderSide(color: Colors.white.withValues(alpha: 0.16), width: 1.2),
                ),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.24),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: const Text('取消', style: TextStyle(color: Colors.white54, fontSize: 15)),
                          onPressed: () => Navigator.of(builderContext).pop(),
                        ),
                        Text(
                          isStart ? '設定開始時間' : '設定結束時間',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.bold,
                            decoration: TextDecoration.none,
                          ),
                        ),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: const Text(
                            '確定',
                            style: TextStyle(color: _kAccentTeal, fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          onPressed: () {
                            if (mounted) {
                              setState(() {
                                final TimeOfDay picked = TimeOfDay(
                                  hour: tempTime.hour,
                                  minute: tempTime.minute,
                                );
                                if (isStart) {
                                  period.startTime = picked;
                                } else {
                                  period.endTime = picked;
                                }
                              });
                            }
                            Navigator.of(builderContext).pop();
                          },
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SafeArea(
                      top: false,
                      child: CupertinoTheme(
                        data: const CupertinoThemeData(
                          brightness: Brightness.dark,
                          textTheme: CupertinoTextThemeData(
                            dateTimePickerTextStyle: TextStyle(
                              color: Colors.white,
                              fontSize: 21,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        child: CupertinoDatePicker(
                          mode: CupertinoDatePickerMode.time,
                          use24hFormat: true,
                          initialDateTime: tempTime,
                          onDateTimeChanged: (DateTime newTime) => tempTime = newTime,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _sendBatchCommands() async {
    if (widget.deviceDbId.isEmpty || _isSending) return;
    setState(() => _isSending = true);

    final int dstState = _isSeasonModeEnabled ? 1 : 0;
    final String bb = _summerStartMonth.toString().padLeft(2, '0');
    final String cc = _summerEndMonth.toString().padLeft(2, '0');

    final List<String> commandsToDeploy = [
      '^S011DST$dstState,$bb,$cc\r',
      if (_isSeasonModeEnabled) ...[
        _summerSlot0.toCommandString(),
        _summerSlot1.toCommandString(),
      ],
      _winterSlot0.toCommandString(),
      _winterSlot1.toCommandString(),
    ];

    try {
      final JsonMap newTouSettingsJson = {
        'isSeasonModeEnabled': _isSeasonModeEnabled,
        'summerStartMonth': _summerStartMonth,
        'summerEndMonth': _summerEndMonth,
        'summerSlot0': _summerSlot0.toJson(),
        'summerSlot1': _summerSlot1.toJson(),
        'winterSlot0': _winterSlot0.toJson(),
        'winterSlot1': _winterSlot1.toJson(),
      };

      final List updatedRows = await _supabase
          .from('devices')
          .update({
            'tou_settings': newTouSettingsJson,
            'is_storm_backup_mode': false,
          })
          .eq('id', widget.deviceDbId)
          .select('sn');

      if (updatedRows.isEmpty) {
        throw Exception('RLS_BLOCKED');
      }

      final String sn = (updatedRows.first['sn'] ?? '').toString();
      if (sn.isEmpty) throw Exception('DEVICE_CMD_FAILED');

      final response = await _supabase.functions.invoke(
        'send-device-command',
        body: {'sn': sn, 'commands': commandsToDeploy},
      );

      if (response.status == 200) {
        await logUserAction('更改時間電價排程', details: '變更設備 $sn 排程設定: $newTouSettingsJson');
        _showNotice('已成功設定時間電價排程 (共 ${commandsToDeploy.length} 組指令)');
      } else {
        throw Exception('DEVICE_CMD_FAILED');
      }
    } catch (e) {
      _showNotice(_friendlyError(e), bgColor: Colors.redAccent);
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Widget _buildSectionHeader(String title, Color accentColor, {String? trailingBadge}) {
    return Padding(
      padding: const EdgeInsets.only(left: 2, right: 2, bottom: 10),
      child: Row(
        children: [
          Container(
            width: 3.5,
            height: 15,
            decoration: BoxDecoration(
              color: accentColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.3,
            ),
          ),
          if (trailingBadge != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: accentColor.withValues(alpha: 0.30)),
              ),
              child: Text(
                trailingBadge,
                style: TextStyle(
                  color: accentColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLegendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7.5,
          height: 7.5,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2.2),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(
            fontSize: 10.5,
            color: Colors.white70,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _build24hSchedulePreviewCard() {
    final int currentMin = (_now.hour * 60 + _now.minute).clamp(0, 1439);
    final double timeFraction = (currentMin / 1440.0).clamp(0.0, 1.0);
    final String nowDateTimeStr =
        '${_now.month.toString().padLeft(2, '0')}/${_now.day.toString().padLeft(2, '0')} '
        '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}';

    final bool isTaipowerSummerNow = _now.month >= 6 && _now.month <= 9;
    final bool isInScheduleSummerRange = _isSeasonModeEnabled &&
        (_now.month >= _summerStartMonth && _now.month <= _summerEndMonth);

    final List<String> tariffDayTabs = _dayTabLabelsFor(_deviceTariff);
    final int activeTariffDayTab = tariffDayTabs.isEmpty
        ? 0
        : _previewTariffDayTab.clamp(0, tariffDayTabs.length - 1);

    final (List<_TouTimelineSegment> summerSegs, bool summerOverlap) =
        _buildTimelineForPair(_summerSlot0, _summerSlot1);
    final (List<_TouTimelineSegment> winterSegs, bool winterOverlap) =
        _buildTimelineForPair(_winterSlot0, _winterSlot1);

    final List<_RefTariffSegment> summerTariffSegs = _getRefTariffSegments(
      tariff: _deviceTariff,
      isSummer: true,
      dayTab: activeTariffDayTab,
    );
    final List<_RefTariffSegment> winterTariffSegs = _getRefTariffSegments(
      tariff: _deviceTariff,
      isSummer: false,
      dayTab: activeTariffDayTab,
    );
    final List<_RefTariffSegment> currentSeasonTariffSegs =
        isTaipowerSummerNow ? summerTariffSegs : winterTariffSegs;

    final bool showOverlapNotice = _isSeasonModeEnabled
        ? (summerOverlap || winterOverlap)
        : winterOverlap;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: _obsidianCardDecoration(radius: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. 標題列 ＋ 排程圖例
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 3.5,
                    height: 15,
                    decoration: BoxDecoration(
                      color: _kAccentTeal,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    '24H 排程即時預覽',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildLegendDot(_kPrimaryBtnTeal, '充電'),
                  const SizedBox(width: 8),
                  _buildLegendDot(const Color(0xFFEA8A00), '放電'),
                  const SizedBox(width: 8),
                  _buildLegendDot(_kIdleTrackBg, '待機'),
                ],
              ),
            ],
          ),

          const SizedBox(height: 12),

          // 2. 目前日期時間列
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: _kInputFillBg.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Row(
              children: [
                Container(
                  width: 6.5,
                  height: 6.5,
                  decoration: BoxDecoration(
                    color: _kSwitchHourGreen,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: _kSwitchHourGreen.withValues(alpha: 0.6),
                        blurRadius: 5,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '目前日期時間：$nowDateTimeStr',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.white70,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          // 3. 所選電價方案資訊列 ＋ 平日/假日切換器
          Row(
            children: [
              const Icon(Icons.price_change_outlined, size: 14, color: _kAccentAmber),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  '所選電價：$_deviceTariff',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Colors.white70,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (tariffDayTabs.isNotEmpty)
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: _kInputFillBg,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(tariffDayTabs.length, (idx) {
                      final bool isSel = activeTariffDayTab == idx;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _previewTariffDayTab = idx),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: isSel ? _kAccentTeal : Colors.transparent,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            tariffDayTabs[idx],
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: isSel ? const Color(0xFF0A0E14) : Colors.white54,
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 14),

          // 4. 上下對齊雙圓角長條區
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              child: _isSeasonModeEnabled
                  ? Column(
                      key: const ValueKey('preview_season_dual_blocks'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _AlignedScheduleAndTariffBlock(
                          badgeText: '夏月',
                          badgeSubNote: '$_summerStartMonth月–$_summerEndMonth月（對應台電夏月時段）',
                          badgeColor: const Color(0xFFEA580C),
                          scheduleSegments: summerSegs,
                          tariffSegments: summerTariffSegs,
                          showLiveMarker: isInScheduleSummerRange,
                          timeFraction: timeFraction,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Divider(
                            height: 1,
                            color: Colors.white.withValues(alpha: 0.07),
                          ),
                        ),
                        _AlignedScheduleAndTariffBlock(
                          badgeText: '非夏月',
                          badgeSubNote: '其餘月份（對應台電非夏月時段）',
                          badgeColor: const Color(0xFF3B82F6),
                          scheduleSegments: winterSegs,
                          tariffSegments: winterTariffSegs,
                          showLiveMarker: !isInScheduleSummerRange,
                          timeFraction: timeFraction,
                        ),
                      ],
                    )
                  : Column(
                      key: const ValueKey('preview_all_year_dual_block'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _AlignedScheduleAndTariffBlock(
                          badgeText: '全年',
                          badgeSubNote: '1月–12月', // 👈 已移除右側「（下方顯示當季非夏月電價）」
                          badgeColor: _kPrimaryBtnTeal,
                          scheduleSegments: winterSegs,
                          tariffSegments: currentSeasonTariffSegs,
                          showLiveMarker: true,
                          timeFraction: timeFraction,
                        ),
                      ],
                    ),
            ),
          ),

          if (_deviceTariff != '一般累進表燈(住商)') ...[
            const SizedBox(height: 8),
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.07)),
            const SizedBox(height: 8),
            Row(
              children: [
                const Text(
                  '電價圖例：',
                  style: TextStyle(fontSize: 10.5, color: Colors.white54),
                ),
                _buildLegendDot(const Color(0xFFCBD5E1), '離峰'),
                const SizedBox(width: 10),
                _buildLegendDot(const Color(0xFFF59E0B), '半尖峰'),
                const SizedBox(width: 10),
                _buildLegendDot(const Color(0xFFEF4444), '尖峰'),
                const Spacer(),
                const Text(
                  '單位：時',
                  style: TextStyle(fontSize: 10.5, color: Colors.white38),
                ),
              ],
            ),
          ],

          if (showOverlapNotice) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: _kAccentAmber.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: _kAccentAmber.withValues(alpha: 0.28)),
              ),
              child: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, size: 15, color: _kAccentAmber),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '偵測到「時段 1」與「時段 2」時間範圍重疊，建議錯開起訖時間以確保逆變器依預期切換。',
                      style: TextStyle(fontSize: 11, color: Colors.white70, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double bottomSafe = MediaQuery.paddingOf(context).bottom;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          systemOverlayStyle: SystemUiOverlayStyle.light,
          title: const Text(
            '時間電價排程',
            style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
          ),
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
          child: _isLoading
              ? const Center(child: CircularProgressIndicator(color: _kAccentTeal))
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(16, 16, 16, 24 + bottomSafe),
                      children: [
                        _buildSectionHeader('季節模式設定', _kAccentTeal),
                        Container(
                          clipBehavior: Clip.antiAlias,
                          decoration: _obsidianCardDecoration(radius: 16),
                          child: Material(
                            type: MaterialType.transparency,
                            child: AnimatedSize(
                              duration: const Duration(milliseconds: 280),
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.topCenter,
                              child: Column(
                                children: [
                                  SwitchListTile(
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                    activeThumbColor: Colors.black,
                                    activeTrackColor: _kAccentTeal,
                                    inactiveThumbColor: Colors.white60,
                                    inactiveTrackColor: Colors.white12,
                                    title: const Text(
                                      '夏月 / 非夏月分季排程',
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white),
                                    ),
                                    subtitle: const Text(
                                      '開啟後可指定夏月區間，其餘月份自動套用非夏月排程',
                                      style: TextStyle(fontSize: 11.5, color: Colors.white54),
                                    ),
                                    value: _isSeasonModeEnabled,
                                    onChanged: (bool value) => setState(() => _isSeasonModeEnabled = value),
                                  ),
                                  if (_isSeasonModeEnabled) ...[
                                    Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                      child: Row(
                                        children: [
                                          const Icon(Icons.calendar_month_rounded, size: 17, color: _kAccentAmber),
                                          const SizedBox(width: 8),
                                          const Text(
                                            '夏月月份區間',
                                            style: TextStyle(fontSize: 13, color: Colors.white70, fontWeight: FontWeight.w600),
                                          ),
                                          const Spacer(),
                                          _buildMonthDropdown(_summerStartMonth, (val) {
                                            if (val == null) return;
                                            setState(() {
                                              _summerStartMonth = val;
                                              if (_summerStartMonth > _summerEndMonth) {
                                                _summerEndMonth = _summerStartMonth;
                                              }
                                            });
                                          }),
                                          const Padding(
                                            padding: EdgeInsets.symmetric(horizontal: 8),
                                            child: Text('至', style: TextStyle(color: Colors.white54, fontSize: 12.5)),
                                          ),
                                          _buildMonthDropdown(_summerEndMonth, (val) {
                                            if (val == null) return;
                                            setState(() {
                                              _summerEndMonth = val;
                                              if (_summerEndMonth < _summerStartMonth) {
                                                _summerStartMonth = _summerEndMonth;
                                              }
                                            });
                                          }),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),

                        const SizedBox(height: 14),
                        _build24hSchedulePreviewCard(),
                        const SizedBox(height: 22),

                        AnimatedSize(
                          duration: const Duration(milliseconds: 320),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 260),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            child: _isSeasonModeEnabled
                                ? Column(
                                    key: const ValueKey('season_tou_group'),
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      _buildSectionHeader(
                                        '夏月排程',
                                        _kAccentAmber,
                                        trailingBadge: '$_summerStartMonth月–$_summerEndMonth月',
                                      ),
                                      _buildSlotCard('夏月・時段 1', _summerSlot0),
                                      _buildSlotCard('夏月・時段 2', _summerSlot1),
                                      const SizedBox(height: 12),
                                      _buildSectionHeader('非夏月排程', _kAccentBlue, trailingBadge: '其餘月份'),
                                      _buildSlotCard('非夏月・時段 1', _winterSlot0),
                                      _buildSlotCard('非夏月・時段 2', _winterSlot1),
                                    ],
                                  )
                                : Column(
                                    key: const ValueKey('all_year_tou_group'),
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      _buildSectionHeader('全年共用排程', _kAccentTeal, trailingBadge: '1月–12月'),
                                      _buildSlotCard('全年・時段 1', _winterSlot0),
                                      _buildSlotCard('全年・時段 2', _winterSlot1),
                                    ],
                                  ),
                          ),
                        ),

                        const SizedBox(height: 10),
                        ElevatedButton(
                          onPressed: _isSending
                              ? null
                              : (widget.isRootOrOwner
                                  ? _sendBatchCommands
                                  : () => _showNotice('權限不足，無法執行此功能', bgColor: Colors.orange.shade800)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _kPrimaryBtnTeal,
                            disabledBackgroundColor: Colors.white12,
                            foregroundColor: Colors.white,
                            disabledForegroundColor: Colors.white38,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            elevation: 0,
                          ),
                          child: _isSending
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                )
                              : const Text(
                                  '儲存設定',
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildMonthDropdown(int currentValue, ValueChanged<int?> onChanged) {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: _kInputFillBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: currentValue,
          dropdownColor: const Color(0xFF1E2631),
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: _kAccentTeal),
          style: const TextStyle(
            color: _kAccentTeal,
            fontWeight: FontWeight.bold,
            fontSize: 13,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
          items: List.generate(12, (index) {
            final int month = index + 1;
            return DropdownMenuItem<int>(value: month, child: Text('$month 月'));
          }),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildSlotCard(String title, TouPeriod period) {
    final String stateLabel = period.state == 0 ? '關閉' : (period.state == 1 ? '充電' : '放電');
    final Color stateColor = _getStateColor(period.state);
    final bool isDisabled = period.state == 0;
    final String timeRangeStr =
        '${TouPeriod.format24h(period.startTime)} – ${TouPeriod.format24h(period.endTime)}';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      decoration: _obsidianCardDecoration(radius: 16),
      child: Material(
        type: MaterialType.transparency,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            iconColor: _kAccentTeal,
            collapsedIconColor: Colors.white54,
            title: Row(
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const Spacer(),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: stateColor.withValues(alpha: isDisabled ? 0.10 : 0.18),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: stateColor.withValues(alpha: isDisabled ? 0.18 : 0.40),
                    ),
                  ),
                  child: Text(
                    stateLabel,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: stateColor),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  timeRangeStr,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: isDisabled ? Colors.white38 : Colors.white,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            children: [
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.22),
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          '運行模式',
                          style: TextStyle(fontSize: 12.5, color: Colors.white70, fontWeight: FontWeight.w600),
                        ),
                        _buildStateSegmentedControl(period),
                      ],
                    ),
                    const SizedBox(height: 12),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: stateColor.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: stateColor.withValues(alpha: 0.24)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            period.state == 0
                                ? Icons.power_settings_new_rounded
                                : (period.state == 1 ? Icons.bolt_rounded : Icons.electric_meter_outlined),
                            size: 16,
                            color: stateColor,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 200),
                              layoutBuilder: (currentChild, previousChildren) => Stack(
                                alignment: Alignment.centerLeft,
                                children: [...previousChildren, ?currentChild],
                              ),
                              child: Text(
                                _getStateDescription(period.state),
                                key: ValueKey('desc_${period.state}'),
                                style: const TextStyle(fontSize: 11.5, color: Colors.white70, height: 1.45),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 220),
                      opacity: isDisabled ? 0.48 : 1.0,
                      child: Row(
                        children: [
                          Expanded(
                            child: _buildCompactTimeBox(
                              label: '開始時間',
                              timeText: TouPeriod.format24h(period.startTime),
                              accentColor: _kAccentTeal,
                              onTap: () => _selectTime(context, period, true),
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Icon(Icons.arrow_forward_rounded, size: 16, color: Colors.white38),
                          ),
                          Expanded(
                            child: _buildCompactTimeBox(
                              label: '結束時間',
                              timeText: TouPeriod.format24h(period.endTime),
                              accentColor: _kAccentAmber,
                              onTap: () => _selectTime(context, period, false),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStateSegmentedControl(TouPeriod period) {
    const List<(int, String, Color)> options = [
      (0, '關閉', Color(0xFF94A3B8)),
      (1, '充電', _kAccentTeal),
      (2, '放電', _kAccentAmber),
    ];

    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: _kInputFillBg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: options.map((opt) {
          final int val = opt.$1;
          final String label = opt.$2;
          final Color activeColor = opt.$3;
          final bool isSelected = period.state == val;

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => period.state = val),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: isSelected ? activeColor : Colors.transparent,
                borderRadius: BorderRadius.circular(6.5),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: isSelected ? const Color(0xFF0A0E14) : Colors.white60,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildCompactTimeBox({
    required String label,
    required String timeText,
    required Color accentColor,
    required VoidCallback onTap,
  }) {
    return Material(
      color: _kInputFillBg,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(fontSize: 11, color: Colors.white54, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    timeText,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: 0.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              Icon(Icons.access_time_rounded, size: 17, color: accentColor.withValues(alpha: 0.85)),
            ],
          ),
        ),
      ),
    );
  }
}