import 'dart:async';
import 'dart:io';

import 'package:ente_accounts/ente_accounts.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_lock_screen/auth_util.dart';
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:ente_lock_screen/ui/local_authentication_unavailable_dialog.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/utils/dialog_util.dart';
import 'package:ente_ui/utils/toast_util.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

class LockScreen extends StatefulWidget {
  final LockScreenHost config;

  final String Function(BuildContext context)? authReasonBuilder;

  final Future<void> Function(BuildContext context)? onLogout;

  const LockScreen(
    this.config, {
    this.authReasonBuilder,
    this.onLogout,
    super.key,
  });

  @override
  State<LockScreen> createState() => _LockScreenState();
}

enum _ResumePrompt { none, pending, suppressed }

class _LockScreenState extends State<LockScreen> with WidgetsBindingObserver {
  final _logger = Logger("LockScreen");
  final _settings = LockScreenSettings.instance;
  bool _prompting = false;
  _ResumePrompt _resumePrompt = _ResumePrompt.none;
  Timer? _cooldownTimer;
  int remainingTimeInSeconds = 0;
  int _cooldownMs = 0;
  bool get isTimerRunning => remainingTimeInSeconds > 0;

  @override
  void initState() {
    _logger.info("initiatingState");
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((timeStamp) {
      final Map<String, dynamic>? args =
          ModalRoute.of(context)?.settings.arguments as Map<String, dynamic>?;
      final bool isManualPresentation = args?['manual'] as bool? ?? false;
      if (!isManualPresentation) {
        _showLockScreen();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorTheme = context.componentColors;
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        leading: widget.config.isLoggedIn()
            ? IconButton(
                icon: const Icon(Icons.logout_outlined),
                color: colorTheme.textBase,
                onPressed: () {
                  _onLogoutTapped(context);
                },
              )
            : const SizedBox.shrink(),
      ),
      body: GestureDetector(
        onTap: _showLockScreen,
        child: Center(
          child: Column(
            children: [
              const Spacer(),
              SizedBox(
                height: 120,
                width: 120,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 82,
                      height: 82,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [
                            colorTheme.strokeDark,
                            colorTheme.strokeFaint,
                            colorTheme.strokeDark,
                            colorTheme.strokeFaint,
                          ],
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(1.0),
                        child: Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colorTheme.backgroundBase,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 75,
                      width: 75,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween<double>(
                          begin: isTimerRunning ? 0 : 1,
                          end: isTimerRunning ? _getFractionOfTimeElapsed() : 1,
                        ),
                        duration: const Duration(seconds: 1),
                        builder: (context, value, _) =>
                            CircularProgressIndicator(
                              backgroundColor: colorTheme.strokeFaint,
                              value: value,
                              color: colorTheme.primary,
                              strokeWidth: 1.5,
                            ),
                      ),
                    ),
                    Icon(Icons.lock, size: 30, color: colorTheme.textBase),
                  ],
                ),
              ),
              const Spacer(),
              isTimerRunning
                  ? Stack(
                      alignment: Alignment.center,
                      children: [
                        Text(
                              context.strings.tooManyIncorrectAttempts,
                              style: TextStyles.body,
                            )
                            .animate(delay: const Duration(milliseconds: 2000))
                            .fadeOut(
                              duration: 400.ms,
                              curve: Curves.easeInOutCirc,
                            ),
                        Text(
                              _formatTime(remainingTimeInSeconds),
                              style: TextStyles.body,
                            )
                            .animate(delay: const Duration(milliseconds: 2250))
                            .fadeIn(
                              duration: 400.ms,
                              curve: Curves.easeInOutCirc,
                            ),
                      ],
                    )
                  : GestureDetector(
                      onTap: () => _showLockScreen(),
                      child: Text(
                        context.strings.tapToUnlock,
                        style: TextStyles.body,
                      ),
                    ),
              const Padding(padding: EdgeInsets.only(bottom: 24)),
            ],
          ),
        ),
      ),
    );
  }

  void _onLogoutTapped(BuildContext context) {
    unawaited(
      showBottomSheetComponent(
        context: context,
        builder: (_) => BottomSheetComponent(
          title: context.strings.warning,
          message: context.strings.areYouSureYouWantToLogout,
          illustration: Image.asset("assets/warning-grey.png"),
          actions: [
            ButtonComponent(
              label: context.strings.yes,
              variant: ButtonComponentVariant.critical,
              onTap: () async {
                if (widget.onLogout != null) {
                  await widget.onLogout!(context);
                } else {
                  await UserService.instance.logout(context);
                }
                // Restart from a clean process after logout.
                Process.killPid(pid, ProcessSignal.sigkill);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cooldownTimer?.cancel();
      if (!_prompting && _resumePrompt != _ResumePrompt.suppressed) {
        _resumePrompt = _ResumePrompt.pending;
      }
    } else {
      final prompt = _resumePrompt == _ResumePrompt.pending;
      _resumePrompt = _ResumePrompt.none;
      if (prompt) unawaited(_showLockScreen());
    }
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  double _getFractionOfTimeElapsed() {
    if (_cooldownMs == 0) return 1;
    return (1 - remainingTimeInSeconds * 1000 / _cooldownMs).clamp(0.0, 1.0);
  }

  String _formatTime(int seconds) {
    final int hours = seconds ~/ 3600;
    final int minutes = (seconds % 3600) ~/ 60;
    final int remainingSeconds = seconds % 60;

    if (hours > 0) {
      return "${hours}h ${minutes}m";
    } else if (minutes > 0) {
      return "${minutes}m ${remainingSeconds}s";
    } else {
      return "${remainingSeconds}s";
    }
  }

  Future<bool> _applyAttemptPolicy({required bool promptWhenResumed}) async {
    _cooldownTimer?.cancel();
    if (_settings.sharesAttempts) {
      await _settings.reloadAttempts();
      if (!mounted) return false;
    }
    final status = _settings.attemptStatus;
    if (status.logout) {
      final appLock = AppLock.of(context)!;
      final lockRoute = ModalRoute.of(context)!;
      final dialog = createProgressDialog(context, context.strings.loggingOut);
      await dialog.show();
      try {
        await widget.config.logout();
      } finally {
        await dialog.hide();
      }
      if (mounted) await appLock.didLogOut(lockRoute);
      return false;
    }
    final remaining = Duration(milliseconds: status.remainingMs);
    final seconds = (remaining.inMilliseconds + 999) ~/ 1000;
    if (remainingTimeInSeconds != seconds || _cooldownMs != status.cooldownMs) {
      setState(() {
        remainingTimeInSeconds = seconds;
        _cooldownMs = status.cooldownMs;
      });
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      _resumePrompt = promptWhenResumed || seconds > 0
          ? _ResumePrompt.pending
          : _ResumePrompt.suppressed;
      return false;
    }
    if (seconds == 0) return true;
    _cooldownTimer = Timer(
      seconds == 1 ? remaining : const Duration(seconds: 1),
      _showLockScreen,
    );
    return false;
  }

  Future<void> _showLockScreen() async {
    if (_prompting) return;
    _prompting = true;
    try {
      if (!await _applyAttemptPolicy(promptWhenResumed: true) || !mounted) {
        return;
      }
      final result = await requestAuthentication(
        context,
        widget.authReasonBuilder?.call(context) ??
            context.strings.authToViewSecrets,
        macOSReason: context.strings.unlock,
        isOpeningApp: true,
      );
      if (!mounted) return;
      if (result) {
        AppLock.of(context)?.didUnlock();
      } else {
        await _applyAttemptPolicy(promptWhenResumed: false);
      }
    } on WindowsLocalAuthenticationException catch (e, s) {
      _logger.warning("Windows local authentication failed", e, s);
      if (mounted) {
        showToast(context, e.userMessage);
      }
    } on LocalAuthenticationUnavailableException catch (e, s) {
      _logger.warning("System local authentication unavailable", e, s);
      if (mounted) {
        await showLocalAuthenticationUnavailableMessage(
          context,
          e,
          onOpenGuide: () {
            _resumePrompt = _ResumePrompt.suppressed;
          },
        );
      }
    } catch (e, s) {
      _logger.severe("Failed to show lock screen", e, s);
    } finally {
      _prompting = false;
    }
  }
}
