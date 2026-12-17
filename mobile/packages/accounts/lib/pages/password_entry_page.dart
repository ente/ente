import 'dart:async';

import 'package:ente_accounts/ente_accounts.dart';
import 'package:ente_accounts/widgets/account_app_bar_logo.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_strings/ente_strings.dart';
import "package:ente_ui/components/alert_bottom_sheet.dart";
import "package:ente_ui/components/base_bottom_sheet.dart";
import 'package:ente_ui/components/buttons/dynamic_fab.dart';
import 'package:ente_ui/pages/base_home_page.dart';
import 'package:ente_ui/theme/ente_theme.dart';
import 'package:ente_ui/utils/dialog_util.dart';
import 'package:ente_ui/utils/toast_util.dart';
import 'package:ente_utils/platform_util.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:password_strength/password_strength.dart';
import 'package:styled_text/styled_text.dart';

enum PasswordEntryMode { set, update, reset }

class PasswordEntryPage extends StatefulWidget {
  final BaseConfiguration config;
  final PasswordEntryMode mode;
  final BaseHomePage homePage;
  final LoginResult_Signup? registration;

  const PasswordEntryPage(this.config, this.mode, this.homePage, {super.key})
    : assert(mode != PasswordEntryMode.set),
      registration = null;

  const PasswordEntryPage.signup(
    this.config,
    LoginResult_Signup this.registration,
    this.homePage, {
    super.key,
  }) : mode = PasswordEntryMode.set;

  @override
  State<PasswordEntryPage> createState() => _PasswordEntryPageState();
}

class _PasswordEntryPageState extends State<PasswordEntryPage> {
  static const kMildPasswordStrengthThreshold = 0.4;
  static const kStrongPasswordStrengthThreshold = 0.7;

  final _logger = Logger((_PasswordEntryPageState).toString());
  final _passwordController1 = TextEditingController(),
      _passwordController2 = TextEditingController();
  Color? _validFieldValueColor;
  bool _autoSubmitting = false;
  bool _isSettingPassword = false;
  Signup? _retrySignup;
  String _passwordInInputBox = '';
  String _passwordInInputConfirmationBox = '';
  double _passwordStrength = 0.0;
  bool _password1Visible = false;
  bool _password2Visible = false;
  final _password1FocusNode = FocusNode();
  final _password2FocusNode = FocusNode();
  bool _password1InFocus = false;
  bool _password2InFocus = false;

  bool _passwordsMatch = false;
  bool _isPasswordValid = false;

  bool get _hasValidMatchingPasswords =>
      _isPasswordValid &&
      _passwordInInputBox.isNotEmpty &&
      _passwordInInputConfirmationBox.isNotEmpty &&
      _passwordInInputBox == _passwordInInputConfirmationBox;

  @override
  void initState() {
    super.initState();
    if (widget.mode == PasswordEntryMode.set) {
      final password = widget.config.getVolatilePassword();
      widget.config.resetVolatilePassword();
      if (password != null) {
        _autoSubmitting = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_finishSignup(password));
        });
      }
    }
    _password1FocusNode.addListener(() {
      setState(() {
        _password1InFocus = _password1FocusNode.hasFocus;
      });
    });
    _password2FocusNode.addListener(() {
      setState(() {
        _password2InFocus = _password2FocusNode.hasFocus;
      });
    });
  }

  @override
  void dispose() {
    _retrySignup?.dispose();
    widget.registration?.signup.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isKeypadOpen = MediaQuery.of(context).viewInsets.bottom > 100;

    FloatingActionButtonLocation? fabLocation() {
      if (isKeypadOpen) {
        return null;
      } else {
        return FloatingActionButtonLocation.centerFloat;
      }
    }

    final colorScheme = getEnteColorScheme(context);
    _validFieldValueColor = colorScheme.primary700.withValues(alpha: 0.2);

    String title = context.strings.setPasswordTitle;
    if (widget.mode == PasswordEntryMode.update) {
      title = context.strings.changePasswordTitle;
    } else if (widget.mode == PasswordEntryMode.reset) {
      title = context.strings.resetPasswordTitle;
    } else if (_autoSubmitting) {
      title = context.strings.encryptionKeys;
    }
    final retry = _retrySignup != null;
    return Scaffold(
      resizeToAvoidBottomInset: isKeypadOpen,
      backgroundColor: colorScheme.backgroundBase,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: colorScheme.backgroundBase,
        centerTitle: true,
        title: const AccountAppBarLogo(),
        leading: widget.mode == PasswordEntryMode.reset
            ? Container()
            : IconButton(
                icon: const Icon(Icons.arrow_back),
                color: getAccountAppBarColor(context),
                onPressed: () {
                  Navigator.of(context).pop();
                },
              ),
      ),
      body: retry
          ? Center(child: Text(context.strings.somethingWentWrong))
          : _getBody(title),
      floatingActionButton: DynamicFAB(
        isKeypadOpen: isKeypadOpen,
        isFormValid: retry || (_passwordsMatch && _isPasswordValid),
        buttonText: retry ? context.strings.retry : title,
        onPressedFunction: () {
          if (widget.mode == PasswordEntryMode.set) {
            _finishSignup(_passwordController1.text);
          } else {
            _updatePassword();
          }
          FocusScope.of(context).unfocus();
        },
      ),
      floatingActionButtonLocation: fabLocation(),
      floatingActionButtonAnimator: NoScalingAnimation(),
    );
  }

  Widget _getBody(String title) {
    final email = widget.config.getEmail();
    final colorScheme = getEnteColorScheme(context);
    final textTheme = getEnteTextTheme(context);

    var passwordStrengthText = context.strings.weakStrength;
    var passwordStrengthColor = Colors.redAccent;
    if (_passwordStrength > kStrongPasswordStrengthThreshold) {
      passwordStrengthText = context.strings.strongStrength;
      passwordStrengthColor = Colors.greenAccent;
    } else if (_passwordStrength > kMildPasswordStrengthThreshold) {
      passwordStrengthText = context.strings.moderateStrength;
      passwordStrengthColor = Colors.orangeAccent;
    }

    if (_autoSubmitting) {
      return Container();
    }
    return Column(
      children: [
        Expanded(
          child: AutofillGroup(
            child: FocusTraversalGroup(
              policy: OrderedTraversalPolicy(),
              child: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 24),
                        Text(
                          title,
                          style: textTheme.h3Bold.copyWith(
                            color: colorScheme.textBase,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.mode == PasswordEntryMode.set
                              ? context.strings.enterPasswordToEncrypt
                              : context.strings.enterNewPasswordToEncrypt,
                          textAlign: TextAlign.start,
                          style: textTheme.small.copyWith(
                            color: colorScheme.textMuted,
                          ),
                        ),
                        const SizedBox(height: 8),
                        StyledText(
                          text: context.strings.passwordWarning,
                          style: textTheme.small.copyWith(
                            color: colorScheme.textMuted,
                          ),
                          tags: {
                            'underline': StyledTextTag(
                              style: textTheme.small.copyWith(
                                color: colorScheme.textMuted,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                          },
                        ),
                        const SizedBox(height: 24),
                        Text(
                          context.strings.password,
                          style: textTheme.bodyBold.copyWith(
                            color: colorScheme.textBase,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Visibility(
                          // Prompts platform password saving.
                          visible: false,
                          child: TextFormField(
                            autofillHints: const [AutofillHints.email],
                            autocorrect: false,
                            keyboardType: TextInputType.emailAddress,
                            initialValue: email,
                            textInputAction: TextInputAction.next,
                          ),
                        ),
                        TextFormField(
                          autofillHints: const [AutofillHints.newPassword],
                          onFieldSubmitted: (_) {
                            do {
                              FocusScope.of(context).nextFocus();
                            } while (FocusScope.of(
                                  context,
                                ).focusedChild!.context ==
                                null);
                          },
                          decoration: InputDecoration(
                            fillColor: _isPasswordValid
                                ? _validFieldValueColor
                                : colorScheme.backdropBase,
                            filled: true,
                            hintText: context.strings.enterYourPasswordHint,
                            hintStyle: TextStyle(color: colorScheme.textMuted),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            border: OutlineInputBorder(
                              borderSide: BorderSide.none,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderSide: BorderSide.none,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            suffixIcon: _password1InFocus
                                ? IconButton(
                                    icon: Icon(
                                      _password1Visible
                                          ? Icons.visibility
                                          : Icons.visibility_off,
                                      color: colorScheme.textMuted,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      setState(() {
                                        _password1Visible = !_password1Visible;
                                      });
                                    },
                                  )
                                : _isPasswordValid
                                ? Icon(
                                    Icons.check,
                                    color: colorScheme.primary700,
                                  )
                                : null,
                          ),
                          style: textTheme.body.copyWith(
                            color: colorScheme.textBase,
                          ),
                          obscureText: !_password1Visible,
                          controller: _passwordController1,
                          autofocus: false,
                          autocorrect: false,
                          keyboardType: TextInputType.visiblePassword,
                          onChanged: (password) {
                            setState(() {
                              _passwordInInputBox = password;
                              _passwordStrength = estimatePasswordStrength(
                                password,
                              );
                              _isPasswordValid =
                                  _passwordStrength >=
                                  kMildPasswordStrengthThreshold;
                              _passwordsMatch = _hasValidMatchingPasswords;
                            });
                          },
                          textInputAction: TextInputAction.next,
                          focusNode: _password1FocusNode,
                        ),
                        Opacity(
                          opacity:
                              (_passwordInInputBox != '') && _password1InFocus
                              ? 1
                              : 0,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              context.strings.passwordStrength(
                                passwordStrengthValue: passwordStrengthText,
                              ),
                              style: TextStyle(color: passwordStrengthColor),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          context.strings.confirmPassword,
                          style: textTheme.bodyBold.copyWith(
                            color: colorScheme.textBase,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextFormField(
                          keyboardType: TextInputType.visiblePassword,
                          controller: _passwordController2,
                          obscureText: !_password2Visible,
                          autofillHints: const [AutofillHints.newPassword],
                          onEditingComplete: () =>
                              TextInput.finishAutofillContext(),
                          decoration: InputDecoration(
                            fillColor: _passwordsMatch
                                ? _validFieldValueColor
                                : colorScheme.backdropBase,
                            filled: true,
                            hintText: context.strings.enterYourPasswordHint,
                            hintStyle: TextStyle(color: colorScheme.textMuted),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            suffixIcon: _password2InFocus
                                ? IconButton(
                                    icon: Icon(
                                      _password2Visible
                                          ? Icons.visibility
                                          : Icons.visibility_off,
                                      color: colorScheme.textMuted,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      setState(() {
                                        _password2Visible = !_password2Visible;
                                      });
                                    },
                                  )
                                : _passwordsMatch
                                ? Icon(
                                    Icons.check,
                                    color: colorScheme.primary700,
                                  )
                                : null,
                            border: OutlineInputBorder(
                              borderSide: BorderSide.none,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderSide: BorderSide.none,
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          style: textTheme.body.copyWith(
                            color: colorScheme.textBase,
                          ),
                          focusNode: _password2FocusNode,
                          onChanged: (cnfPassword) {
                            setState(() {
                              _passwordInInputConfirmationBox = cnfPassword;
                              _passwordsMatch = _hasValidMatchingPasswords;
                            });
                          },
                        ),
                        const SizedBox(height: 16),
                        Align(
                          alignment: Alignment.centerRight,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: () {
                              PlatformUtil.openWebView(
                                context,
                                "${context.strings.howItWorks}?",
                                "https://ente.com/architecture",
                              );
                            },
                            child: Text(
                              "${context.strings.howItWorks}?",
                              style: textTheme.body.copyWith(
                                color: colorScheme.primary700,
                                decoration: TextDecoration.underline,
                                decorationColor: colorScheme.primary700,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _updatePassword() async {
    final logOutFromOthers = await logOutFromOtherDevices(context);
    if (logOutFromOthers == null) {
      return;
    }
    final dialog = mounted
        ? createProgressDialog(
            context,
            context.strings.generatingEncryptionKeys,
          )
        : null;
    await dialog?.show();
    try {
      await UserService.instance.changePassword(
        _passwordController1.text,
        logoutOtherDevices: logOutFromOthers,
      );
      await dialog?.hide();
      if (mounted) {
        showShortToast(context, context.strings.passwordChangedSuccessfully);
        Navigator.of(context).pop();
        if (widget.mode == PasswordEntryMode.reset) {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      }
    } catch (e, s) {
      _logger.severe("Failed to change password", e, s);
      await dialog?.hide();
      if (mounted) {
        // ignore: unawaited_futures
        showGenericErrorDialog(context: context, error: e);
      }
    }
  }

  Future<bool?> logOutFromOtherDevices(BuildContext context) async {
    bool? logOutFromOther;

    await showBaseBottomSheet(
      context,
      headerSpacing: 20,
      title: context.strings.signOutFromOtherDevices,
      isDismissible: false,
      enableDrag: false,
      showCloseButton: true,
      child: Builder(
        builder: (bottomSheetContext) {
          final colorScheme = getEnteColorScheme(bottomSheetContext);
          final textTheme = getEnteTextTheme(bottomSheetContext);
          return Column(
            children: [
              Text(
                context.strings.signOutOtherBody,
                style: textTheme.body.copyWith(color: colorScheme.textMuted),
              ),
              const SizedBox(height: 20),
              ButtonComponent(
                label: context.strings.doNotSignOut,
                onTap: () {
                  logOutFromOther = false;
                  Navigator.of(bottomSheetContext).pop();
                },
                shouldSurfaceExecutionStates: false,
              ),
              const SizedBox(height: 20),
              GestureDetector(
                onTap: () {
                  logOutFromOther = true;
                  Navigator.of(bottomSheetContext).pop();
                },
                child: Text(
                  context.strings.signOutOtherDevices,
                  style: textTheme.bodyBold.copyWith(
                    color: colorScheme.warning400,
                    decoration: TextDecoration.underline,
                    decorationColor: colorScheme.warning400,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );

    return logOutFromOther;
  }

  Future<void> _finishSignup(String password) async {
    if (_isSettingPassword) return;
    _isSettingPassword = true;
    final dialog = createProgressDialog(
      context,
      _retrySignup == null
          ? context.strings.generatingEncryptionKeysTitle
          : context.strings.pleaseWait,
    );
    await dialog.show();
    var signup = _retrySignup;
    try {
      if (signup == null) {
        final registration = widget.registration!;
        signup = await registration.signup.prepare(password: password);
        if (!mounted) return;
        await widget.config.markRecoveryKeyPending(registration.userId.toInt());
      }
      if (!mounted) return;
      final result = await UserService.instance.finishSignup(signup);
      if (!mounted) return;
      await UserService.instance.saveSignup(result);
      await dialog.hide();
      if (!mounted) return;
      RecoveryKeyPage.showForSignup(
        context,
        widget.config,
        result.recoveryKey,
        homePage: widget.homePage,
      );
    } catch (e) {
      _logger.severe(e);
      await dialog.hide();
      if (!mounted) {
        return;
      }
      if (_autoSubmitting) setState(() => _autoSubmitting = false);
      if (e == const AccountsError.alreadyRegistered() ||
          e == const AccountsError.sessionInvalid() ||
          e == const AccountsError.sessionExpired()) {
        await showAlertBottomSheet(
          context,
          title: e == const AccountsError.alreadyRegistered()
              ? context.strings.emailAlreadyRegistered
              : context.strings.sessionExpired,
          message: context.strings.pleaseTryAgain,
          assetPath: 'assets/warning-grey.png',
        );
        if (mounted) Navigator.of(context).pop();
      } else if (signup != null) {
        setState(() => _retrySignup = signup);
      } else if (e == const AccountsError.keyDerivation()) {
        // ignore: unawaited_futures
        showAlertBottomSheet(
          context,
          title: context.strings.insecureDevice,
          message: context
              .strings
              .sorryWeCouldNotGenerateSecureKeysOnThisDevicennplease,
          assetPath: 'assets/warning-grey.png',
        );
      } else {
        // ignore: unawaited_futures
        showGenericErrorDialog(context: context, error: e);
      }
    } finally {
      _isSettingPassword = false;
      if (_retrySignup == null) signup?.dispose();
    }
  }
}
