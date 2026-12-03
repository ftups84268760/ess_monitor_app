import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

enum WeatherCondition { sunny, partlyCloudy, cloudy, rainy, thunderstorm, snow, typhoon }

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

class _RealisticWeatherBgState extends State<RealisticWeatherBg> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _skyCheckTimer;
  final List<WeatherParticle> _particles = [];
  final List<StarParticle> _stars = [];
  final Random _rnd = Random();
  Size _canvasSize = Size.zero;

  @override
  void initState() {
    super.initState();
    // 透過 repaint: _controller 直接驅動 CustomPainter，避免每秒 60 次 setState 重建 Widget 樹
    _controller = AnimationController(vsync: this, duration: const Duration(seconds: 10))
      ..addListener(_tickParticles)
      ..repeat();

    // 每 30 秒檢查一次時段變化，觸發 AnimatedContainer 3 秒平滑換色
    _skyCheckTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(RealisticWeatherBg oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.condition != widget.condition) {
      _particles.clear();
      _stars.clear();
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

  void _tickParticles() {
    if (_canvasSize.width <= 0 || _canvasSize.height <= 0) return;

    if (_particles.isEmpty) _initParticles(_canvasSize);
    if (_stars.isEmpty && _isNightTime) _initStars(_canvasSize);

    final double w = _canvasSize.width;
    final double h = _canvasSize.height;

    for (final p in _particles) {
      switch (widget.condition) {
        case WeatherCondition.typhoon:
          p.y += p.speed;
          p.x += p.speed * 0.7;
          if (p.y > h + 50 || p.x > w + 100) {
            p.y = -50;
            p.x = -w * 1.5 + _rnd.nextDouble() * (w * 2.5);
          }
          break;
        case WeatherCondition.rainy:
        case WeatherCondition.thunderstorm:
          p.y += p.speed;
          p.x += p.speed * (widget.condition == WeatherCondition.thunderstorm ? 0.25 : 0.15);
          if (p.y > h + 50) {
            p.y = -50;
            p.x = -w * 0.5 + _rnd.nextDouble() * (w * 1.5);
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
          p.y -= p.speed;
          p.x += sin(p.y * 0.02) * 0.3;
          if (p.y < -p.size) {
            p.y = h + p.size;
            p.x = _rnd.nextDouble() * w;
          }
          break;
      }
    }

    for (final s in _stars) {
      s.phase += s.speed;
    }
  }

  void _initStars(Size size) {
    for (int i = 0; i < 80; i++) {
      _stars.add(StarParticle(
        x: _rnd.nextDouble() * size.width,
        y: _rnd.nextDouble() * (size.height * 0.6),
        size: 0.5 + _rnd.nextDouble() * 2.0,
        phase: _rnd.nextDouble() * pi * 2,
        speed: 0.02 + _rnd.nextDouble() * 0.05,
      ));
    }
  }

  void _initParticles(Size size) {
    const Map<WeatherCondition, int> counts = {
      WeatherCondition.typhoon: 250,
      WeatherCondition.thunderstorm: 180,
      WeatherCondition.rainy: 120,
      WeatherCondition.snow: 80,
      WeatherCondition.cloudy: 60,
      WeatherCondition.partlyCloudy: 5,
      WeatherCondition.sunny: 15,
    };

    final int count = counts[widget.condition] ?? 0;
    const List<Color> cloudColors = [Color(0xFF5D6D7E), Color(0xFF788D9E), Color(0xFF90A4AE)];

    for (int i = 0; i < count; i++) {
      double speed = 0, pSize = 0, opacity = 0;
      Color pColor = Colors.white;
      double startY = _rnd.nextDouble() * (size.height * 0.8) - size.height * 0.1;
      double startX = _rnd.nextDouble() * size.width;

      switch (widget.condition) {
        case WeatherCondition.typhoon:
          speed = 22 + _rnd.nextDouble() * 15;
          pSize = 25 + _rnd.nextDouble() * 40;
          opacity = 0.3 + _rnd.nextDouble() * 0.5;
          pColor = _rnd.nextBool() ? Colors.white : const Color(0xFF9EA9B1);
          startX = -size.width * 1.5 + _rnd.nextDouble() * (size.width * 2.5);
          break;
        case WeatherCondition.thunderstorm:
          speed = 14 + _rnd.nextDouble() * 10;
          pSize = 18 + _rnd.nextDouble() * 25;
          opacity = 0.4 + _rnd.nextDouble() * 0.5;
          pColor = _rnd.nextBool() ? Colors.white : const Color(0xFFB0C4DE);
          startX = -size.width * 0.5 + _rnd.nextDouble() * (size.width * 1.5);
          break;
        case WeatherCondition.rainy:
          speed = 8 + _rnd.nextDouble() * 8;
          pSize = 10 + _rnd.nextDouble() * 18;
          opacity = 0.3 + _rnd.nextDouble() * 0.4;
          pColor = _rnd.nextBool() ? Colors.white : const Color(0xFFD4E6F1);
          startX = -size.width * 0.5 + _rnd.nextDouble() * (size.width * 1.5);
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
            startY = size.height * 0.3 + _rnd.nextDouble() * (size.height * 0.7);
          } else {
            speed = 0.1 + _rnd.nextDouble() * 0.3;
            pSize = 250 + _rnd.nextDouble() * 350;
            opacity = 0.4 + _rnd.nextDouble() * 0.4;
            pColor = cloudColors[_rnd.nextInt(cloudColors.length)];
            startY = -size.height * 0.1 + _rnd.nextDouble() * (size.height * 0.5);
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

      _particles.add(WeatherParticle(
        x: startX,
        y: startY,
        speed: speed,
        size: pSize,
        opacity: opacity,
        color: pColor,
      ));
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
            ? const [Color(0xFF1C2833), Color(0xFF34495E)]
            : const [Color(0xFF8A95A5), Color(0xFF5D6D7E)];
      case WeatherCondition.snow:
        return isNight
            ? const [Color(0xFF2C3E50), Color(0xFF7F8C8D)]
            : const [Color(0xFF9EACB9), Color(0xFFD3DDE6)];
      case WeatherCondition.sunny:
      case WeatherCondition.partlyCloudy:
        if (hour >= 6 && hour < 9) return const [Color(0xFF56CCF2), Color(0xFF2F80ED)];
        if (hour >= 9 && hour < 17) return const [Color(0xFF2E79BA), Color(0xFF66A6FF)];
        if (hour >= 17 && hour < 18) return const [Color(0xFF203A43), Color(0xFFFDBB2D)];
        return const [Color(0xFF0F2027), Color(0xFF203A43)];
    }
  }

  @override
  Widget build(BuildContext context) {
    _canvasSize = MediaQuery.sizeOf(context);
    final DateTime now = DateTime.now();
    final double currentHour = now.hour + now.minute / 60.0;
    final List<Color> bgColors = _getBackgroundColors(widget.condition, currentHour);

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
        CustomPaint(
          painter: WeatherPainter(
            condition: widget.condition,
            particles: _particles,
            stars: _stars,
            animation: _controller,
          ),
          size: Size.infinite,
        ),
        SafeArea(child: widget.child),
      ],
    );
  }
}

class WeatherParticle {
  double x, y, speed, size, opacity;
  Color color;
  WeatherParticle({
    required this.x,
    required this.y,
    required this.speed,
    required this.size,
    required this.opacity,
    required this.color,
  });
}

class StarParticle {
  double x, y, size, phase, speed;
  StarParticle({
    required this.x,
    required this.y,
    required this.size,
    required this.phase,
    required this.speed,
  });
}

class WeatherPainter extends CustomPainter {
  final WeatherCondition condition;
  final List<WeatherParticle> particles;
  final List<StarParticle> stars;
  final Animation<double> animation;

  WeatherPainter({
    required this.condition,
    required this.particles,
    required this.stars,
    required this.animation,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final DateTime now = DateTime.now();
    final double currentHour = now.hour + now.minute / 60.0;
    final bool isNight = currentHour >= 18 || currentHour < 6;
    final bool isClearSky = condition == WeatherCondition.sunny || condition == WeatherCondition.partlyCloudy;

    if (isNight && isClearSky) {
      _drawStars(canvas);
    }

    if (!isNight && isClearSky) {
      _drawCelestialBody(canvas, size, currentHour, isCloudy: condition == WeatherCondition.partlyCloudy);
    }

    switch (condition) {
      case WeatherCondition.sunny:
      case WeatherCondition.partlyCloudy:
      case WeatherCondition.cloudy:
        _drawSoftCircles(canvas);
        break;
      case WeatherCondition.rainy:
        _drawRain(canvas, slant: 0.15);
        break;
      case WeatherCondition.thunderstorm:
        _drawLightning(canvas, size);
        _drawRain(canvas, slant: 0.25);
        break;
      case WeatherCondition.snow:
        _drawSnow(canvas);
        break;
      case WeatherCondition.typhoon:
        _drawLightning(canvas, size);
        _drawRain(canvas, slant: 0.7);
        break;
    }
  }

  void _drawStars(Canvas canvas) {
    final Paint starPaint = Paint()..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.5);
    for (final star in stars) {
      final double opacity = (sin(star.phase) + 1) * 0.5;
      starPaint.color = Colors.white.withValues(alpha: opacity * 0.8);
      canvas.drawCircle(Offset(star.x, star.y), star.size, starPaint);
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

  void _drawCelestialBody(Canvas canvas, Size size, double hour, {bool isCloudy = false}) {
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

    _drawSunRays(canvas, size, pos, sunOpacity: sunOpacity, rayIntensity: rayIntensity, isCloudy: isCloudy);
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

    // 精準限制 saveLayer 為畫面實際尺寸，避免分配 10000x10000 巨型緩衝區
    canvas.saveLayer(
      Offset.zero & size,
      Paint()..color = Colors.white.withValues(alpha: sunOpacity),
    );

    if (!isCloudy && rayIntensity > 0) {
      final double flareRadius = 280 + pulse * 0.5;
      final Paint flareRingPaint = Paint()
        ..shader = ui.Gradient.radial(
          sunPosition,
          flareRadius,
          [
            Colors.transparent,
            Colors.transparent,
            const Color(0xFF55AAFF).withValues(alpha: 0.0),
            const Color(0xFF55AAFF).withValues(alpha: 0.13 * rayIntensity),
            const Color(0xFF55FFAA).withValues(alpha: 0.20 * rayIntensity),
            const Color(0xFFFF55AA).withValues(alpha: 0.06 * rayIntensity),
            Colors.transparent,
          ],
          const [0.0, 0.75, 0.76, 0.82, 0.88, 0.95, 1.0],
        );
      canvas.drawCircle(sunPosition, flareRadius, flareRingPaint);
    }

    final double outerRadius = 400 + pulse;
    canvas.drawCircle(
      sunPosition,
      outerRadius,
      Paint()
        ..shader = ui.Gradient.radial(
          sunPosition,
          outerRadius,
          [
            Colors.white.withValues(alpha: (isCloudy ? 0.15 : 0.5) * (0.4 + 0.6 * rayIntensity)),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
    );

    if (rayIntensity > 0) {
      final double spikeAlpha = (isCloudy ? 0.35 : 0.7) * rayIntensity;
      final Paint spikePaint = Paint()
        ..shader = ui.Gradient.radial(
          Offset.zero,
          280,
          [Colors.white.withValues(alpha: spikeAlpha), Colors.white.withValues(alpha: 0.0)],
        )
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12);

      canvas.save();
      canvas.translate(sunPosition.dx, sunPosition.dy);
      canvas.rotate(animVal * pi / 2);
      for (int i = 0; i < 4; i++) {
        canvas.rotate(pi / 4);
        final double spikeLength = (i.isEven ? 280.0 : 160.0) + pulse;
        canvas.drawOval(Rect.fromCenter(center: Offset.zero, width: spikeLength * 2, height: 16), spikePaint);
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
          [Colors.white.withValues(alpha: isCloudy ? 0.27 : 0.9), Colors.white.withValues(alpha: 0.0)],
        ),
    );

    canvas.drawCircle(
      sunPosition,
      isCloudy ? 60 : 35,
      Paint()
        ..color = Colors.white.withValues(alpha: isCloudy ? 0.4 : 1.0)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );

    canvas.restore();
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
      Paint()..color = Colors.white.withValues(alpha: (flashAlpha * 0.3).clamp(0.0, 1.0)),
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

  // 合併原本完全相同的 _drawBokeh 與 _drawClouds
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

  void _drawRain(Canvas canvas, {required double slant}) {
    final Paint rainPaint = Paint()..strokeCap = StrokeCap.round;
    for (final p in particles) {
      final Offset start = Offset(p.x, p.y);
      final Offset end = Offset(p.x + p.speed * slant, p.y + p.size * 0.6);
      rainPaint
        ..shader = ui.Gradient.linear(start, end, [p.color.withValues(alpha: 0.0), p.color.withValues(alpha: p.opacity)])
        ..strokeWidth = 1.5 + p.size * 0.05;
      canvas.drawLine(start, end, rainPaint);
    }
  }

  void _drawSnow(Canvas canvas) {
    final Paint snowPaint = Paint()..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5);
    for (final p in particles) {
      snowPaint.color = p.color.withValues(alpha: p.opacity);
      canvas.drawCircle(Offset(p.x, p.y), p.size, snowPaint);
    }
  }

  @override
  bool shouldRepaint(covariant WeatherPainter oldDelegate) => oldDelegate.condition != condition;
}