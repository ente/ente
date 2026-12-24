import 'dart:async';

import 'package:ente_strings/ente_strings.dart';
import 'package:material_ui/material_ui.dart';

class ResendCodeButton extends StatefulWidget {
  final String email;
  final Future<void> Function()? onPressed;
  final ButtonStyle? style;

  const ResendCodeButton({
    required this.email,
    required this.onPressed,
    this.style,
    super.key,
  });

  static final _deadlines = <String, DateTime>{};

  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  static void recordSend(String email) {
    _deadlines[email.trim().toLowerCase()] = now().add(
      const Duration(seconds: 30),
    );
  }

  @override
  State<ResendCodeButton> createState() => _ResendCodeButtonState();
}

class _ResendCodeButtonState extends State<ResendCodeButton> {
  Timer? _timer;

  int get _seconds {
    final deadline =
        ResendCodeButton._deadlines[widget.email.trim().toLowerCase()];
    if (deadline == null) return 0;
    return (deadline.difference(ResendCodeButton.now()).inMilliseconds / 1000)
        .ceil();
  }

  @override
  void initState() {
    super.initState();
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    if (_seconds <= 0) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_seconds <= 0) timer.cancel();
      setState(() {});
    });
  }

  Future<void> _resend() async {
    await widget.onPressed!();
    if (mounted) setState(_startTimer);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = _seconds;
    return TextButton(
      style: widget.style,
      onPressed: widget.onPressed == null || seconds > 0 ? null : _resend,
      child: Text(
        seconds > 0
            ? context.strings.resendCodeInSeconds(seconds: seconds)
            : context.strings.resendCode,
      ),
    );
  }
}
