import 'dart:async';
import 'dart:io';

import 'package:ente_components/ente_components.dart';
import 'package:material_ui/material_ui.dart';

class CodeTimerProgress extends StatefulWidget {
  final int period;
  final bool isCompactMode;
  final int timeOffsetInMilliseconds;
  const CodeTimerProgress({
    super.key,
    required this.period,
    this.isCompactMode = false,
    this.timeOffsetInMilliseconds = 0,
  });

  @override
  State<CodeTimerProgress> createState() => _CodeTimerProgressState();
}

class _CodeTimerProgressState extends State<CodeTimerProgress> {
  late final Timer _timer;
  late final ValueNotifier<double> _progress;
  late int _periodInMillis;

  final int _updateIntervalMs = (Platform.isAndroid || Platform.isIOS)
      ? 16
      : 500;

  @override
  void initState() {
    super.initState();
    _periodInMillis = widget.period * 1000;
    _progress = ValueNotifier<double>(0.0);
    _updateTimeRemaining(DateTime.now().millisecondsSinceEpoch);

    _timer = Timer.periodic(Duration(milliseconds: _updateIntervalMs), (timer) {
      final now = DateTime.now().millisecondsSinceEpoch;
      _updateTimeRemaining(now);
    });
  }

  void _updateTimeRemaining(int currentMilliSeconds) {
    final elapsed =
        (currentMilliSeconds + widget.timeOffsetInMilliseconds) %
        _periodInMillis;
    final timeRemaining = _periodInMillis - elapsed;
    _progress.value = timeRemaining / _periodInMillis;
  }

  @override
  void didUpdateWidget(covariant CodeTimerProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period ||
        oldWidget.timeOffsetInMilliseconds != widget.timeOffsetInMilliseconds) {
      _periodInMillis = widget.period * 1000;
      _updateTimeRemaining(DateTime.now().millisecondsSinceEpoch);
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return SizedBox(
      height: widget.isCompactMode ? 3.0 : 5.0,
      width: double.infinity,
      child: ValueListenableBuilder<double>(
        valueListenable: _progress,
        builder: (context, progress, _) {
          return CustomPaint(
            painter: _ProgressPainter(
              progress: progress,
              color: progress > 0.4 ? colors.primary : colors.caution,
            ),
          );
        },
      ),
    );
  }
}

class _ProgressPainter extends CustomPainter {
  final double progress;
  final Color color;

  const _ProgressPainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || size.width <= 0 || size.height <= 0) return;

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final double width = size.width * progress.clamp(0.0, 1.0);
    final rect = RRect.fromRectAndCorners(
      Rect.fromLTWH(0, 0, width, size.height),
      topRight: Radius.circular(size.height),
      bottomRight: Radius.circular(size.height),
    );

    canvas.drawRRect(rect, paint);
  }

  @override
  bool shouldRepaint(_ProgressPainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.color != color;
  }
}
