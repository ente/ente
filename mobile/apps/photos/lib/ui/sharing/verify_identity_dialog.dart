import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";
import "package:photos/core/configuration.dart";
import "package:photos/gateways/users/users_gateway.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/services/authenticated_session.dart";
import "package:photos/src/rust/third_party/ente_frb_lib/recovery.dart"
    as recovery;
import 'package:photos/ui/components/buttons/button_widget.dart';
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/utils/share_util.dart";

Future<void> showVerifyIdentitySheet(
  BuildContext context, {
  required bool self,
  String email = '',
  String? title,
  Future<PublicKeys?> Function(String)? lookupPublicKey,
}) {
  return showBottomSheetComponent<void>(
    context: context,
    builder: (sheetContext) => BottomSheetComponent(
      title: title ?? sheetContext.strings.verify,
      content: _VerifyIdentitySheetContent(
        self: self,
        email: email,
        lookupPublicKey: lookupPublicKey,
      ),
    ),
  );
}

class _VerifyIdentitySheetContent extends StatefulWidget {
  final String email;
  final Future<PublicKeys?> Function(String)? lookupPublicKey;

  final bool self;

  _VerifyIdentitySheetContent({
    required this.self,
    this.email = '',
    this.lookupPublicKey,
  }) {
    if (!self && email.isEmpty) {
      throw ArgumentError("email cannot be empty when self is false");
    }
  }

  @override
  State<_VerifyIdentitySheetContent> createState() =>
      _VerifyIdentitySheetContentState();
}

class _VerifyIdentitySheetContentState
    extends State<_VerifyIdentitySheetContent> {
  late final _verificationIDs = _getVerificationIDs();

  @override
  Widget build(BuildContext context) {
    final String subTitle = widget.self
        ? context.strings.thisIsYourVerificationId
        : context.strings.thisIsPersonVerificationId(email: widget.email);
    final String bottomText = widget.self
        ? context.strings.someoneSharingAlbumsWithYouShouldSeeTheSameId
        : context.strings.howToViewShareeVerificationID;

    final colors = context.componentColors;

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
                  context.strings.emailNoEnteAccountPhotos(email: widget.email),
                  style: TextStyles.body.copyWith(color: colors.textLight),
                ),
                const SizedBox(height: 20),
                ButtonWidget(
                  buttonType: ButtonType.neutral,
                  icon: Icons.adaptive.share,
                  labelText: context.strings.sendInvite,
                  onTap: () async {
                    await shareText(
                      context.strings.shareTextRecommendUsingEnteForPhotos,
                    );
                  },
                ),
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                subTitle,
                style: TextStyles.body.copyWith(color: colors.textLight),
              ),
              const SizedBox(height: 20),
              _verificationIDSheetWidget(context, verificationIDs.id),
              const SizedBox(height: 20),
              if (verificationIDs.classicalID != verificationIDs.id) ...[
                Text(
                  context.strings.onOlderApps,
                  style: TextStyles.mini.copyWith(color: colors.textLight),
                ),
                const SizedBox(height: 4),
                Text(
                  verificationIDs.classicalID,
                  style: TextStyles.mini.copyWith(
                    color: colors.textLight,
                    fontFamily: 'monospace',
                  ),
                ),
                const SizedBox(height: 20),
              ],
              Text(
                bottomText,
                style: TextStyles.body.copyWith(color: colors.textLight),
              ),
            ],
          );
        } else if (snapshot.hasError) {
          Logger(
            "VerificationID",
          ).severe("failed to end userID", snapshot.error);
          return Text(
            context.strings.somethingWentWrong,
            style: TextStyles.large.copyWith(color: colors.textLight),
          );
        }
        return const SizedBox(height: 200, child: EnteLoadingWidget());
      },
    );
  }

  Future<({String id, String classicalID})> _getVerificationIDs() async {
    if (widget.self) {
      return (
        id: recovery.ownVerificationId(session: authenticatedSession()),
        classicalID: recovery.verificationId(
          publicKey: Configuration.instance.getKeyAttributes()!.publicKey,
        ),
      );
    }
    final lookup = widget.lookupPublicKey ?? UserService.instance.getPublicKey;
    final keys = await lookup(widget.email);
    if (keys == null) return (id: "", classicalID: "");
    return (
      id: recovery.verificationId(
        publicKey: keys.publicKey,
        pqPublicKey: keys.pqPublicKey,
      ),
      classicalID: recovery.verificationId(publicKey: keys.publicKey),
    );
  }

  Widget _verificationIDSheetWidget(
    BuildContext context,
    String verificationID,
  ) {
    final colors = context.componentColors;

    return GestureDetector(
      onTap: () => _shareVerificationID(context, verificationID),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: colors.primary,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
        width: double.infinity,
        child: Text(
          verificationID,
          style: TextStyles.large.copyWith(
            color: colors.textReverse,
            fontFamily: 'monospace',
            letterSpacing: 0.5,
            height: 1.5,
          ),
          textAlign: TextAlign.justify,
        ),
      ),
    );
  }

  Future<void> _shareVerificationID(
    BuildContext context,
    String verificationID,
  ) async {
    if (verificationID.isEmpty) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: verificationID));
    if (!context.mounted) return;
    await shareText(
      widget.self
          ? context.strings.shareMyVerificationID(
              verificationID: verificationID,
            )
          : context.strings.shareTextConfirmOthersVerificationID(
              verificationID: verificationID,
            ),
    );
  }
}
