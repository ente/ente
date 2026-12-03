import "package:ente_accounts/services/user_service.dart";
import "package:ente_configuration/base_configuration.dart";
import "package:ente_sharing/components/gradient_button.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/base_bottom_sheet.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:ente_ui/theme/ente_theme.dart";
import "package:ente_utils/share_utils.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";

Future<void> showVerifyIdentitySheet(
  BuildContext context, {
  required bool self,
  String email = '',
  required BaseConfiguration config,
  String? title,
  Future<PublicKeys?> Function(String)? lookupPublicKey,
}) {
  return showBaseBottomSheet<void>(
    context,
    title: title ?? context.strings.verify,
    headerSpacing: 20,
    child: VerifyIdentitySheet(
      self: self,
      email: email,
      lookupPublicKey: lookupPublicKey,
      config: config,
    ),
  );
}

class VerifyIdentitySheet extends StatefulWidget {
  final String email;
  final Future<PublicKeys?> Function(String)? lookupPublicKey;

  final bool self;
  final BaseConfiguration config;

  VerifyIdentitySheet({
    super.key,
    required this.self,
    this.email = '',
    required this.config,
    this.lookupPublicKey,
  }) {
    if (!self && email.isEmpty) {
      throw ArgumentError("email cannot be empty when self is false");
    }
  }

  @override
  State<VerifyIdentitySheet> createState() => _VerifyIdentitySheetState();
}

class _VerifyIdentitySheetState extends State<VerifyIdentitySheet> {
  late final _verificationIDs = _getVerificationIDs();

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final textStyle = getEnteTextTheme(context);
    final String subTitle = widget.self
        ? context.strings.thisIsYourVerificationId
        : context.strings.thisIsPersonVerificationId(email: widget.email);
    final String bottomText = widget.self
        ? context.strings.someoneSharingAlbumsWithYouShouldSeeTheSameId
        : context.strings.howToViewShareeVerificationID;

    return FutureBuilder<({String id, String classicalID})>(
      future: _verificationIDs,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          final verificationIDs = snapshot.data!;
          if (verificationIDs.id.isEmpty) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  context.strings.emailNoEnteAccount(email: widget.email),
                  style: textStyle.small.copyWith(color: colorScheme.textMuted),
                ),
                const SizedBox(height: 20),
                GradientButton(
                  text: context.strings.sendInvite,
                  onTap: () {
                    shareText(context.strings.shareTextRecommendUsingEnte);
                  },
                ),
              ],
            );
          } else {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  subTitle,
                  style: textStyle.small.copyWith(color: colorScheme.textMuted),
                ),
                const SizedBox(height: 20),
                _verificationIDWidget(context, verificationIDs.id),
                const SizedBox(height: 20),
                if (verificationIDs.classicalID != verificationIDs.id) ...[
                  Text(
                    context.strings.onOlderApps,
                    style: textStyle.mini.copyWith(
                      color: colorScheme.textMuted,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    verificationIDs.classicalID,
                    style: textStyle.mini.copyWith(
                      color: colorScheme.textMuted,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                Text(
                  bottomText,
                  style: textStyle.small.copyWith(color: colorScheme.textMuted),
                ),
              ],
            );
          }
        } else if (snapshot.hasError) {
          Logger(
            "VerificationID",
          ).severe("failed to end userID", snapshot.error);
          return Text(
            context.strings.somethingWentWrong,
            style: textStyle.bodyMuted,
          );
        } else {
          return const SizedBox(height: 200, child: EnteLoadingWidget());
        }
      },
    );
  }

  Future<({String id, String classicalID})> _getVerificationIDs() async {
    final config = widget.config;
    if (widget.self) {
      return (
        id: config.ownVerificationId(),
        classicalID: config.verificationId(
          config.getKeyAttributes()!.publicKey,
        ),
      );
    }
    final lookup = widget.lookupPublicKey ?? UserService.instance.getPublicKey;
    final keys = await lookup(widget.email);
    if (keys == null) return (id: "", classicalID: "");
    return (
      id: config.verificationId(keys.publicKey, pqPublicKey: keys.pqPublicKey),
      classicalID: config.verificationId(keys.publicKey),
    );
  }

  Widget _verificationIDWidget(BuildContext context, String verificationID) {
    final colorScheme = getEnteColorScheme(context);
    final textTheme = getEnteTextTheme(context);
    return GestureDetector(
      onTap: () async {
        if (verificationID.isEmpty) {
          return;
        }
        final shareMessage = widget.self
            ? context.strings.shareMyVerificationID(
                verificationID: verificationID,
              )
            : context.strings.shareTextConfirmOthersVerificationID(
                verificationID: verificationID,
              );
        await Clipboard.setData(ClipboardData(text: verificationID));
        // ignore: unawaited_futures
        shareText(shareMessage);
      },
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: colorScheme.primary700,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
        width: double.infinity,
        child: Text(
          verificationID,
          style: textTheme.body.copyWith(
            color: Colors.white,
            fontFamily: 'monospace',
            letterSpacing: 0.5,
            height: 1.5,
          ),
          textAlign: TextAlign.justify,
        ),
      ),
    );
  }
}
