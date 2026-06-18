import 'dart:math' as math;
import 'package:flutter/material.dart';

class RivieraLoader extends StatefulWidget {
  final String backgroundAsset;

  const RivieraLoader({
    Key? key,
    this.backgroundAsset = 'assets/riviera_bg.png',
  }) : super(key: key);

  @override
  State<RivieraLoader> createState() => _RivieraLoaderState();
}

class _RivieraLoaderState extends State<RivieraLoader>
    with TickerProviderStateMixin {
  late AnimationController _progressController;
  late AnimationController _shimmerController;
  late Animation<double> _progressAnimation;

  @override
  void initState() {
    super.initState();

    _progressController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3000),
    );

    _progressAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _progressController,
        curve: Curves.easeInOut,
      ),
    );

    _progressController.repeat();

    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat();
  }

  @override
  void dispose() {
    _progressController.dispose();
    _shimmerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: BoxDecoration(
          image: DecorationImage(
            image: AssetImage(widget.backgroundAsset),
            fit: BoxFit.cover,
            alignment: Alignment.center,
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              const Spacer(),
              // Текст "Loading..."
              AnimatedBuilder(
                animation: _shimmerController,
                builder: (context, child) {
                  final double opacity = 0.6 +
                      0.4 *
                          math.sin(
                              _shimmerController.value * math.pi * 2);
                  return Opacity(
                    opacity: opacity,
                    child: const Text(
                      'Loading...',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.2,
                        shadows: [
                          Shadow(
                            color: Colors.black54,
                            blurRadius: 6,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              // Прогресс-бар
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 50),
                child: AnimatedBuilder(
                  animation: _progressAnimation,
                  builder: (context, child) {
                    return CustomPaint(
                      size: const Size(double.infinity, 20),
                      painter: _RivieraProgressPainter(
                        progress: _progressAnimation.value,
                        shimmerValue: _shimmerController.value,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }
}

class _RivieraProgressPainter extends CustomPainter {
  final double progress;
  final double shimmerValue;

  _RivieraProgressPainter({
    required this.progress,
    required this.shimmerValue,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double width = size.width;
    final double height = size.height;
    final double radius = height / 2;

    // Фон полоски
    final RRect backgroundRRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, width, height),
      Radius.circular(radius),
    );

    final Paint backgroundPaint = Paint()
      ..color = const Color(0xFF1A4A4A).withOpacity(0.85)
      ..style = PaintingStyle.fill;

    canvas.drawRRect(backgroundRRect, backgroundPaint);

    // Обводка
    final Paint borderPaint = Paint()
      ..color = const Color(0xFF3DDAD7).withOpacity(0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    canvas.drawRRect(backgroundRRect, borderPaint);

    // Заполнение
    final double fillWidth = (width - 4) * progress;
    if (fillWidth <= 0) return;

    final RRect fillRRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(2, 2, fillWidth, height - 4),
      Radius.circular(radius - 2),
    );

    // Бирюзовый градиент (в цвет "PARADISE BAY")
    final Paint fillPaint = Paint()
      ..shader = const LinearGradient(
        colors: [
          Color(0xFF4DDBC1),
          Color(0xFF3CC8B4),
          Color(0xFF2AB5A0),
          Color(0xFF5DE6D0),
        ],
        stops: [0.0, 0.4, 0.7, 1.0],
      ).createShader(Rect.fromLTWH(0, 0, width, height));

    canvas.drawRRect(fillRRect, fillPaint);

    // Shimmer
    final double shimmerX = shimmerValue * (fillWidth + 60) - 30;
    final Paint shimmerPaint = Paint()
      ..shader = LinearGradient(
        colors: [
          Colors.white.withOpacity(0.0),
          Colors.white.withOpacity(0.5),
          Colors.white.withOpacity(0.0),
        ],
      ).createShader(
        Rect.fromLTWH(shimmerX - 25, 0, 50, height),
      );

    canvas.save();
    canvas.clipRRect(fillRRect);
    canvas.drawRect(
      Rect.fromLTWH(shimmerX - 25, 2, 50, height - 4),
      shimmerPaint,
    );
    canvas.restore();

    // Верхний блик
    final RRect topHighlight = RRect.fromRectAndRadius(
      Rect.fromLTWH(4, 4, fillWidth - 4, (height - 4) * 0.35),
      Radius.circular(radius),
    );

    final Paint highlightPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withOpacity(0.4),
          Colors.white.withOpacity(0.0),
        ],
      ).createShader(
        Rect.fromLTWH(4, 4, fillWidth - 4, (height - 4) * 0.35),
      );

    canvas.save();
    canvas.clipRRect(fillRRect);
    canvas.drawRRect(topHighlight, highlightPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RivieraProgressPainter oldDelegate) =>
      oldDelegate.progress != progress ||
          oldDelegate.shimmerValue != shimmerValue;
}