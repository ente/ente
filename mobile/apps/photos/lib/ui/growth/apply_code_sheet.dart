import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/services/authenticated_session.dart";
import "package:photos/src/rust/third_party/ente_frb_lib/referrals.dart";

Future<bool?> showApplyCodeSheet(BuildContext context) {
  return showBottomSheetComponent<bool>(
    context: context,
    builder: (_) => BottomSheetComponent(
      title: context.strings.applyCodeTitle,
      isKeyboardAware: true,
      content: const _ApplyCodeContent(),
    ),
  );
}

class _ApplyCodeContent extends StatefulWidget {
  const _ApplyCodeContent();

  @override
  State<_ApplyCodeContent> createState() => _ApplyCodeContentState();
}

class _ApplyCodeContentState extends State<_ApplyCodeContent> {
  late TextEditingController _controller;
  late FocusNode _codeFocusNode;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _codeFocusNode = FocusNode();
    _controller.addListener(_onTextChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 30), () {
        if (mounted) {
          _codeFocusNode.requestFocus();
        }
      });
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _codeFocusNode.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    setState(() {
      _errorMessage = null;
    });
  }

  bool get _isValid => _controller.text.trim().length >= 4;

  Future<void> _applyCode() async {
    final code = _controller.text.trim();
    if (code.length < 4) {
      return;
    }

    setState(() => _errorMessage = null);

    try {
      await claimReferralCode(session: authenticatedSession(), code: code);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      Logger("ApplyCodeSheet").severe("Failed to apply code", e);
      if (mounted) {
        final message = switch (e) {
          ReferralCodeError_Invalid() => context.strings.invalidReferralCode,
          ReferralCodeError_AlreadyApplied() =>
            "${context.strings.failedToApplyCode}: CODE_ALREADY_APPLIED",
          ReferralCodeError_NotEligible() =>
            "${context.strings.failedToApplyCode}: ACCOUNT_NOT_ELIGIBLE",
          _ => context.strings.failedToApplyCode,
        };
        setState(() {
          _errorMessage = message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextInputComponent(
          controller: _controller,
          focusNode: _codeFocusNode,
          inputFormatters: [UpperCaseTextFormatter()],
          textCapitalization: TextCapitalization.characters,
          hintText: l10n.enterReferralCode,
          message: _errorMessage ?? l10n.enterCodeDescription,
          messageType: _errorMessage == null
              ? TextInputComponentMessageType.helper
              : TextInputComponentMessageType.error,
          autocorrect: false,
        ),
        const SizedBox(height: Spacing.lg),
        ButtonComponent(
          label: l10n.apply,
          variant: ButtonComponentVariant.primary,
          isDisabled: !_isValid,
          onTap: _applyCode,
        ),
      ],
    );
  }
}
