import 'dart:math' as math;
import 'package:flutter/material.dart';

/// 覆盖在 Navigator 上方，首页加载和通知路由无需等待动画。
class LaunchSplash extends StatefulWidget {
  const LaunchSplash({super.key, required this.child});
  final Widget child;

  @override
  State<LaunchSplash> createState() => _LaunchSplashState();
}

class _LaunchSplashState extends State<LaunchSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _time = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1350),
  );
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _time.forward().whenComplete(() {
      if (mounted) setState(() => _finished = true);
    });
  }

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final show = !_finished && !MediaQuery.disableAnimationsOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(excluding: show, child: widget.child),
        if (show)
          BlockSemantics(
            child: AbsorbPointer(
              child: FadeTransition(
                opacity: _time
                    .drive(
                      CurveTween(
                        curve: const Interval(.76, 1, curve: Curves.easeInOut),
                      ),
                    )
                    .drive(Tween(begin: 1.0, end: 0.0)),
                child: Material(
                  color: const Color(0xff07090e),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const RepaintBoundary(
                        child: CustomPaint(painter: _Sky()),
                      ),
                      SafeArea(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ScaleTransition(
                                    scale: _time
                                        .drive(
                                          CurveTween(
                                            curve: const Interval(
                                              0,
                                              .54,
                                              curve: Curves.easeOutCubic,
                                            ),
                                          ),
                                        )
                                        .drive(Tween(begin: .84, end: 1.0)),
                                    child: CustomPaint(
                                      painter: _Orbit(_time),
                                      child: Padding(
                                        padding: const EdgeInsets.all(43),
                                        child: Image.asset(
                                          'assets/nioma_logo.png',
                                          width: 90,
                                          height: 90,
                                          excludeFromSemantics: true,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 28),
                                  const Text(
                                    'WORKSPACE & INTELLIGENCE',
                                    style: TextStyle(
                                      color: Color(0xff99bdf1),
                                      fontSize: 10,
                                      letterSpacing: 2.2,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  const Padding(
                                    padding: EdgeInsets.only(left: 10),
                                    child: Text(
                                      'NIOMA',
                                      style: TextStyle(
                                        color: Color(0xfff0f4ff),
                                        fontSize: 42,
                                        letterSpacing: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 26),
                                  SizedBox(
                                    width: 184,
                                    height: 2,
                                    child: AnimatedBuilder(
                                      animation: _time,
                                      builder: (_, child) => Align(
                                        alignment: Alignment.centerLeft,
                                        child: FractionallySizedBox(
                                          widthFactor: const Interval(
                                            0,
                                            .76,
                                            curve: Curves.easeInOut,
                                          ).transform(_time.value),
                                          child: child,
                                        ),
                                      ),
                                      child: const DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [
                                              Color(0xff7869ec),
                                              Color(0xff61baff),
                                              Color(0xff80f2cc),
                                            ],
                                          ),
                                        ),
                                        child: SizedBox.expand(),
                                      ),
                                    ),
                                  ),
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
          ),
      ],
    );
  }
}

class _Sky extends CustomPainter {
  const _Sky();
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    for (final (center, color) in const [
      (Alignment(-.72, -.76), Color(0x492f6fed)),
      (Alignment(.81, .78), Color(0x428b5cf6)),
      (Alignment(0, -.18), Color(0x3038bdf8)),
    ]) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: center,
            radius: .95,
            colors: [color, color.withAlpha(0)],
          ).createShader(rect),
      );
    }
    final ink = Paint()
      ..color = const Color(0x0b95caff)
      ..strokeWidth = .6;
    for (double x = size.width / 2 % 36; x < size.width; x += 36) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), ink);
    }
    for (double y = size.height / 2 % 36; y < size.height; y += 36) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), ink);
    }
    final stars = math.Random(42);
    for (int i = 0; i < 72; i++) {
      canvas.drawCircle(
        Offset(
          stars.nextDouble() * size.width,
          stars.nextDouble() * size.height,
        ),
        stars.nextDouble() + .25,
        ink..color = const Color(0x6399c8ff),
      );
    }
  }

  @override
  bool shouldRepaint(_Sky old) => false;
}

class _Orbit extends CustomPainter {
  _Orbit(this.time) : super(repaint: time);
  final Animation<double> time;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final radius in [69.0, 85.0]) {
      final outer = radius > 70;
      final angle = (outer ? 1 : -1) * (time.value * 2.9 + .5);
      final rect = Rect.fromCircle(center: center, radius: radius);
      canvas.drawCircle(
        center,
        radius,
        stroke..color = const Color(0x409ac6ff),
      );
      for (int i = 0; i < 2; i++) {
        final start = angle + i * math.pi;
        canvas.drawArc(
          rect,
          start,
          .79,
          false,
          stroke
            ..color = outer ? const Color(0xff78baff) : const Color(0xff88e6d1),
        );
        canvas.drawCircle(
          center + Offset.fromDirection(start, radius),
          2,
          Paint()..color = stroke.color,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Orbit old) => old.time != time;
}
