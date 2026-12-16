import "package:ente_components/ente_components.dart";
import "package:ente_lock_screen/lock_screen_settings.dart";
import 'package:ente_lock_screen/ui/lock_screen_app_bar_logo.dart';
import "package:ente_lock_screen/ui/lock_screen_confirm_password.dart";
import "package:ente_lock_screen/ui/lock_screen_submit_fab.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";

class LockScreenPassword extends StatefulWidget {
  const LockScreenPassword({super.key, this.verify = false});

  final bool verify;
  @override
  State<LockScreenPassword> createState() => _LockScreenPasswordState();
}

class _LockScreenPasswordState extends State<LockScreenPassword> {
  final _passwordController = TextEditingController(text: null);
  final _focusNode = FocusNode();
  final _isFormValid = ValueNotifier<bool>(false);
  final _submitNotifier = ValueNotifier(false);

  final _lockscreenSetting = LockScreenSettings.instance;
  @override
  void dispose() {
    super.dispose();
    _submitNotifier.dispose();
    _focusNode.dispose();
    _isFormValid.dispose();
    _passwordController.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorTheme = context.componentColors;
    final strings = context.strings;
    final acceptsPin =
        widget.verify && _lockscreenSetting.hasLegacyPinCandidate;
    final title = widget.verify
        ? strings.enterAppLockPassword
        : strings.setNewPassword;

    return Scaffold(
      backgroundColor: colorTheme.backgroundBase,
      appBar: AppBar(
        backgroundColor: colorTheme.backgroundBase,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          onPressed: () {
            FocusScope.of(context).unfocus();
            Navigator.of(context).pop(false);
          },
          icon: Icon(Icons.arrow_back, color: colorTheme.textBase),
        ),
        centerTitle: true,
        title: const LockScreenAppBarLogo(),
      ),
      floatingActionButton: LockScreenSubmitFab(
        label: context.strings.next,
        isFormValid: _isFormValid,
        onSubmit: () => _submitNotifier.value = !_submitNotifier.value,
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      body: SingleChildScrollView(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const SizedBox(height: 40),
                Image.asset(
                  'assets/lock_screen_icon.png',
                  width: 129,
                  height: 95,
                ),
                const SizedBox(height: 24),
                Text(
                  acceptsPin ? strings.appLock : title,
                  textAlign: TextAlign.center,
                  style: TextStyles.bodyBold,
                ),
                const Padding(padding: EdgeInsets.all(12)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: AndroidTextInputAutofocus(
                    focusNode: _focusNode,
                    child: TextInputComponent(
                      controller: _passwordController,
                      hintText: acceptsPin
                          ? "${strings.pin} / ${strings.password}"
                          : strings.password,
                      autofocus: true,
                      focusNode: _focusNode,
                      textCapitalization: TextCapitalization.none,
                      textInputAction: TextInputAction.done,
                      isPasswordInput: true,
                      onChanged: (p0) {
                        _isFormValid.value = p0.isNotEmpty;
                      },
                      onSubmit: (p0) {
                        return _confirmPassword();
                      },
                      submitNotifier: _submitNotifier,
                    ),
                  ),
                ),
                const Padding(padding: EdgeInsets.all(12)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _verifyPassword(String inputtedPassword) async {
    final bool verified;
    try {
      verified = await _lockscreenSetting.verifySecret(inputtedPassword);
    } catch (error, stack) {
      Logger("AppLock").warning("Could not verify the password", error, stack);
      if (mounted) {
        _passwordController.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.strings.somethingWentWrong)),
        );
      }
      return;
    }
    if (!mounted) return;
    if (verified) {
      Navigator.of(context).pop(true);
      return;
    }
    if (!_lockscreenSetting.canAttempt) {
      Navigator.of(context).pop(false);
      return;
    }
    _passwordController.clear();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.strings.incorrectPasswordTitle)),
    );
    await HapticFeedback.vibrate();
  }

  Future<void> _confirmPassword() async {
    if (_passwordController.text.isEmpty) return;

    if (widget.verify) {
      await _verifyPassword(_passwordController.text);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (BuildContext context) =>
            LockScreenConfirmPassword(password: _passwordController.text),
      ),
    );
    if (mounted) {
      _passwordController.clear();
    }
  }
}
