import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_drawing/path_drawing.dart';
import 'package:vector_math/vector_math_64.dart' as vector_math;
import '../models/energy_path_config.dart';

typedef ChartRowMap = Map<String, dynamic>;
typedef ChartRowList = List<ChartRowMap>;
typedef _DoubleList = List<double>;
typedef _DoubleGrid = List<_DoubleList>;
typedef _ByHourMap = Map<int, ChartRowMap>;

double _toDouble(dynamic val) => double.tryParse((val ?? 0).toString()) ?? 0.0;

void _paintCanvasText(Canvas canvas, String text, Offset offset, Color color, double fontSize) {
  final TextPainter tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(color: color, fontSize: fontSize, fontWeight: FontWeight.bold),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, offset);
}

void _drawTooltipCard(
  Canvas canvas,
  Rect rect, {
  bool isDark = false,
  double bgAlpha = 0.92,
}) {
  final RRect rrect = RRect.fromRectAndRadius(rect, const Radius.circular(10));
  canvas.drawRRect(
    rrect,
    Paint()
      ..color = isDark
          ? const Color(0xFF0F172A).withValues(alpha: 0.94)
          : Colors.white.withValues(alpha: bgAlpha),
  );
  canvas.drawRRect(
    rrect,
    Paint()
      ..color = isDark
          ? Colors.white.withValues(alpha: 0.18)
          : Colors.grey.withValues(alpha: 0.25)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke,
  );
}

class _ScaledPipelineCacheEntry {
  final Path finalPath;
  final Path shadowPath;
  final List<PathMetric> metrics;

  const _ScaledPipelineCacheEntry({
    required this.finalPath,
    required this.shadowPath,
    required this.metrics,
  });
}

class EnergyFlowPainter extends CustomPainter {
  final Animation<double>? animation;
  final double progress;
  final int dcAcPowerDirection;
  final int linePowerDirection;
  final int batteryPowerDirection;
  final int loadPowerDummy;
  final double loadPower;
  final bool isDarkEnv;

  static const double offsetAdjustX = 0.0;
  static const double offsetAdjustY = 0.0;

  static const String _svgPvToInv = "M1278 385L1174.5 419.5L772.5 308L680 400V608";
  static const String _svgGridToInv = "M632 676.5L244 541.5";
  static const String _svgInvToLoad = "M730 738.5L864 785";
  static const String _svgInvToBat = "M632 738.5L593.5 725V828.5L610.5 834.5";

  static final Map<String, Path> _cachedBasePaths = {
    _svgPvToInv: parseSvgPathData(_svgPvToInv),
    _svgGridToInv: parseSvgPathData(_svgGridToInv),
    _svgInvToLoad: parseSvgPathData(_svgInvToLoad),
    _svgInvToBat: parseSvgPathData(_svgInvToBat),
  };

  // 🎯 依畫布尺寸快取縮放後的 Path 與 PathMetric，避免 60fps 每幀重複矩陣轉換與幾何拆解
  static Size? _lastCachedSize;
  static final Map<String, _ScaledPipelineCacheEntry> _scaledCache = {};

  static const _DoubleGrid _leaderLines = [
    [223.0, 238.0, 223.0, 70.0],     // 電網
    [1855.0, 225.0, 1855.0, 70.0],   // 太陽能
    [675.0, 995.0, 675.0, 1195.0],   // 電池
    [1720.0, 920.0, 1720.0, 1195.0], // 負載
  ];

  static const _DoubleList _cometStepAlphas = [0.05, 0.07, 0.09, 0.12, 0.16, 0.20, 0.25, 0.34];
  static const _DoubleGrid _webHeadLayers = [
    [6.5, 0.15],
    [4.5, 0.28],
    [3.0, 0.48],
  ];

  EnergyFlowPainter({
    this.animation,
    this.progress = 0.0,
    this.dcAcPowerDirection = 1,
    this.linePowerDirection = 1,
    this.batteryPowerDirection = 1,
    this.loadPowerDummy = 0,
    this.loadPower = 0.0,
    this.isDarkEnv = false,
  }) : super(repaint: animation);

  static void _ensureScaledPaths(Size size, double scaleX, double scaleY, double strokeScale) {
    if (_lastCachedSize == size && _scaledCache.length == _cachedBasePaths.length) {
      return;
    }
    _lastCachedSize = size;
    _scaledCache.clear();

    final Matrix4 transformMatrix = Matrix4.identity()
      ..translateByVector3(
        vector_math.Vector3(offsetAdjustX * scaleX, offsetAdjustY * scaleY, 0.0),
      )
      ..scaleByVector3(vector_math.Vector3(scaleX, scaleY, 1.0));

    final Offset shadowOffset = Offset(3.5 * strokeScale, 2.0 * strokeScale);

    _cachedBasePaths.forEach((String svgKey, Path basePath) {
      final Path finalPath = basePath.transform(transformMatrix.storage);
      final Path shadowPath = finalPath.shift(shadowOffset);
      final List<PathMetric> metrics =
          finalPath.computeMetrics().toList(growable: false);
      _scaledCache[svgKey] = _ScaledPipelineCacheEntry(
        finalPath: finalPath,
        shadowPath: shadowPath,
        metrics: metrics,
      );
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double activeProgress = animation?.value ?? progress;

    const double designWidth = 2648.0;
    const double designHeight = 1353.0;
    final double scaleX = size.width / designWidth;
    final double scaleY = size.height / designHeight;

    final double pathScale = size.width / 390.0;
    final double strokeScale = pathScale <= 1.0
        ? pathScale.clamp(0.85, 1.0)
        : (1.0 + (pathScale - 1.0) * 0.25).clamp(1.0, 1.15);

    _ensureScaledPaths(size, scaleX, scaleY, strokeScale);

    final Color leaderColor = Colors.white.withValues(alpha: isDarkEnv ? 0.45 : 0.75);
    final Paint leaderPaint = Paint()
      ..color = leaderColor
      ..strokeWidth = 1.2 * strokeScale
      ..strokeCap = StrokeCap.round;
    final Paint dotPaint = Paint()..color = leaderColor;

    for (final line in _leaderLines) {
      final Offset pDevice = Offset(line[0] * scaleX, line[1] * scaleY);
      final Offset pCard = Offset(line[2] * scaleX, line[3] * scaleY);
      canvas.drawLine(pDevice, pCard, leaderPaint);
      canvas.drawCircle(pDevice, 2.4 * strokeScale, dotPaint);
    }

    final Color darkLineColor = isDarkEnv
        ? const Color(0xFF94A3B8).withValues(alpha: 0.40)
        : const Color(0xFF334155).withValues(alpha: 0.65);

    final int gridPhase = (linePowerDirection == 2) ? 2 : 1;
    final int batPhase = (batteryPowerDirection == 1) ? 2 : 1;

    final List<EnergyPathConfig> pathConfigs = [
      EnergyPathConfig(
        svgPath: _svgPvToInv,
        baseLineColor: darkLineColor,
        particleColor: const Color(0xFFF59E0B),
        isReverse: false,
        isActive: dcAcPowerDirection != 0,
        phase: 1,
      ),
      EnergyPathConfig(
        svgPath: _svgGridToInv,
        baseLineColor: darkLineColor,
        particleColor: const Color(0xFF38BDF8),
        isReverse: linePowerDirection == 1,
        isActive: linePowerDirection != 0,
        phase: gridPhase,
      ),
      EnergyPathConfig(
        svgPath: _svgInvToLoad,
        baseLineColor: darkLineColor,
        particleColor: const Color(0xFF2DD4BF),
        isReverse: false,
        isActive: loadPower > 0.01,
        phase: 2,
      ),
      EnergyPathConfig(
        svgPath: _svgInvToBat,
        baseLineColor: darkLineColor,
        particleColor: const Color(0xFF10B981),
        isReverse: batteryPowerDirection == 2,
        isActive: batteryPowerDirection != 0,
        phase: batPhase,
      ),
    ];

    final bool hasActivePhase1 =
        pathConfigs.any((c) => c.isActive && c.phase == 1);
    final bool hasActivePhase2 =
        pathConfigs.any((c) => c.isActive && c.phase == 2);
    final bool useSequentialRelay = hasActivePhase1 && hasActivePhase2;
    const double phaseSplit = 0.58;

    for (final config in pathConfigs) {
      final _ScaledPipelineCacheEntry? cached = _scaledCache[config.svgPath];
      if (cached == null) continue;

      final Path finalPath = cached.finalPath;
      final Path shadowPath = cached.shadowPath;

      if (!kIsWeb) {
        canvas.drawPath(
          shadowPath,
          Paint()
            ..color = Colors.black.withValues(alpha: 0.28)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.8 * strokeScale
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3.0 * strokeScale),
        );
      } else {
        for (double w = 6.0; w >= 2.5; w -= 1.75) {
          canvas.drawPath(
            shadowPath,
            Paint()
              ..color = Colors.black.withValues(alpha: 0.07)
              ..style = PaintingStyle.stroke
              ..strokeWidth = w * strokeScale
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round,
          );
        }
      }

      if (config.isActive) {
        final Paint activeGlowPaint = Paint()
          ..color = config.particleColor.withValues(alpha: kIsWeb ? 0.16 : 0.22)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (kIsWeb ? 5.0 : 4.6) * strokeScale
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        if (!kIsWeb) {
          activeGlowPaint.maskFilter = MaskFilter.blur(BlurStyle.normal, 2.5 * strokeScale);
        }
        canvas.drawPath(finalPath, activeGlowPaint);
      }

      canvas.drawPath(
        finalPath,
        Paint()
          ..color = config.isActive
              ? Color.lerp(config.baseLineColor, config.particleColor, 0.52)!
              : config.baseLineColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6 * strokeScale
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

      if (!config.isActive) continue;

      double localProgress = activeProgress;
      if (useSequentialRelay) {
        if (config.phase == 1) {
          if (activeProgress > phaseSplit) continue;
          localProgress = (activeProgress / phaseSplit).clamp(0.0, 1.0);
        } else if (config.phase == 2) {
          if (activeProgress <= phaseSplit) continue;
          localProgress =
              ((activeProgress - phaseSplit) / (1.0 - phaseSplit)).clamp(0.0, 1.0);
        }
      }

      for (final PathMetric pathMetric in cached.metrics) {
        final double totalLength = pathMetric.length;
        if (totalLength <= 1.0) continue;

        final double beamLength = (totalLength * 0.55).clamp(14.0 * strokeScale, 80.0 * pathScale);
        final double travelDist = localProgress * (totalLength + beamLength);
        final double headOffset = config.isReverse ? (totalLength - travelDist) : travelDist;

        if (!kIsWeb) {
          final double glowStart = (config.isReverse ? headOffset : headOffset - beamLength).clamp(0.0, totalLength);
          final double glowEnd = (config.isReverse ? headOffset + beamLength : headOffset).clamp(0.0, totalLength);
          if (glowEnd - glowStart > 0.5) {
            canvas.drawPath(
              pathMetric.extractPath(glowStart, glowEnd),
              Paint()
                ..color = config.particleColor.withValues(alpha: 0.38)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 4.2 * strokeScale
                ..strokeCap = StrokeCap.round
                ..strokeJoin = StrokeJoin.round
                ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2.8 * strokeScale),
            );
          }
        }

        final int cometSteps = _cometStepAlphas.length;
        for (int i = 0; i < cometSteps; i++) {
          final double frac = i / cometSteps;
          final double segStart = (!config.isReverse
                  ? headOffset - beamLength * (1.0 - frac)
                  : headOffset)
              .clamp(0.0, totalLength);
          final double segEnd = (!config.isReverse
                  ? headOffset
                  : headOffset + beamLength * (1.0 - frac))
              .clamp(0.0, totalLength);

          if (segEnd - segStart <= 0.3) continue;

          final double widthFactor = 1.5 + (1.4 * (i / (cometSteps - 1)));
          canvas.drawPath(
            pathMetric.extractPath(segStart, segEnd),
            Paint()
              ..color = Color.lerp(config.particleColor, Colors.white, i == cometSteps - 1 ? 0.35 : 0.0)!
                  .withValues(alpha: _cometStepAlphas[i])
              ..style = PaintingStyle.stroke
              ..strokeWidth = widthFactor * strokeScale
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round,
          );
        }

        if (headOffset > 0.0 && headOffset < totalLength) {
          final double edgeZone = (totalLength * 0.14).clamp(2.5, 16.0);
          double headFade = 1.0;
          if (headOffset < edgeZone) {
            headFade = (headOffset / edgeZone).clamp(0.0, 1.0);
          } else if (headOffset > totalLength - edgeZone) {
            headFade = ((totalLength - headOffset) / edgeZone).clamp(0.0, 1.0);
          }

          final Tangent? headTangent = pathMetric.getTangentForOffset(headOffset);
          if (headTangent != null) {
            final Offset headPos = headTangent.position;
            if (!kIsWeb) {
              canvas.drawCircle(
                headPos,
                5.0 * strokeScale,
                Paint()
                  ..color = config.particleColor.withValues(alpha: 0.85 * headFade)
                  ..maskFilter = MaskFilter.blur(BlurStyle.normal, 4.5 * strokeScale),
              );
            } else {
              for (final layer in _webHeadLayers) {
                canvas.drawCircle(
                  headPos,
                  layer[0] * strokeScale,
                  Paint()..color = config.particleColor.withValues(alpha: layer[1] * headFade),
                );
              }
            }
            canvas.drawCircle(
              headPos,
              2.0 * strokeScale,
              Paint()..color = Colors.white.withValues(alpha: headFade),
            );
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant EnergyFlowPainter oldDelegate) =>
      oldDelegate.animation != animation ||
      (animation == null && oldDelegate.progress != progress) ||
      oldDelegate.dcAcPowerDirection != dcAcPowerDirection ||
      oldDelegate.linePowerDirection != linePowerDirection ||
      oldDelegate.batteryPowerDirection != batteryPowerDirection ||
      oldDelegate.loadPower != loadPower ||
      oldDelegate.isDarkEnv != isDarkEnv;
}

class _CachedPowerHitData {
  final ChartRowList historyTest;
  final ChartRowList historyInvPs;
  final String chartMode;
  final double? maxY;
  final Size size;
  final List<Offset> line1Points;
  final List<Offset> line3Points;
  final List<Offset> line4Points;

  const _CachedPowerHitData({
    required this.historyTest,
    required this.historyInvPs,
    required this.chartMode,
    required this.maxY,
    required this.size,
    required this.line1Points,
    required this.line3Points,
    required this.line4Points,
  });

  bool matches(
    ChartRowList test,
    ChartRowList invPs,
    String mode,
    double? targetMaxY,
    Size targetSize,
  ) {
    return identical(historyTest, test) &&
        identical(historyInvPs, invPs) &&
        chartMode == mode &&
        maxY == targetMaxY &&
        size == targetSize;
  }
}

double _calcChartTimeX(String rawTime, double leftMargin, double chartWidth) {
  if (rawTime.length < 19) return leftMargin;
  final int hour = int.tryParse(rawTime.substring(11, 13)) ?? 0;
  final int minute = int.tryParse(rawTime.substring(14, 16)) ?? 0;
  final int second = int.tryParse(rawTime.substring(17, 19)) ?? 0;
  return leftMargin + chartWidth * ((hour * 3600 + minute * 60 + second) / 86400.0);
}

class DualAxisPowerChartPainter extends CustomPainter {
  final ChartRowList historyTest;
  final ChartRowList historyInvPs;
  final String chartMode;
  final Offset? touchPosition;
  final double? maxY;
  final String tariffMode;
  final DateTime selectedDate;
  final bool isDarkTheme;
  final bool drawTouchOverlay;

  // 🎯 快取最新一次底圖計算出的 X 座標錨點，供上層 Tooltip 畫筆於滑動時零成本直接查表
  static _CachedPowerHitData? _lastHitCache;

  DualAxisPowerChartPainter({
    required this.historyTest,
    required this.historyInvPs,
    required this.chartMode,
    this.touchPosition,
    this.maxY,
    required this.tariffMode,
    required this.selectedDate,
    this.isDarkTheme = false,
    this.drawTouchOverlay = true,
  });

  Color _getTouBackgroundColor(int hour) {
    if (tariffMode == '一般累進表燈(住商)') return Colors.transparent;

    final bool isSummer = selectedDate.month >= 6 && selectedDate.month <= 9;
    final int wd = selectedDate.weekday;
    final bool isWeekday = wd <= 5;
    final bool isNonSummerActive = (hour >= 6 && hour < 11) || hour >= 14;

    final double alpha = isDarkTheme ? 0.11 : 0.08;
    final Color peak = const Color(0xFFF87171).withValues(alpha: alpha);
    final Color midPeak = const Color(0xFFFBBF24).withValues(alpha: alpha);
    final Color offPeak = const Color(0xFF2DD4BF).withValues(alpha: isDarkTheme ? 0.07 : 0.08);

    switch (tariffMode) {
      case '簡易型(二段式)':
        if (isSummer) return (isWeekday && hour >= 9) ? peak : offPeak;
        return (isWeekday && isNonSummerActive) ? peak : offPeak;
      case '簡易型(三段式)':
        if (isSummer) {
          if (!isWeekday) return offPeak;
          if (hour >= 16) return peak;
          return hour >= 9 ? midPeak : offPeak;
        }
        return (isWeekday && isNonSummerActive) ? midPeak : offPeak;
      case '標準型(二段式)':
        if (isSummer) {
          if (isWeekday && hour >= 9) return peak;
          return (wd == 6 && hour >= 9) ? midPeak : offPeak;
        }
        if (isWeekday && isNonSummerActive) return peak;
        return (wd == 6 && isNonSummerActive) ? midPeak : offPeak;
      case '標準型(三段式)':
        if (isSummer) {
          if (isWeekday) {
            if (hour >= 16) return peak;
            return hour >= 9 ? midPeak : offPeak;
          }
          return (wd == 6 && hour >= 9) ? midPeak : offPeak;
        }
        return ((isWeekday || wd == 6) && isNonSummerActive) ? midPeak : offPeak;
      default:
        return Colors.transparent;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    const double leftMargin = 30.0;
    const double rightMargin = 20.0;
    const double topMargin = 20.0;
    const double bottomMargin = 30.0;

    final double chartWidth = size.width - leftMargin - rightMargin;
    final double chartHeight = size.height - topMargin - bottomMargin;
    final double midY = topMargin + (chartHeight / 2.0);
    final double bottomY = topMargin + chartHeight;

    final Color axisLabelColor = isDarkTheme ? Colors.white54 : Colors.black38;
    final Color tempLineColor = isDarkTheme ? const Color(0xFF94A3B8) : const Color(0xFF424242);
    final Color batCapColor = isDarkTheme ? const Color(0xFF2DD4BF) : const Color(0xFF0D9488);
    final Color batCurColor = isDarkTheme ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED);
    final Color gridV1Color = isDarkTheme ? const Color(0xFF94A3B8) : const Color(0xFF9E9E9E);
    final Color gridV2Color = isDarkTheme ? const Color(0xFFE2E8F0) : const Color(0xFFE0E0E0);
    final Color powerBlueColor = isDarkTheme ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);

    double computedMaxKw = maxY ?? 12.0;
    double computedMaxTemp = 40.0;
    double computedMinTemp = 0.0;

    if (chartMode == 'overview') {
      double maxW = 0.0;
      double maxTemp = -100.0;
      double minTemp = 100.0;

      for (final item in historyInvPs) {
        final double load = _toDouble(item['ac_out_total_active_power']).abs();
        final double solar = (_toDouble(item['solar1_input_power']) + _toDouble(item['solar2_input_power'])).abs();
        final double acIn = _toDouble(item['ac_in_total_active_power']).abs();
        if (load > maxW) maxW = load;
        if (solar > maxW) maxW = solar;
        if (acIn > maxW) maxW = acIn;
      }
      for (final item in historyTest) {
        final double batW = (_toDouble(item['battery_voltage']) * _toDouble(item['battery_current'])).abs();
        if (batW > maxW) maxW = batW;

        final double temp = _toDouble(item['inner_temp']);
        if (temp > maxTemp) maxTemp = temp;
        if (temp < minTemp) minTemp = temp;
      }

      final double maxKwVal = maxW / 1000.0;
      if (maxKwVal <= 0.0) {
        computedMaxKw = 1.0;
      } else if (maxKwVal < 1.0) {
        computedMaxKw = (maxKwVal * 2).ceil() / 2.0;
      } else {
        computedMaxKw = maxKwVal.ceilToDouble();
      }

      if (maxTemp != -100.0 && minTemp != 100.0) {
        computedMaxTemp = ((maxTemp / 10.0).ceil() * 10.0).clamp(-30.0, 100.0);
        computedMinTemp = ((minTemp / 10.0).floor() * 10.0).clamp(-30.0, 100.0);
        if (computedMaxTemp == computedMinTemp) {
          computedMaxTemp = (computedMaxTemp + 10.0).clamp(-30.0, 100.0);
          computedMinTemp = (computedMinTemp - 10.0).clamp(-30.0, 100.0);
        }
      }
    } else if (chartMode == 'home' || chartMode == 'grid') {
      final String powerKey = chartMode == 'home' ? 'ac_out_total_active_power' : 'ac_in_total_active_power';
      double maxW = 0.0;
      for (final item in historyInvPs) {
        final double p = _toDouble(item[powerKey]).abs();
        if (p > maxW) maxW = p;
      }
      final double maxKwVal = maxW / 1000.0;
      computedMaxKw = maxKwVal <= 0 ? 15.0 : (maxKwVal.ceilToDouble() + 2.0).clamp(0.0, 15.0);
    }

    if (tariffMode != '一般累進表燈(住商)') {
      final Paint bgPaint = Paint();
      for (int h = 0; h < 24; h++) {
        final Color bgColor = _getTouBackgroundColor(h);
        if (bgColor != Colors.transparent) {
          bgPaint.color = bgColor;
          canvas.drawRect(
            Rect.fromLTRB(
              leftMargin + chartWidth * (h / 24.0),
              topMargin,
              leftMargin + chartWidth * ((h + 1) / 24.0),
              bottomY,
            ),
            bgPaint,
          );
        }
      }
    }

    final Paint defaultGridPaint = Paint()
      ..color = isDarkTheme ? Colors.white.withValues(alpha: 0.08) : Colors.grey.withValues(alpha: 0.15)
      ..strokeWidth = 1.0;
    final Paint zeroGridPaint = Paint()
      ..color = isDarkTheme ? Colors.white.withValues(alpha: 0.28) : Colors.grey.withValues(alpha: 0.45)
      ..strokeWidth = 1.2;

    if (chartMode == 'battery') {
      for (int i = 0; i <= 4; i++) {
        final double y = topMargin + (chartHeight / 4.0) * i;
        canvas.drawLine(Offset(leftMargin, y), Offset(size.width - rightMargin, y), i == 2 ? zeroGridPaint : defaultGridPaint);
        _paintCanvasText(canvas, '${100 - i * 25}', Offset(5, y - 6), axisLabelColor, 9);
        _paintCanvasText(canvas, '${100 - i * 50}', Offset(size.width - rightMargin + 5, y - 6), axisLabelColor, 9);
      }
      _paintCanvasText(canvas, '%', const Offset(10, 0), axisLabelColor, 9);
      _paintCanvasText(canvas, 'A', Offset(size.width - rightMargin + 10, 0), axisLabelColor, 9);
    } else if (chartMode == 'overview') {
      for (int i = 0; i <= 4; i++) {
        final double y = topMargin + (chartHeight / 4.0) * i;
        final double val = computedMaxKw - i * (computedMaxKw / 2.0);
        canvas.drawLine(Offset(leftMargin, y), Offset(size.width - rightMargin, y), val.abs() < 0.01 ? zeroGridPaint : defaultGridPaint);

        final String label = val.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
        _paintCanvasText(canvas, label, Offset(5, y - 6), axisLabelColor, 9);

        final double tempVal = computedMaxTemp - i * ((computedMaxTemp - computedMinTemp) / 4.0);
        _paintCanvasText(canvas, '${tempVal.toInt()}', Offset(size.width - rightMargin + 5, y - 6), axisLabelColor, 9);
      }
      _paintCanvasText(canvas, 'kW', const Offset(10, 0), axisLabelColor, 9);
      _paintCanvasText(canvas, '°C', Offset(size.width - rightMargin + 10, 0), axisLabelColor, 9);
    } else if (chartMode == 'grid' || chartMode == 'home') {
      for (int i = 0; i <= 5; i++) {
        final double y = topMargin + (chartHeight / 5.0) * i;
        canvas.drawLine(Offset(leftMargin, y), Offset(size.width - rightMargin, y), i == 5 ? zeroGridPaint : defaultGridPaint);

        final double ratio = (5 - i) / 5.0;
        _paintCanvasText(canvas, '${(240 * ratio).toInt()}', Offset(5, y - 6), axisLabelColor, 9);

        final String label = (computedMaxKw * ratio).toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
        _paintCanvasText(canvas, label, Offset(size.width - rightMargin + 5, y - 6), axisLabelColor, 9);
      }
      _paintCanvasText(canvas, 'V', const Offset(10, 0), axisLabelColor, 9);
      _paintCanvasText(canvas, 'kW', Offset(size.width - rightMargin + 10, 0), axisLabelColor, 9);
    } else {
      final double maxLeft = maxY ?? 6000.0;
      for (int i = 0; i <= 5; i++) {
        final double y = topMargin + (chartHeight / 5.0) * i;
        canvas.drawLine(Offset(leftMargin, y), Offset(size.width - rightMargin, y), i == 5 ? zeroGridPaint : defaultGridPaint);
        if (chartMode == 'solar') {
          _paintCanvasText(canvas, '${(maxLeft * ((5 - i) / 5.0)).toInt()}', Offset(5, y - 6), axisLabelColor, 9);
        }
      }
      if (chartMode == 'solar') {
        _paintCanvasText(canvas, 'W', const Offset(10, 0), axisLabelColor, 9);
      }
    }

    const List<String> timeLabels = ['00:00', '04:00', '08:00', '12:00', '16:00', '20:00', '24:00'];
    for (int i = 0; i < timeLabels.length; i++) {
      final double x = leftMargin + (chartWidth / (timeLabels.length - 1)) * i;
      _paintCanvasText(canvas, timeLabels[i], Offset(x - 14, bottomY + 6), axisLabelColor, 9);
    }

    final List<Offset> line1Points = [];
    final List<Offset> line2Points = [];
    final List<Offset> line3Points = [];
    final List<Offset> line4Points = [];
    final List<Offset> line5Points = [];

    double clampY(double y) => y.clamp(topMargin, bottomY);

    for (final item in historyInvPs) {
      final double x = _calcChartTimeX(item['created_at']?.toString() ?? '', leftMargin, chartWidth);
      if (chartMode == 'overview') {
        final double load = _toDouble(item['ac_out_total_active_power']);
        final double solar = _toDouble(item['solar1_input_power']) + _toDouble(item['solar2_input_power']);
        final double acIn = _toDouble(item['ac_in_total_active_power']);

        line1Points.add(Offset(x, clampY(midY - ((load / 1000.0) / computedMaxKw) * (chartHeight / 2.0))));
        line2Points.add(Offset(x, clampY(midY - ((solar / 1000.0) / computedMaxKw) * (chartHeight / 2.0))));
        line3Points.add(Offset(x, clampY(midY - ((acIn / 1000.0) / computedMaxKw) * (chartHeight / 2.0))));
      } else if (chartMode == 'home') {
        final double loadW = _toDouble(item['ac_out_total_active_power']);
        line3Points.add(Offset(x, clampY(bottomY - ((loadW / 1000.0) / computedMaxKw) * chartHeight)));
      } else if (chartMode == 'solar') {
        final double s1 = _toDouble(item['solar1_input_power']);
        final double s2 = _toDouble(item['solar2_input_power']);
        final double maxLeft = maxY ?? 6000.0;
        line1Points.add(Offset(x, clampY(bottomY - (s1 / maxLeft) * chartHeight)));
        line2Points.add(Offset(x, clampY(bottomY - (s2 / maxLeft) * chartHeight)));
      } else if (chartMode == 'grid') {
        final double acInW = _toDouble(item['ac_in_total_active_power']);
        line3Points.add(Offset(x, clampY(bottomY - ((acInW / 1000.0) / computedMaxKw) * chartHeight)));
      }
    }

    for (final item in historyTest) {
      final double x = _calcChartTimeX(item['created_at']?.toString() ?? '', leftMargin, chartWidth);
      if (chartMode == 'battery') {
        final double cap = _toDouble(item['battery_capacity']);
        final double batI = _toDouble(item['battery_current']);
        line1Points.add(Offset(x, clampY(bottomY - (cap / 100.0) * chartHeight)));
        line2Points.add(Offset(x, clampY(midY - (batI / 100.0) * (chartHeight / 2.0))));
      } else if (chartMode == 'home') {
        line1Points.add(Offset(x, clampY(bottomY - (_toDouble(item['ac_out_v_r']) / 240.0) * chartHeight)));
        line2Points.add(Offset(x, clampY(bottomY - (_toDouble(item['ac_out_v_s']) / 240.0) * chartHeight)));
      } else if (chartMode == 'grid') {
        line1Points.add(Offset(x, clampY(bottomY - (_toDouble(item['ac_in_v_r']) / 240.0) * chartHeight)));
        line2Points.add(Offset(x, clampY(bottomY - (_toDouble(item['ac_in_v_s']) / 240.0) * chartHeight)));
      } else if (chartMode == 'overview') {
        final double batP = _toDouble(item['battery_voltage']) * _toDouble(item['battery_current']);
        line4Points.add(Offset(x, clampY(midY - ((batP / 1000.0) / computedMaxKw) * (chartHeight / 2.0))));

        final double temp = _toDouble(item['inner_temp']);
        final double tempRatio = (temp - computedMinTemp) / (computedMaxTemp - computedMinTemp);
        line5Points.add(Offset(x, clampY(bottomY - (tempRatio * chartHeight))));
      }
    }

    _lastHitCache = _CachedPowerHitData(
      historyTest: historyTest,
      historyInvPs: historyInvPs,
      chartMode: chartMode,
      maxY: maxY,
      size: size,
      line1Points: line1Points,
      line3Points: line3Points,
      line4Points: line4Points,
    );

    switch (chartMode) {
      case 'battery':
        _drawLineSeries(canvas, line1Points, batCapColor, bottomY);
        _drawLineSeries(canvas, line2Points, batCurColor, midY);
        break;
      case 'grid':
        _drawLineSeries(canvas, line1Points, gridV1Color, bottomY);
        _drawLineSeries(canvas, line2Points, gridV2Color, bottomY);
        _drawLineSeries(canvas, line3Points, const Color(0xFFFF5252), bottomY);
        break;
      case 'home':
        _drawLineSeries(canvas, line1Points, const Color(0xFFD6B899), bottomY);
        _drawLineSeries(canvas, line2Points, const Color(0xFFF3E5AB), bottomY);
        _drawLineSeries(canvas, line3Points, powerBlueColor, bottomY);
        break;
      case 'solar':
        _drawLineSeries(canvas, line1Points, const Color(0xFFFB923C), bottomY);
        _drawLineSeries(canvas, line2Points, powerBlueColor, bottomY);
        break;
      case 'overview':
        _drawLineSeries(canvas, line1Points, const Color(0xFF60A5FA), midY);
        _drawLineSeries(canvas, line2Points, const Color(0xFFFBBF24), midY);
        _drawLineSeries(canvas, line3Points, const Color(0xFFF87171), midY);
        _drawLineSeries(canvas, line4Points, const Color(0xFF34D399), midY);
        _drawLineSeries(canvas, line5Points, tempLineColor, bottomY, isDashed: true, showFill: false);
        break;
    }

    if (drawTouchOverlay && touchPosition != null) {
      _paintPowerTouchOverlay(
        canvas: canvas,
        size: size,
        touchPos: touchPosition!,
        chartMode: chartMode,
        isDarkTheme: isDarkTheme,
        historyTest: historyTest,
        historyInvPs: historyInvPs,
        line1Points: line1Points,
        line3Points: line3Points,
        line4Points: line4Points,
      );
    }
  }

  void _drawLineSeries(
    Canvas canvas,
    List<Offset> points,
    Color color,
    double baselineY, {
    bool isDashed = false,
    bool showFill = true,
  }) {
    if (points.isEmpty) return;

    final Path path = Path()..moveTo(points.first.dx, points.first.dy);
    for (int i = 1; i < points.length; i++) {
      path.lineTo(points[i].dx, points[i].dy);
    }

    if (showFill) {
      final Path fillPath = Path.from(path)
        ..lineTo(points.last.dx, baselineY)
        ..lineTo(points.first.dx, baselineY)
        ..close();

      canvas.drawPath(
        fillPath,
        Paint()
          ..style = PaintingStyle.fill
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: isDarkTheme ? 0.28 : 0.35),
              color.withValues(alpha: 0.02),
            ],
          ).createShader(fillPath.getBounds()),
      );
    }

    final Paint strokePaint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(
      isDashed ? dashPath(path, dashArray: CircularIntervalList<double>([4.0, 4.0])) : path,
      strokePaint,
    );
  }

  @override
  bool shouldRepaint(covariant DualAxisPowerChartPainter oldDelegate) =>
      (drawTouchOverlay && oldDelegate.touchPosition != touchPosition) ||
      oldDelegate.drawTouchOverlay != drawTouchOverlay ||
      oldDelegate.chartMode != chartMode ||
      oldDelegate.tariffMode != tariffMode ||
      oldDelegate.maxY != maxY ||
      oldDelegate.selectedDate != selectedDate ||
      oldDelegate.isDarkTheme != isDarkTheme ||
      oldDelegate.historyInvPs != historyInvPs ||
      oldDelegate.historyTest != historyTest;
}

void _paintPowerTouchOverlay({
  required Canvas canvas,
  required Size size,
  required Offset touchPos,
  required String chartMode,
  required bool isDarkTheme,
  required ChartRowList historyTest,
  required ChartRowList historyInvPs,
  required List<Offset> line1Points,
  required List<Offset> line3Points,
  required List<Offset> line4Points,
}) {
  const double leftMargin = 30.0;
  const double rightMargin = 20.0;
  const double topMargin = 20.0;
  const double bottomMargin = 30.0;
  final double bottomY = size.height - bottomMargin;

  final List<Offset> anchorPoints = line1Points.isNotEmpty ? line1Points : line3Points;
  if (anchorPoints.isEmpty) return;

  final double touchX = touchPos.dx;
  if (touchX < leftMargin || touchX > size.width - rightMargin) return;

  int closestIndex = 0;
  double minDistance = double.infinity;
  for (int i = 0; i < anchorPoints.length; i++) {
    final double dist = (anchorPoints[i].dx - touchX).abs();
    if (dist < minDistance) {
      minDistance = dist;
      closestIndex = i;
    }
  }

  final double targetX = anchorPoints[closestIndex].dx;
  canvas.drawLine(
    Offset(targetX, topMargin),
    Offset(targetX, bottomY),
    Paint()
      ..color = (isDarkTheme ? const Color(0xFF2DD4BF) : Colors.teal).withValues(alpha: 0.75)
      ..strokeWidth = 1.2,
  );

  final bool useInvPsAsPrimary =
      chartMode == 'overview' || chartMode == 'solar' || line1Points.isEmpty;
  final ChartRowList primaryList = useInvPsAsPrimary ? historyInvPs : historyTest;
  final ChartRowMap itemData = primaryList.isNotEmpty
      ? primaryList[closestIndex.clamp(0, primaryList.length - 1)]
      : const {};

  final String rawTime = itemData['created_at']?.toString() ?? '';
  final String timeStr = rawTime.length >= 19 ? rawTime.substring(11, 19) : '00:00:00';

  const double tooltipW = 152.0;
  final double tooltipH = chartMode == 'overview' ? 122.0 : (chartMode == 'solar' ? 65.0 : 85.0);
  final double tooltipX = (targetX + tooltipW + 10 > size.width) ? targetX - tooltipW - 10 : targetX + 10;
  const double tooltipY = topMargin + 10;

  final Color tempLineColor = isDarkTheme ? const Color(0xFF94A3B8) : const Color(0xFF424242);
  final Color batCapColor = isDarkTheme ? const Color(0xFF2DD4BF) : const Color(0xFF0D9488);
  final Color batCurColor = isDarkTheme ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED);
  final Color gridV1Color = isDarkTheme ? const Color(0xFF94A3B8) : const Color(0xFF9E9E9E);
  final Color powerBlueColor = isDarkTheme ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);

  _drawTooltipCard(canvas, Rect.fromLTWH(tooltipX, tooltipY, tooltipW, tooltipH), isDark: isDarkTheme, bgAlpha: 0.90);
  _paintCanvasText(canvas, '🕒 $timeStr', Offset(tooltipX + 10, tooltipY + 8), isDarkTheme ? Colors.white : Colors.black87, 10);

  if (chartMode == 'battery') {
    _paintCanvasText(canvas, '電池容量: ${itemData['battery_capacity'] ?? '--'} %', Offset(tooltipX + 10, tooltipY + 28), batCapColor, 10);
    _paintCanvasText(canvas, '電池電流: ${itemData['battery_current'] ?? '--'} A', Offset(tooltipX + 10, tooltipY + 48), batCurColor, 10);
  } else if (chartMode == 'home') {
    _paintCanvasText(canvas, 'L1輸出電壓: ${itemData['ac_out_v_r'] ?? '--'} V', Offset(tooltipX + 10, tooltipY + 26), const Color(0xFFD6B899), 10);
    _paintCanvasText(canvas, 'L2輸出電壓: ${itemData['ac_out_v_s'] ?? '--'} V', Offset(tooltipX + 10, tooltipY + 42), isDarkTheme ? const Color(0xFFFDE68A) : const Color(0xFFC4A484), 10);
    final String outPower = historyInvPs.isNotEmpty
        ? (historyInvPs[closestIndex.clamp(0, historyInvPs.length - 1)]['ac_out_total_active_power']?.toString() ?? '--')
        : '--';
    _paintCanvasText(canvas, '輸出功率: $outPower W', Offset(tooltipX + 10, tooltipY + 58), powerBlueColor, 10);
  } else if (chartMode == 'grid') {
    _paintCanvasText(canvas, 'L1輸入電壓: ${itemData['ac_in_v_r'] ?? '--'} V', Offset(tooltipX + 10, tooltipY + 26), gridV1Color, 10);
    _paintCanvasText(canvas, 'L2輸入電壓: ${itemData['ac_in_v_s'] ?? '--'} V', Offset(tooltipX + 10, tooltipY + 42), isDarkTheme ? Colors.white70 : Colors.black54, 10);
    final String inPower = historyInvPs.isNotEmpty
        ? (historyInvPs[closestIndex.clamp(0, historyInvPs.length - 1)]['ac_in_total_active_power']?.toString() ?? '--')
        : '--';
    _paintCanvasText(canvas, '輸入功率: $inPower W', Offset(tooltipX + 10, tooltipY + 58), const Color(0xFFF87171), 10);
  } else if (chartMode == 'solar') {
    _paintCanvasText(canvas, 'MPPT 1: ${itemData['solar1_input_power'] ?? '--'} W', Offset(tooltipX + 10, tooltipY + 26), const Color(0xFFFB923C), 10);
    _paintCanvasText(canvas, 'MPPT 2: ${itemData['solar2_input_power'] ?? '--'} W', Offset(tooltipX + 10, tooltipY + 42), powerBlueColor, 10);
  } else if (chartMode == 'overview') {
    final double load = _toDouble(itemData['ac_out_total_active_power']);
    final double solar = _toDouble(itemData['solar1_input_power']) + _toDouble(itemData['solar2_input_power']);
    final double acIn = historyInvPs.isNotEmpty
        ? _toDouble(historyInvPs[closestIndex.clamp(0, historyInvPs.length - 1)]['ac_in_total_active_power'])
        : 0.0;

    double batP = 0.0;
    double tempVal = 0.0;
    if (historyTest.isNotEmpty && line4Points.isNotEmpty) {
      int bestTestIdx = 0;
      double minXDiff = double.infinity;
      for (int i = 0; i < line4Points.length; i++) {
        final double diff = (line4Points[i].dx - targetX).abs();
        if (diff < minXDiff) {
          minXDiff = diff;
          bestTestIdx = i;
        }
      }
      batP = _toDouble(historyTest[bestTestIdx]['battery_voltage']) * _toDouble(historyTest[bestTestIdx]['battery_current']);
      tempVal = _toDouble(historyTest[bestTestIdx]['inner_temp']);
    }

    _paintCanvasText(canvas, '電網: ${acIn.toStringAsFixed(0)} W', Offset(tooltipX + 10, tooltipY + 26), const Color(0xFFF87171), 10);
    _paintCanvasText(canvas, '負載: ${load.toStringAsFixed(0)} W', Offset(tooltipX + 10, tooltipY + 42), const Color(0xFF60A5FA), 10);
    _paintCanvasText(canvas, '太陽能: ${solar.toStringAsFixed(0)} W', Offset(tooltipX + 10, tooltipY + 58), const Color(0xFFFBBF24), 10);
    _paintCanvasText(canvas, '電池: ${batP.toStringAsFixed(0)} W', Offset(tooltipX + 10, tooltipY + 74), const Color(0xFF34D399), 10);
    _paintCanvasText(canvas, '內部溫度: ${tempVal.toStringAsFixed(1)} °C', Offset(tooltipX + 10, tooltipY + 90), tempLineColor, 10);
  }
}

// 🎯 雙軸功率圖表「上層輕量觸控準線 & Tooltip 畫筆」（手指滑動時 0 Widget Rebuild、不重繪底層折線）
class DualAxisPowerTooltipPainter extends CustomPainter {
  final ChartRowList historyTest;
  final ChartRowList historyInvPs;
  final String chartMode;
  final ValueListenable<Offset?> touchListenable;
  final double? maxY;
  final bool isDarkTheme;

  DualAxisPowerTooltipPainter({
    required this.historyTest,
    required this.historyInvPs,
    required this.chartMode,
    required this.touchListenable,
    this.maxY,
    this.isDarkTheme = false,
  }) : super(repaint: touchListenable);

  @override
  void paint(Canvas canvas, Size size) {
    final Offset? touchPos = touchListenable.value;
    if (touchPos == null) return;

    List<Offset> line1Points;
    List<Offset> line3Points;
    List<Offset> line4Points;

    final _CachedPowerHitData? cached = DualAxisPowerChartPainter._lastHitCache;
    if (cached != null &&
        cached.matches(historyTest, historyInvPs, chartMode, maxY, size)) {
      line1Points = cached.line1Points;
      line3Points = cached.line3Points;
      line4Points = cached.line4Points;
    } else {
      // 安全後備：僅計算 X 軸座標供命中判定，不建構折線 Path
      const double leftMargin = 30.0;
      const double rightMargin = 20.0;
      final double chartWidth = size.width - leftMargin - rightMargin;
      line1Points = [];
      line3Points = [];
      line4Points = [];

      if (chartMode == 'overview' || chartMode == 'solar') {
        for (final item in historyInvPs) {
          line1Points.add(
            Offset(_calcChartTimeX(item['created_at']?.toString() ?? '', leftMargin, chartWidth), 0),
          );
        }
      } else {
        for (final item in historyInvPs) {
          line3Points.add(
            Offset(_calcChartTimeX(item['created_at']?.toString() ?? '', leftMargin, chartWidth), 0),
          );
        }
      }
      for (final item in historyTest) {
        final Offset pt = Offset(
          _calcChartTimeX(item['created_at']?.toString() ?? '', leftMargin, chartWidth),
          0,
        );
        if (chartMode == 'overview') {
          line4Points.add(pt);
        } else if (chartMode != 'solar') {
          line1Points.add(pt);
        }
      }
    }

    _paintPowerTouchOverlay(
      canvas: canvas,
      size: size,
      touchPos: touchPos,
      chartMode: chartMode,
      isDarkTheme: isDarkTheme,
      historyTest: historyTest,
      historyInvPs: historyInvPs,
      line1Points: line1Points,
      line3Points: line3Points,
      line4Points: line4Points,
    );
  }

  @override
  bool shouldRepaint(covariant DualAxisPowerTooltipPainter oldDelegate) =>
      oldDelegate.touchListenable != touchListenable ||
      oldDelegate.chartMode != chartMode ||
      oldDelegate.maxY != maxY ||
      oldDelegate.isDarkTheme != isDarkTheme ||
      oldDelegate.historyInvPs != historyInvPs ||
      oldDelegate.historyTest != historyTest;
}

class SavingsBarChartPainter extends CustomPainter {
  final ChartRowList savingsData;
  final Offset? touchPosition;
  final double maxSavings;
  final bool isDarkTheme;
  final bool drawTouchOverlay;

  SavingsBarChartPainter({
    required this.savingsData,
    this.touchPosition,
    required this.maxSavings,
    this.isDarkTheme = false,
    this.drawTouchOverlay = true,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const double leftMargin = 30.0;
    const double rightMargin = 20.0;
    const double topMargin = 20.0;
    const double bottomMargin = 25.0;

    final double chartWidth = size.width - leftMargin - rightMargin;
    final double chartHeight = size.height - topMargin - bottomMargin;
    final double bottomY = topMargin + chartHeight;
    final double safeMax = maxSavings <= 0 ? 1.0 : maxSavings;

    final Color axisLabelColor = isDarkTheme ? Colors.white54 : Colors.black38;
    final Paint gridPaint = Paint()
      ..color = isDarkTheme ? Colors.white.withValues(alpha: 0.08) : Colors.grey.withValues(alpha: 0.15)
      ..strokeWidth = 1.0;

    for (int i = 0; i <= 4; i++) {
      final double y = topMargin + (chartHeight / 4.0) * i;
      canvas.drawLine(Offset(leftMargin, y), Offset(size.width - rightMargin, y), gridPaint);
      _paintCanvasText(canvas, (safeMax * (4 - i) / 4.0).toStringAsFixed(1), Offset(0, y - 6), axisLabelColor, 9);
    }

    for (int i = 0; i <= 24; i += 4) {
      final double x = leftMargin + (chartWidth / 24.0) * i;
      _paintCanvasText(canvas, '${i.toString().padLeft(2, '0')}:00', Offset(x - 12, bottomY + 8), axisLabelColor, 9);
    }

    final double slotWidth = chartWidth / 24.0;
    final double barWidth = slotWidth * 0.6;
    final _ByHourMap byHour = {};

    for (final item in savingsData) {
      final int hour = item['hour'] as int;
      byHour[hour] = item;
      final double saved = _toDouble(item['saved']);
      final String period = (item['period'] ?? '').toString();

      final double x = leftMargin + slotWidth * hour + slotWidth / 2.0;
      double barH = (saved / safeMax) * chartHeight;
      if (barH < 2 && saved > 0) barH = 2.0;

      Color barColor = const Color(0xFF2DD4BF);
      if (period == '尖峰') barColor = const Color(0xFFF87171);
      if (period == '半尖峰') barColor = const Color(0xFFFBBF24);

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, bottomY - barH / 2.0), width: barWidth, height: barH),
          const Radius.circular(3),
        ),
        Paint()..color = barColor,
      );
    }

    if (drawTouchOverlay && touchPosition != null) {
      _paintSavingsTouchOverlay(
        canvas: canvas,
        size: size,
        touchPos: touchPosition!,
        byHour: byHour,
        isDarkTheme: isDarkTheme,
      );
    }
  }

  @override
  bool shouldRepaint(covariant SavingsBarChartPainter oldDelegate) =>
      (drawTouchOverlay && oldDelegate.touchPosition != touchPosition) ||
      oldDelegate.drawTouchOverlay != drawTouchOverlay ||
      oldDelegate.maxSavings != maxSavings ||
      oldDelegate.isDarkTheme != isDarkTheme ||
      oldDelegate.savingsData != savingsData;
}

void _paintSavingsTouchOverlay({
  required Canvas canvas,
  required Size size,
  required Offset touchPos,
  required _ByHourMap byHour,
  required bool isDarkTheme,
}) {
  const double leftMargin = 30.0;
  const double rightMargin = 20.0;
  const double topMargin = 20.0;
  const double bottomMargin = 25.0;
  final double chartWidth = size.width - leftMargin - rightMargin;
  final double bottomY = size.height - bottomMargin;
  final double slotWidth = chartWidth / 24.0;
  final double barWidth = slotWidth * 0.6;

  final double touchX = touchPos.dx;
  if (touchX < leftMargin || touchX > size.width - rightMargin) return;

  final int hoveredHour = ((touchX - leftMargin) / slotWidth).floor().clamp(0, 23);
  final ChartRowMap? item = byHour[hoveredHour];
  if (item == null) return;

  final double targetX = leftMargin + slotWidth * hoveredHour + slotWidth / 2.0;
  canvas.drawLine(
    Offset(targetX, topMargin),
    Offset(targetX, bottomY),
    Paint()
      ..color = const Color(0xFF2DD4BF).withValues(alpha: 0.18)
      ..strokeWidth = barWidth * 1.5,
  );

  const double tooltipW = 114.0;
  const double tooltipH = 50.0;
  final double tooltipX = (targetX + tooltipW + 10 > size.width) ? targetX - tooltipW - 10 : targetX + 10;
  const double tooltipY = topMargin + 10;

  _drawTooltipCard(canvas, Rect.fromLTWH(tooltipX, tooltipY, tooltipW, tooltipH), isDark: isDarkTheme);
  _paintCanvasText(
    canvas,
    '${hoveredHour.toString().padLeft(2, '0')}:00 - ${hoveredHour + 1}:00',
    Offset(tooltipX + 10, tooltipY + 8),
    isDarkTheme ? Colors.white70 : Colors.black54,
    10,
  );
  _paintCanvasText(
    canvas,
    '收益: NT\$ ${_toDouble(item['saved']).toStringAsFixed(1)}',
    Offset(tooltipX + 10, tooltipY + 26),
    isDarkTheme ? const Color(0xFF2DD4BF) : Colors.teal.shade700,
    11,
  );
}

// 🎯 收益長條圖「上層輕量觸控高亮 & Tooltip 畫筆」
class SavingsBarTooltipPainter extends CustomPainter {
  final ChartRowList savingsData;
  final ValueListenable<Offset?> touchListenable;
  final bool isDarkTheme;

  SavingsBarTooltipPainter({
    required this.savingsData,
    required this.touchListenable,
    this.isDarkTheme = false,
  }) : super(repaint: touchListenable);

  @override
  void paint(Canvas canvas, Size size) {
    final Offset? touchPos = touchListenable.value;
    if (touchPos == null) return;

    final _ByHourMap byHour = {};
    for (final item in savingsData) {
      byHour[item['hour'] as int] = item;
    }

    _paintSavingsTouchOverlay(
      canvas: canvas,
      size: size,
      touchPos: touchPos,
      byHour: byHour,
      isDarkTheme: isDarkTheme,
    );
  }

  @override
  bool shouldRepaint(covariant SavingsBarTooltipPainter oldDelegate) =>
      oldDelegate.touchListenable != touchListenable ||
      oldDelegate.isDarkTheme != isDarkTheme ||
      oldDelegate.savingsData != savingsData;
}