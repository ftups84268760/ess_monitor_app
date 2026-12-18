import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

enum WeatherCondition {
  sunny,
  partlyCloudy,
  cloudy,
  rainy,
  thunderstorm,
  snow,
  typhoon,
}

class RealisticWeatherBg extends StatefulWidget {
  final WeatherCondition condition;
  final Widget child;

  const RealisticWeatherBg({
    super.key,
    required this.condition,
    required this.child,
  });

  @override
  State<RealisticWeatherBg> createState() => _RealisticWeatherBgState();
}

class _RealisticWeatherBgState extends State<RealisticWeatherBg>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _skyCheckTimer;
  int _lastSkyBucket = -1;
  final List<WeatherParticle> _particles = [];
  final List<StarParticle> _stars = [];
  final List<NebulaCloud> _nebulae = [];
  final Random _rnd = Random();
  Size _canvasSize = Size.zero;
  Size _initializedSize = Size.zero;
  Size _initializedStarSize = Size.zero;

  // 🎯 對應 _getBackgroundColors 的 4 個日夜色溫時段區間（0:夜晚, 1:晨間, 2:正午, 3:黃昏）
  int _computeSkyBucket(DateTime dt) {
    final int h = dt.hour;
    if (h >= 6 && h < 9) return 1;
    if (h >= 9 && h < 17) return 2;
    if (h >= 17 && h < 18) return 3;
    return 0;
  }

  @override
  void initState() {
    super.initState();
    // 透過 repaint: _controller 直接驅動 CustomPainter，避免每秒 60 次 setState 重建 Widget 樹
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 10),
    )
      ..addListener(_tickParticles)
      ..repeat();

    _lastSkyBucket = _computeSkyBucket(DateTime.now());
    // 🎯 每秒僅做輕量時段編號比對，不跨時段不呼叫 setState；模擬器切換時間時 1 秒內立即同步換色
    _skyCheckTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final int nextBucket = _computeSkyBucket(DateTime.now());
      if (nextBucket != _lastSkyBucket) {
        setState(() => _lastSkyBucket = nextBucket);
      }
    });
  }

  @override
  void didUpdateWidget(RealisticWeatherBg oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.condition != widget.condition) {
      _particles.clear();
      _stars.clear();
      _nebulae.clear();
    }
  }

  @override
  void dispose() {
    _skyCheckTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  bool get _isNightTime {
    final int hour = DateTime.now().hour;
    return hour >= 18 || hour < 6;
  }

  double _rainWindRatio(WeatherCondition condition) {
    switch (condition) {
      case WeatherCondition.typhoon:
        return 0.52;
      case WeatherCondition.thunderstorm:
        return 0.20;
      case WeatherCondition.rainy:
        return 0.11;
      default:
        return 0.0;
    }
  }

  void _tickParticles() {
    if (_canvasSize.width <= 0 || _canvasSize.height <= 0) return;

    if (_particles.isNotEmpty &&
        (_canvasSize.width - _initializedSize.width).abs() > 240) {
      _particles.clear();
    }

    if (_stars.isNotEmpty &&
        (_canvasSize.width - _initializedStarSize.width).abs() > 240) {
      _stars.clear();
      _nebulae.clear();
    }

    if (_particles.isEmpty) {
      _initializedSize = _canvasSize;
      _initParticles(_canvasSize);
    }
    if (_isNightTime && _stars.isEmpty) {
      _initializedStarSize = _canvasSize;
      _initNightSky(_canvasSize);
    }

    final double w = _canvasSize.width;
    final double h = _canvasSize.height;
    final double wind = _rainWindRatio(widget.condition);

    for (final p in _particles) {
      switch (widget.condition) {
        case WeatherCondition.typhoon:
        case WeatherCondition.rainy:
        case WeatherCondition.thunderstorm:
          p.y += p.speed;
          p.x += p.speed * wind;
          final double maxHorizontalDrift = (h + 120) * wind;
          if (p.y > h + p.size + 20 || p.x > w + 120) {
            p.y = -p.size - _rnd.nextDouble() * 80;
            p.x = -maxHorizontalDrift +
                _rnd.nextDouble() * (w + maxHorizontalDrift + 60);
          }
          break;
        case WeatherCondition.snow:
          p.y += p.speed;
          p.x += sin(p.y * 0.015 + p.speed) * 0.8 + 0.2;
          if (p.y > h + p.size) {
            p.y = -50;
            p.x = -w * 0.2 + _rnd.nextDouble() * (w * 1.4);
          }
          break;
        case WeatherCondition.cloudy:
        case WeatherCondition.partlyCloudy:
          p.x += p.speed;
          if (p.x - p.size > w) {
            p.x = -p.size;
            p.y = -h * 0.1 + _rnd.nextDouble() * (h * 1.1);
          }
          break;
        case WeatherCondition.sunny:
          // 夜晚晴朗時改由深空星雲與星群呈現，不疊加白天暖光塵點以免畫面混濁
          if (!_isNightTime) {
            p.y -= p.speed;
            p.x += sin(p.y * 0.02) * 0.3;
            if (p.y < -p.size) {
              p.y = h + p.size;
              p.x = _rnd.nextDouble() * w;
            }
          }
          break;
      }
    }

    for (final s in _stars) {
      s.phase += s.speed;
    }
  }

  // 🌌 初始化深空星雲銀河帶與三級擬真星群（星塵 / 中亮星 / 冰藍光暈主亮星）
  void _initNightSky(Size size) {
    _stars.clear();
    _nebulae.clear();

    final double w = size.width;
    final double h = size.height;
    final double skyLimitY = h * 0.56; // 集中於房屋上方的夜空區域
    final double diag = sqrt(w * w + skyLimitY * skyLimitY);

    // 1. 鋪設橫跨夜空的冰藍／皇家藍銀河星雲光團（參考圖中段與右上亮區結構）
    final List<List<double>> nebulaAnchors = [
      // [xRatio, yRatio, radiusFactor, alpha, colorType(0:皇家深藍, 1:青藍星雲, 2:亮冰藍核心)]
      [0.16, 0.21, 0.36, 0.24, 0],
      [0.42, 0.25, 0.40, 0.22, 1],
      [0.74, 0.19, 0.38, 0.30, 1],
      [0.84, 0.16, 0.22, 0.26, 2],
      [0.58, 0.14, 0.30, 0.18, 0],
      [0.28, 0.32, 0.28, 0.16, 1],
    ];

    for (final a in nebulaAnchors) {
      final int cType = a[4].round();
      final Color nebulaColor = cType == 2
          ? const Color(0xFF38BDF8)
          : (cType == 1 ? const Color(0xFF0284C7) : const Color(0xFF1D4ED8));

      _nebulae.add(
        NebulaCloud(
          x: w * a[0],
          y: h * a[1],
          radius: diag * a[2],
          opacity: a[3],
          color: nebulaColor,
        ),
      );
    }

    // 2. 依畫面寬度自動調整總星數（手機約 250 顆、電腦寬螢幕最高約 540 顆）
    final double widthScale = (w / 410.0).clamp(0.95, 2.25);
    final int totalStars = (245 * widthScale).round();

    const List<Color> starPalette = [
      Color(0xFFFFFFFF), // 純白星核
      Color(0xFFE0F2FE), // 冷白微藍
      Color(0xFFBAE6FD), // 冰晶淺藍
      Color(0xFF7DD3FC), // 天青藍星
    ];

    for (int i = 0; i < totalStars; i++) {
      // 讓約 45% 的星塵自然向銀河斜帶 (左中 -> 右上) 聚攏，重現參考圖的銀河星團密度感
      double sx;
      double sy;
      final bool clusterInBand = _rnd.nextDouble() < 0.45;
      if (clusterInBand) {
        final double t = _rnd.nextDouble();
        sx = t * w;
        final double bandCenterY = h * (0.27 - 0.11 * t) +
            sin(t * pi * 2.0) * (h * 0.025);
        final double gaussianSpread =
            (_rnd.nextDouble() + _rnd.nextDouble() - 1.0) * (h * 0.12);
        sy = (bandCenterY + gaussianSpread).clamp(6.0, skyLimitY);
      } else {
        sx = _rnd.nextDouble() * w;
        // 偏向天頂分佈，越接近地平線越稀疏自然
        sy = pow(_rnd.nextDouble(), 1.18).toDouble() * skyLimitY;
      }

      // 接近地平線處自動降低基礎亮度，與建築背景柔和融合
      final double horizonFade =
          (1.0 - (sy / skyLimitY) * 0.55).clamp(0.28, 1.0);

      final double tierRoll = _rnd.nextDouble();
      int tier;
      double radius;
      double baseAlpha;
      double twinkleAmp;
      double speed;
      Color color;

      if (tierRoll < 0.78) {
        // Tier 0：微星塵（部分平穩、部分明顯明滅，營造深空流動感）
        tier = 0;
        radius = 0.35 + _rnd.nextDouble() * 0.45;
        baseAlpha = (0.28 + _rnd.nextDouble() * 0.50) * horizonFade;
        twinkleAmp = 0.45 + _rnd.nextDouble() * 0.40; // 振幅加大至 0.45 ~ 0.85
        speed = 0.012 + _rnd.nextDouble() * 0.025;    // 閃爍節奏加快
        color = starPalette[_rnd.nextInt(starPalette.length)];
      } else if (tierRoll < 0.955) {
        // Tier 1：中亮星（清晰可見的呼吸閃爍）
        tier = 1;
        radius = 0.85 + _rnd.nextDouble() * 0.55;
        baseAlpha = (0.65 + _rnd.nextDouble() * 0.35) * horizonFade;
        twinkleAmp = 0.60 + _rnd.nextDouble() * 0.32; // 最低可暗至 ~15%，對比鮮明
        speed = 0.018 + _rnd.nextDouble() * 0.030;
        color = starPalette[_rnd.nextInt(3)];
      } else {
        // Tier 2：璀璨主亮星（光暈與十字星芒會隨亮度動態伸縮閃耀）
        tier = 2;
        radius = 1.35 + _rnd.nextDouble() * 0.75;
        baseAlpha = (0.88 + _rnd.nextDouble() * 0.12) *
            horizonFade.clamp(0.60, 1.0);
        twinkleAmp = 0.52 + _rnd.nextDouble() * 0.28;
        speed = 0.015 + _rnd.nextDouble() * 0.025;
        color = const Color(0xFF60A5FA);
      }

      _stars.add(
        StarParticle(
          x: sx,
          y: sy,
          size: radius,
          baseOpacity: baseAlpha,
          twinkleAmp: twinkleAmp,
          phase: _rnd.nextDouble() * pi * 2,
          speed: speed,
          tier: tier,
          color: color,
        ),
      );
    }
  }

  void _initParticles(Size size) {
    const Map<WeatherCondition, int> baseCounts = {
      WeatherCondition.typhoon: 280,
      WeatherCondition.thunderstorm: 210,
      WeatherCondition.rainy: 200,
      WeatherCondition.snow: 80,
      WeatherCondition.cloudy: 60,
      WeatherCondition.partlyCloudy: 5,
      WeatherCondition.sunny: 15,
    };

    final bool isRainType = widget.condition == WeatherCondition.rainy ||
        widget.condition == WeatherCondition.thunderstorm ||
        widget.condition == WeatherCondition.typhoon;

    final double widthFactor =
        isRainType ? (size.width / 430.0).clamp(1.0, 2.2) : 1.0;
    final int count =
        ((baseCounts[widget.condition] ?? 0) * widthFactor).round();

    const List<Color> cloudColors = [
      Color(0xFF5D6D7E),
      Color(0xFF788D9E),
      Color(0xFF90A4AE),
    ];

    final double wind = _rainWindRatio(widget.condition);
    final double maxDrift = (size.height + 120) * wind;

    for (int i = 0; i < count; i++) {
      double speed = 0;
      double pSize = 0;
      double strokeWidth = 1.0;
      double opacity = 0;
      Color pColor = Colors.white;
      double startY =
          _rnd.nextDouble() * (size.height * 0.8) - size.height * 0.1;
      double startX = _rnd.nextDouble() * size.width;

      final double depth = pow(_rnd.nextDouble(), 1.65).toDouble();

      switch (widget.condition) {
        case WeatherCondition.typhoon:
          speed = 18.0 + depth * 15.0 + _rnd.nextDouble() * 3.5;
          pSize = 30.0 + depth * 36.0;
          strokeWidth = 0.55 + depth * 0.80;
          opacity = 0.14 + depth * 0.36;
          pColor = depth > 0.65
              ? const Color(0xFFEAF2F8)
              : const Color(0xFFB8C6D4);
          startX =
              -maxDrift + _rnd.nextDouble() * (size.width + maxDrift + 60);
          startY = _rnd.nextDouble() * (size.height + 80) - 80;
          break;

        case WeatherCondition.thunderstorm:
          speed = 13.5 + depth * 11.5 + _rnd.nextDouble() * 2.5;
          pSize = 24.0 + depth * 30.0;
          strokeWidth = 0.50 + depth * 0.70;
          opacity = 0.13 + depth * 0.34;
          pColor = depth > 0.6
              ? const Color(0xFFE2EEF8)
              : const Color(0xFFB5C7D9);
          startX =
              -maxDrift + _rnd.nextDouble() * (size.width + maxDrift + 60);
          startY = _rnd.nextDouble() * (size.height + 80) - 80;
          break;

        case WeatherCondition.rainy:
          speed = 9.5 + depth * 9.0 + _rnd.nextDouble() * 2.0;
          pSize = 18.0 + depth * 26.0;
          strokeWidth = 0.35 + depth * 0.45;
          opacity = 0.11 + depth * 0.30;
          pColor = depth > 0.65
              ? const Color(0xFFEBF5FB)
              : const Color(0xFFC5D8E8);
          startX =
              -maxDrift + _rnd.nextDouble() * (size.width + maxDrift + 60);
          startY = _rnd.nextDouble() * (size.height + 80) - 80;
          break;

        case WeatherCondition.snow:
          speed = 1.0 + _rnd.nextDouble() * 2.5;
          pSize = 4.0 + _rnd.nextDouble() * 8.0;
          opacity = 0.4 + _rnd.nextDouble() * 0.6;
          startX = -size.width * 0.2 + _rnd.nextDouble() * (size.width * 1.4);
          break;

        case WeatherCondition.cloudy:
          if (_rnd.nextDouble() > 0.6) {
            speed = 0.3 + _rnd.nextDouble() * 0.5;
            pSize = 200 + _rnd.nextDouble() * 250;
            opacity = 0.15 + _rnd.nextDouble() * 0.25;
            pColor = const Color(0xFFCFD8DC);
            startY =
                size.height * 0.3 + _rnd.nextDouble() * (size.height * 0.7);
          } else {
            speed = 0.1 + _rnd.nextDouble() * 0.3;
            pSize = 250 + _rnd.nextDouble() * 350;
            opacity = 0.4 + _rnd.nextDouble() * 0.4;
            pColor = cloudColors[_rnd.nextInt(cloudColors.length)];
            startY =
                -size.height * 0.1 + _rnd.nextDouble() * (size.height * 0.5);
          }
          break;

        case WeatherCondition.partlyCloudy:
          speed = 0.4 + _rnd.nextDouble() * 0.8;
          pSize = 150 + _rnd.nextDouble() * 150;
          opacity = 0.08 + _rnd.nextDouble() * 0.12;
          break;

        case WeatherCondition.sunny:
          speed = 0.3 + _rnd.nextDouble() * 0.6;
          pSize = 40 + _rnd.nextDouble() * 100;
          opacity = 0.03 + _rnd.nextDouble() * 0.08;
          break;
      }

      _particles.add(
        WeatherParticle(
          x: startX,
          y: startY,
          speed: speed,
          size: pSize,
          strokeWidth: strokeWidth,
          opacity: opacity,
          color: pColor,
        ),
      );
    }
  }

  List<Color> _getBackgroundColors(WeatherCondition condition, double hour) {
    final bool isNight = hour >= 18 || hour < 6;
    switch (condition) {
      case WeatherCondition.typhoon:
        return const [Color(0xFF141E27), Color(0xFF2C3E50)];
      case WeatherCondition.thunderstorm:
      case WeatherCondition.rainy:
      case WeatherCondition.cloudy:
        return isNight
            ? const [Color(0xFF0E1726), Color(0xFF1E2D42)]
            : const [Color(0xFF8A95A5), Color(0xFF5D6D7E)];
      case WeatherCondition.snow:
        return isNight
            ? const [Color(0xFF1E293B), Color(0xFF475569)]
            : const [Color(0xFF9EACB9), Color(0xFFD3DDE6)];
      case WeatherCondition.sunny:
      case WeatherCondition.partlyCloudy:
        if (hour >= 6 && hour < 9) {
          return const [Color(0xFF56CCF2), Color(0xFF2F80ED)];
        }
        if (hour >= 9 && hour < 17) {
          return const [Color(0xFF2E79BA), Color(0xFF66A6FF)];
        }
        if (hour >= 17 && hour < 18) {
          return const [Color(0xFF203A43), Color(0xFFFDBB2D)];
        }
        // 🌌 夜晚晴空：對齊參考圖的深邃午夜藍宇宙漸層（取代原本偏灰綠的色調）
        return const [
          Color(0xFF020611),
          Color(0xFF071936),
          Color(0xFF0C274E),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    _canvasSize = MediaQuery.sizeOf(context);
    final DateTime now = DateTime.now();
    final double currentHour = now.hour + now.minute / 60.0;
    final List<Color> bgColors =
        _getBackgroundColors(widget.condition, currentHour);

    return Stack(
      children: [
        AnimatedContainer(
          duration: const Duration(seconds: 3),
          curve: Curves.easeInOut,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: bgColors,
            ),
          ),
        ),
        RepaintBoundary(
          child: CustomPaint(
            painter: WeatherPainter(
              condition: widget.condition,
              particles: _particles,
              stars: _stars,
              nebulae: _nebulae,
              animation: _controller,
            ),
            size: Size.infinite,
          ),
        ),
        SafeArea(child: widget.child),
      ],
    );
  }
}

class WeatherParticle {
  double x, y, speed, size, strokeWidth, opacity;
  Color color;
  WeatherParticle({
    required this.x,
    required this.y,
    required this.speed,
    required this.size,
    this.strokeWidth = 1.0,
    required this.opacity,
    required this.color,
  });
}

class NebulaCloud {
  final double x, y, radius, opacity;
  final Color color;
  const NebulaCloud({
    required this.x,
    required this.y,
    required this.radius,
    required this.opacity,
    required this.color,
  });
}

class StarParticle {
  double x, y, size, baseOpacity, twinkleAmp, phase, speed;
  int tier; // 0: 微星塵, 1: 中亮星, 2: 冰藍光暈主亮星
  Color color;
  StarParticle({
    required this.x,
    required this.y,
    required this.size,
    required this.baseOpacity,
    required this.twinkleAmp,
    required this.phase,
    required this.speed,
    required this.tier,
    required this.color,
  });
}

class WeatherPainter extends CustomPainter {
  final WeatherCondition condition;
  final List<WeatherParticle> particles;
  final List<StarParticle> stars;
  final List<NebulaCloud> nebulae;
  final Animation<double> animation;

  WeatherPainter({
    required this.condition,
    required this.particles,
    required this.stars,
    required this.nebulae,
    required this.animation,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final DateTime now = DateTime.now();
    final double currentHour = now.hour + now.minute / 60.0;
    final bool isNight = currentHour >= 18 || currentHour < 6;
    final bool isClearSky = condition == WeatherCondition.sunny ||
        condition == WeatherCondition.partlyCloudy;

    if (isNight && isClearSky) {
      _drawDeepSpaceNebulaAndStars(
        canvas,
        isPartlyCloudy: condition == WeatherCondition.partlyCloudy,
      );
    }

    if (!isNight && isClearSky) {
      _drawCelestialBody(
        canvas,
        size,
        currentHour,
        isCloudy: condition == WeatherCondition.partlyCloudy,
      );
    }

    switch (condition) {
      case WeatherCondition.sunny:
        if (!isNight) {
          _drawSoftCircles(canvas);
        }
        break;
      case WeatherCondition.partlyCloudy:
      case WeatherCondition.cloudy:
        _drawSoftCircles(canvas);
        break;
      case WeatherCondition.rainy:
        _drawRain(canvas, windRatio: 0.11);
        break;
      case WeatherCondition.thunderstorm:
        _drawLightning(canvas, size);
        _drawRain(canvas, windRatio: 0.20);
        break;
      case WeatherCondition.snow:
        _drawSnow(canvas);
        break;
      case WeatherCondition.typhoon:
        _drawLightning(canvas, size);
        _drawRain(canvas, windRatio: 0.52);
        break;
    }
  }

  // 🌌 繪製深藍銀河星雲光帶與多層次璀璨星群
  void _drawDeepSpaceNebulaAndStars(
    Canvas canvas, {
    bool isPartlyCloudy = false,
  }) {
    final double cloudDampen = isPartlyCloudy ? 0.78 : 1.0;

    // 1. 底層：多團柔光藍色星雲（使用平滑三階 RadialGradient，跨平台高速且無邊緣色帶）
    final Paint nebulaPaint = Paint()..blendMode = BlendMode.screen;
    for (final n in nebulae) {
      final Offset c = Offset(n.x, n.y);
      final double a = (n.opacity * cloudDampen).clamp(0.0, 1.0);
      nebulaPaint.shader = ui.Gradient.radial(
        c,
        n.radius,
        [
          n.color.withValues(alpha: a),
          n.color.withValues(alpha: a * 0.42),
          n.color.withValues(alpha: 0.0),
        ],
        const [0.0, 0.48, 1.0],
      );
      canvas.drawCircle(c, n.radius, nebulaPaint);
    }

    // 2. 星群層：依星等繪製微星塵、中亮星與光暈主星
    final Paint crispPaint = Paint()..isAntiAlias = true;
    final Paint haloPaint = Paint()..isAntiAlias = true;
    final Paint spikePaint = Paint()
      ..isAntiAlias = true
      ..strokeWidth = 0.65
      ..strokeCap = StrokeCap.round;

    for (final star in stars) {
      // ✨ 雙頻非線性大氣折射波形：數值介於 0.0(最暗) ~ 1.0(最亮閃耀瞬間)
      final double rawWave =
          sin(star.phase) * 0.65 + sin(star.phase * 2.3 + 1.1) * 0.35;
      final double normWave = ((rawWave + 1.0) * 0.5).clamp(0.0, 1.0);
      // 透過 1.6 次方讓高光閃耀更有清脆的「星芒跳動感」
      final double pulse = pow(normWave, 1.6).toDouble();

      final double twinkleFactor =
          (1.0 - star.twinkleAmp) + (star.twinkleAmp * pulse);
      final double alpha =
          (star.baseOpacity * twinkleFactor * cloudDampen).clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;

      final Offset center = Offset(star.x, star.y);

      if (star.tier == 0) {
        // 微星塵：俐落細點明滅
        crispPaint.color = star.color.withValues(alpha: alpha);
        canvas.drawCircle(center, star.size, crispPaint);
      } else if (star.tier == 1) {
        // 中亮星：光暈隨亮度微幅呼吸 (0.8x ~ 1.25x)
        final double breath = 0.80 + 0.45 * pulse;
        final double glowR = star.size * 2.9 * breath;
        haloPaint.shader = ui.Gradient.radial(
          center,
          glowR,
          [
            star.color.withValues(alpha: alpha * 0.48),
            star.color.withValues(alpha: 0.0),
          ],
        );
        canvas.drawCircle(center, glowR, haloPaint);

        crispPaint.color = Colors.white.withValues(alpha: alpha);
        canvas.drawCircle(
          center,
          star.size * (0.75 + 0.25 * pulse),
          crispPaint,
        );
      } else {
        // 璀璨主亮星：冰藍光暈與十字星芒隨閃爍同步舒張收斂
        final double breath = 0.74 + 0.54 * pulse; // 0.74x ~ 1.28x 動態伸縮
        final double outerGlowR = star.size * 6.8 * breath;
        haloPaint.shader = ui.Gradient.radial(
          center,
          outerGlowR,
          [
            Colors.white.withValues(alpha: alpha * 0.90),
            star.color.withValues(alpha: alpha * 0.52),
            const Color(0xFF0284C7).withValues(alpha: alpha * 0.18),
            const Color(0xFF0284C7).withValues(alpha: 0.0),
          ],
          const [0.0, 0.20, 0.55, 1.0],
        );
        canvas.drawCircle(center, outerGlowR, haloPaint);

        // 十字星芒在閃耀波峰時特別明顯，暗下時柔和收起
        final double spikeLen = star.size * (2.4 + 2.6 * pulse);
        final double spikeAlpha = (alpha * (0.20 + 0.55 * pulse)).clamp(0.0, 1.0);
        spikePaint.color =
            const Color(0xFFE0F2FE).withValues(alpha: spikeAlpha);
        canvas.drawLine(
          Offset(center.dx - spikeLen, center.dy),
          Offset(center.dx + spikeLen, center.dy),
          spikePaint,
        );
        canvas.drawLine(
          Offset(center.dx, center.dy - spikeLen),
          Offset(center.dx, center.dy + spikeLen),
          spikePaint,
        );

        // 中心純白星核（不超過 1.0 避免頂部削平失去閃動感）
        crispPaint.color = Colors.white.withValues(alpha: alpha);
        canvas.drawCircle(
          center,
          star.size * (0.78 + 0.26 * pulse),
          crispPaint,
        );
      }
    }
  }

  Offset _calculateCelestialPosition(Size size, double hour) {
    final double progress = (hour >= 6 && hour < 18)
        ? (hour - 6) / 12.0
        : ((hour >= 18 ? (hour - 18) : (hour + 6)) / 12.0);
    final double x = size.width * (0.1 + progress * 0.8);
    final double yOffset = pow((progress - 0.5) * 2, 2).toDouble();
    final double y = size.height * 0.1 + (size.height * 0.3 * yOffset);
    return Offset(x, y);
  }

  void _drawCelestialBody(
    Canvas canvas,
    Size size,
    double hour, {
    bool isCloudy = false,
  }) {
    final Offset pos = _calculateCelestialPosition(size, hour);

    double sunOpacity = 1.0;
    if (hour >= 6 && hour < 7) {
      sunOpacity = hour - 6.0;
    } else if (hour >= 17 && hour < 18) {
      sunOpacity = 18.0 - hour;
    }
    if (sunOpacity <= 0) return;

    double rayIntensity = 1.0;
    if (hour >= 16.0 && hour < 18.0) {
      rayIntensity = (18.0 - hour) / 2.0;
    } else if (hour >= 6.0 && hour < 8.0) {
      rayIntensity = (hour - 6.0) / 2.0;
    }

    _drawSunRays(
      canvas,
      size,
      pos,
      sunOpacity: sunOpacity,
      rayIntensity: rayIntensity,
      isCloudy: isCloudy,
    );
  }

  void _drawSunRays(
    Canvas canvas,
    Size size,
    Offset sunPosition, {
    required double sunOpacity,
    required double rayIntensity,
    bool isCloudy = false,
  }) {
    final double animVal = animation.value;
    final double pulse = sin(animVal * pi * 2) * 15;

    if (!isCloudy && rayIntensity > 0) {
      final double flareRadius = 280 + pulse * 0.5;
      final double flareScale = rayIntensity * sunOpacity;
      final Paint flareRingPaint = Paint()
        ..shader = ui.Gradient.radial(
          sunPosition,
          flareRadius,
          [
            Colors.transparent,
            Colors.transparent,
            const Color(0xFF55AAFF).withValues(alpha: 0.0),
            const Color(0xFF55AAFF).withValues(alpha: 0.13 * flareScale),
            const Color(0xFF55FFAA).withValues(alpha: 0.20 * flareScale),
            const Color(0xFFFF55AA).withValues(alpha: 0.06 * flareScale),
            Colors.transparent,
          ],
          const [0.0, 0.75, 0.76, 0.82, 0.88, 0.95, 1.0],
        );
      canvas.drawCircle(sunPosition, flareRadius, flareRingPaint);
    }

    final double outerRadius = 400 + pulse;
    final double outerAlpha =
        (isCloudy ? 0.15 : 0.5) * (0.4 + 0.6 * rayIntensity) * sunOpacity;
    canvas.drawCircle(
      sunPosition,
      outerRadius,
      Paint()
        ..shader = ui.Gradient.radial(
          sunPosition,
          outerRadius,
          [
            Colors.white.withValues(alpha: outerAlpha.clamp(0.0, 1.0)),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
    );

    if (rayIntensity > 0) {
      final double spikeAlpha =
          ((isCloudy ? 0.35 : 0.7) * rayIntensity * sunOpacity).clamp(0.0, 1.0);
      final Paint spikePaint = Paint()
        ..shader = ui.Gradient.radial(
          Offset.zero,
          280,
          [
            Colors.white.withValues(alpha: spikeAlpha),
            Colors.white.withValues(alpha: 0.0),
          ],
        )
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12);

      canvas.save();
      canvas.translate(sunPosition.dx, sunPosition.dy);
      canvas.rotate(animVal * pi / 2);
      for (int i = 0; i < 4; i++) {
        canvas.rotate(pi / 4);
        final double spikeLength = (i.isEven ? 280.0 : 160.0) + pulse;
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset.zero,
            width: spikeLength * 2,
            height: 16,
          ),
          spikePaint,
        );
      }
      canvas.restore();
    }

    final double innerRadius = isCloudy ? 150 : 140 + pulse * 0.5;
    canvas.drawCircle(
      sunPosition,
      innerRadius,
      Paint()
        ..shader = ui.Gradient.radial(
          sunPosition,
          innerRadius,
          [
            Colors.white.withValues(
              alpha: ((isCloudy ? 0.27 : 0.9) * sunOpacity).clamp(0.0, 1.0),
            ),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
    );

    canvas.drawCircle(
      sunPosition,
      isCloudy ? 60 : 35,
      Paint()
        ..color = Colors.white.withValues(
          alpha: ((isCloudy ? 0.4 : 1.0) * sunOpacity).clamp(0.0, 1.0),
        )
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );
  }

  void _drawLightning(Canvas canvas, Size size) {
    final double animVal = animation.value;
    double flashAlpha = 0.0;

    if (animVal > 0.30 && animVal < 0.35) {
      flashAlpha = sin((animVal - 0.30) * 20 * pi);
    } else if (animVal > 0.70 && animVal < 0.78) {
      flashAlpha = sin((animVal - 0.70) * 25 * pi);
    }

    if (flashAlpha <= 0) return;

    final Rect bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..color =
            Colors.white.withValues(alpha: (flashAlpha * 0.3).clamp(0.0, 1.0)),
    );
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset(size.width * 0.6, -size.height * 0.1),
          size.width * 0.8,
          [
            Colors.white.withValues(alpha: (flashAlpha * 0.8).clamp(0.0, 1.0)),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
    );
  }

  void _drawSoftCircles(Canvas canvas) {
    final Paint paint = Paint();
    for (final p in particles) {
      final Offset center = Offset(p.x, p.y);
      paint.shader = ui.Gradient.radial(
        center,
        p.size,
        [p.color.withValues(alpha: p.opacity), p.color.withValues(alpha: 0.0)],
      );
      canvas.drawCircle(center, p.size, paint);
    }
  }

  void _drawRain(Canvas canvas, {required double windRatio}) {
    final Paint rainPaint = Paint()
      ..isAntiAlias = true
      ..strokeCap = StrokeCap.butt;

    for (final p in particles) {
      final Offset start = Offset(p.x, p.y);
      final Offset end = Offset(p.x + p.size * windRatio, p.y + p.size);

      rainPaint
        ..strokeWidth = p.strokeWidth
        ..shader = ui.Gradient.linear(
          start,
          end,
          [
            p.color.withValues(alpha: 0.0),
            p.color.withValues(alpha: p.opacity),
            p.color.withValues(alpha: p.opacity * 0.35),
          ],
          const [0.0, 0.82, 1.0],
        );

      canvas.drawLine(start, end, rainPaint);
    }
  }

  void _drawSnow(Canvas canvas) {
    final Paint snowPaint = Paint()
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5);
    for (final p in particles) {
      snowPaint.color = p.color.withValues(alpha: p.opacity);
      canvas.drawCircle(Offset(p.x, p.y), p.size, snowPaint);
    }
  }

  @override
  bool shouldRepaint(covariant WeatherPainter oldDelegate) =>
      oldDelegate.condition != condition;
}