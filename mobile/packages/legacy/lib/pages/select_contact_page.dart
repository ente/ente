import "package:email_validator/email_validator.dart";
import "package:ente_accounts/services/user_service.dart";
import "package:ente_configuration/base_configuration.dart";
import "package:ente_contacts/contacts.dart";
import "package:ente_legacy/components/gradient_button.dart";
import "package:ente_legacy/components/recovery_date_selector.dart";
import "package:ente_legacy/legacy_api.dart";
import "package:ente_legacy/models/emergency_models.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_sharing/components/invite_dialog.dart";
import "package:ente_sharing/extensions/user_extension.dart";
import "package:ente_sharing/models/user.dart";
import "package:ente_sharing/user_avatar_widget.dart";
import "package:ente_sharing/verify_identity_dialog.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/alert_bottom_sheet.dart";
import "package:ente_ui/components/base_bottom_sheet.dart";
import "package:ente_ui/components/captioned_text_widget_v2.dart";
import "package:ente_ui/components/divider_widget.dart";
import "package:ente_ui/components/menu_item_widget_v2.dart";
import "package:ente_ui/theme/colors.dart";
import "package:ente_ui/theme/ente_theme.dart";
import "package:ente_ui/theme/text_style.dart";
import "package:ente_ui/utils/dialog_util.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";

Future<bool?> showAddContactSheet(
  BuildContext context, {
  required LegacyInfo emergencyInfo,
  required BaseConfiguration config,
  required LegacyApi legacy,
}) {
  return showBaseBottomSheet<bool>(
    context,
    title: context.strings.addTrustedContact,
    headerSpacing: 20,
    isKeyboardAware: true,
    child: AddContactSheet(
      emergencyInfo: emergencyInfo,
      config: config,
      legacy: legacy,
    ),
  );
}

class AddContactSheet extends StatefulWidget {
  final LegacyInfo emergencyInfo;
  final BaseConfiguration config;
  final LegacyApi legacy;

  const AddContactSheet({
    required this.emergencyInfo,
    required this.config,
    required this.legacy,
    super.key,
  });

  @override
  State<AddContactSheet> createState() => _AddContactSheetState();
}

class _AddContactSheetState extends State<AddContactSheet> {
  String selectedEmail = "";
  String _email = "";
  bool _emailIsValid = false;
  final _recipientKeys = <String, PublicKeys>{};
  int _selectedRecoveryDays = 14;
  late final Logger _logger = Logger("AddContactSheet");

  final textFieldFocusNode = FocusNode();
  final _textController = TextEditingController();
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _textController.dispose();
    textFieldFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ContactsDisplayService.instance.changes,
      builder: (context, _, _) {
        final colorScheme = getEnteColorScheme(context);
        final textTheme = getEnteTextTheme(context);
        final List<UserSuggestion> suggestedUsers = _getSuggestedUser();
        final bool canAdd = selectedEmail.isNotEmpty || _emailIsValid;

        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildEmailInputRow(colorScheme),
              if (suggestedUsers.isNotEmpty) ...[
                const SizedBox(height: 20),
                _buildExistingContactsSection(
                  suggestedUsers,
                  colorScheme,
                  textTheme,
                ),
              ],
              const SizedBox(height: 20),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.strings.chooseARecoveryTime,
                    style: textTheme.bodyMuted,
                  ),
                  const SizedBox(height: 12),
                  RecoveryDateSelector(
                    selectedDays: _selectedRecoveryDays,
                    onDaysChanged: (days) {
                      setState(() {
                        _selectedRecoveryDays = days;
                      });
                    },
                  ),
                ],
              ),
              const SizedBox(height: 20),
              GradientButton(
                text: context.strings.addTrustedContact,
                onTap: canAdd ? _onAddContactTap : null,
              ),
              const SizedBox(height: 12),
              Center(
                child: GestureDetector(
                  onTap: _onVerifyTap,
                  child: Text(
                    context.strings.verifyIDLabel,
                    style: textTheme.bodyBold.copyWith(
                      color: canAdd
                          ? getEnteColorScheme(context).primary700
                          : getEnteColorScheme(context).textMuted,
                      decoration: TextDecoration.underline,
                      decorationColor: canAdd
                          ? getEnteColorScheme(context).primary700
                          : getEnteColorScheme(context).textMuted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEmailInputRow(EnteColorScheme colorScheme) {
    return TextFormField(
      controller: _textController,
      focusNode: textFieldFocusNode,
      decoration: InputDecoration(
        fillColor: colorScheme.fillFaint,
        filled: true,
        hintText: context.strings.enterEmail,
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
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colorScheme.strokeMuted),
        ),
      ),
      onChanged: (value) {
        if (selectedEmail != "") {
          selectedEmail = "";
        }
        _email = value.trim();
        _emailIsValid = EmailValidator.validate(_email);
        setState(() {});
      },
      autocorrect: false,
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.done,
    );
  }

  Widget _buildExistingContactsSection(
    List<UserSuggestion> suggestedUsers,
    EnteColorScheme colorScheme,
    EnteTextTheme textTheme,
  ) {
    const double maxVisibleHeight = 121.0;
    final showScrollbar = suggestedUsers.length > 2;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.strings.chooseFromAnExistingContact,
          style: textTheme.bodyMuted,
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Container(
                constraints: const BoxConstraints(maxHeight: maxVisibleHeight),
                child: ListView.separated(
                  controller: _scrollController,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: suggestedUsers.length,
                  separatorBuilder: (context, index) => DividerWidget(
                    dividerType: DividerType.menu,
                    bgColor: colorScheme.fillFaint,
                  ),
                  itemBuilder: (context, index) {
                    final user = suggestedUsers[index];
                    final isFirst = index == 0;
                    final isLast = index == suggestedUsers.length - 1;
                    return MenuItemWidgetV2(
                      captionedTextWidget: CaptionedTextWidgetV2(
                        title: user.resolvedDisplayName,
                        textStyle: textTheme.small.copyWith(
                          color: colorScheme.textMuted,
                        ),
                      ),
                      leadingIconSize: 24.0,
                      leadingIconWidget: UserAvatarWidget.suggestion(
                        user,
                        type: AvatarType.mini,
                        config: widget.config,
                      ),
                      menuItemColor: colorScheme.fillFaint,
                      pressedColor: colorScheme.fillFaintPressed,
                      trailingIcon: (selectedEmail == user.email)
                          ? Icons.check
                          : null,
                      trailingIconColor: colorScheme.primary500,
                      surfaceExecutionStates: false,
                      onTap: () async {
                        textFieldFocusNode.unfocus();
                        if (selectedEmail == user.email) {
                          selectedEmail = "";
                        } else {
                          selectedEmail = user.email;
                        }
                        setState(() {});
                      },
                      isTopBorderRadiusRemoved: !isFirst,
                      isBottomBorderRadiusRemoved: !isLast,
                      isFirstItem: isFirst,
                      isLastItem: isLast,
                      singleBorderRadius: 20,
                      multipleBorderRadius: 20,
                    );
                  },
                ),
              ),
            ),
            if (showScrollbar) ...[
              const SizedBox(width: 4),
              _buildCustomScrollbar(
                suggestedUsers.length,
                maxVisibleHeight,
                colorScheme,
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildCustomScrollbar(
    int itemCount,
    double containerHeight,
    EnteColorScheme colorScheme,
  ) {
    const visibleItems = 2;
    final thumbHeightRatio = visibleItems / itemCount;
    final thumbHeight = containerHeight * thumbHeightRatio;

    return AnimatedBuilder(
      animation: _scrollController,
      builder: (context, child) {
        double thumbPosition = 0;
        if (_scrollController.hasClients) {
          final maxExtent = _scrollController.position.hasContentDimensions
              ? _scrollController.position.maxScrollExtent
              : 0.0;
          if (maxExtent > 0) {
            final scrollFraction = _scrollController.offset / maxExtent;
            thumbPosition = scrollFraction * (containerHeight - thumbHeight);
          }
        }

        return SizedBox(
          height: containerHeight,
          width: 5,
          child: Stack(
            children: [
              Container(
                width: 5,
                height: containerHeight,
                decoration: BoxDecoration(
                  color: colorScheme.strokeFaint,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              Positioned(
                top: thumbPosition,
                child: Container(
                  width: 5,
                  height: thumbHeight,
                  decoration: BoxDecoration(
                    color: colorScheme.strokeMuted,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<PublicKeys?> _recipientKey(String email) async {
    final address = email.trim().toLowerCase();
    final existing = _recipientKeys[address];
    if (existing != null) return existing;
    final key = await UserService.instance.getPublicKey(address);
    if (key == null) return null;
    return _recipientKeys.putIfAbsent(address, () => key);
  }

  Future<bool> _addContact(String email, int recoveryNoticeInDays) async {
    if (!isValidEmail(email)) {
      if (mounted) {
        await showAlertBottomSheet(
          context,
          title: context.strings.letsTryThatAgain,
          message: context.strings.enterValidEmailDetailed,
          assetPath: "assets/warning-blue.png",
        );
      }
      return false;
    }
    if (email.trim().toLowerCase() == widget.config.getEmail()) {
      if (mounted) {
        await showAlertBottomSheet(
          context,
          title: context.strings.oops,
          message: context.strings.youCannotAddYourselfAsLegacyContact,
          assetPath: "assets/warning-blue.png",
        );
      }
      return false;
    }

    final dialog = mounted
        ? createProgressDialog(context, context.strings.pleaseWait)
        : null;
    await dialog?.show();

    try {
      final key = await _recipientKey(email);
      if (key == null) {
        throw const LegacyError.contactNotOnEnte(
          message: "Contact not on Ente",
        );
      }
      await widget.legacy.addContact(
        email: email,
        publicKey: key.publicKey,
        pqPublicKey: key.pqPublicKey,
        recoveryNoticeInDays: recoveryNoticeInDays,
      );
      await dialog?.hide();
      return true;
    } on LegacyError_ContactNotOnEnte {
      await dialog?.hide();
      if (mounted) {
        await showInviteSheet(context, email: email);
      }
      return false;
    } catch (e) {
      await dialog?.hide();
      rethrow;
    }
  }

  Future<void> _onAddContactTap() async {
    final emailToAdd = selectedEmail.isNotEmpty ? selectedEmail : _email;
    final confirmed = await _showAddContactConfirmationSheet(
      emailToAdd,
      _selectedRecoveryDays,
    );
    if (confirmed == true) {
      try {
        final success = await _addContact(emailToAdd, _selectedRecoveryDays);
        if (success && mounted) {
          Navigator.of(context).pop(true);
        }
      } catch (e) {
        _logger.severe("Failed to add contact", e);
        if (mounted) {
          await showAlertBottomSheet(
            context,
            title: context.strings.error,
            message: context.strings.somethingWentWrong,
            assetPath: "assets/warning-blue.png",
          );
        }
      }
    }
  }

  Future<bool?> _showAddContactConfirmationSheet(
    String email,
    int recoveryDays,
  ) {
    final colorScheme = getEnteColorScheme(context);

    return showAlertBottomSheet<bool>(
      context,
      title: context.strings.warning,
      message: context.strings.confirmAddingTrustedContact(
        email: email,
        numOfDays: recoveryDays,
      ),
      assetPath: "assets/warning-blue.png",
      buttons: [
        GradientButton(
          onTap: () => Navigator.of(context).pop(true),
          text: context.strings.proceed,
          backgroundColor: colorScheme.warning400,
        ),
      ],
    );
  }

  Future<void> _onVerifyTap() async {
    if (selectedEmail.isEmpty && !_emailIsValid) {
      await showAlertBottomSheet(
        context,
        title: context.strings.invalidEmailAddress,
        message: context.strings.enterValidEmailDetailed,
        assetPath: "assets/warning-blue.png",
      );
      return;
    }
    final emailToAdd = selectedEmail.isNotEmpty ? selectedEmail : _email;
    await showVerifyIdentitySheet(
      context,
      self: false,
      email: emailToAdd,
      lookupPublicKey: _recipientKey,
      config: widget.config,
    );
  }

  List<UserSuggestion> _getSuggestedUser() {
    final suggestedUsers = <UserSuggestion>[];
    final existingEmails = <String>{widget.config.getEmail() ?? ""};

    void add(String email, {int? userID}) {
      if (email.isNotEmpty && existingEmails.add(email)) {
        suggestedUsers.add(UserSuggestion(email, userID: userID));
      }
    }

    for (final contact in widget.emergencyInfo.othersEmergencyContact) {
      add(contact.user.email, userID: contact.user.id);
    }

    final familyMembers =
        UserService.instance.getCachedUserDetails()?.familyData?.members ?? [];
    for (final member in familyMembers) {
      add(member.email, userID: member.userID);
    }

    if (_textController.text.trim().isNotEmpty) {
      suggestedUsers.removeWhere(
        (element) => !element.matchesResolvedNameOrEmail(_textController.text),
      );
    }
    suggestedUsers.sort(
      (a, b) => compareNames(a.resolvedDisplayName, b.resolvedDisplayName),
    );

    return suggestedUsers;
  }
}
