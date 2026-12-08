import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/material.dart";
import "package:photos/models/user_details.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/services/authenticated_session.dart";
import "package:photos/src/rust/third_party/ente_frb_lib/referrals.dart";
import "package:photos/ui/common/web_page.dart";
import "package:photos/ui/growth/apply_code_sheet.dart";
import "package:photos/ui/growth/code_success_screen.dart";
import "package:photos/ui/growth/referral_code_widget.dart";
import "package:photos/ui/growth/storage_details_screen.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/share_util.dart";
import "package:tuple/tuple.dart";

Future<void> openReferralScreen(
  BuildContext context, {
  bool showLoadingDialog = false,
}) async {
  final dialog = showLoadingDialog
      ? createProgressDialog(
          context,
          context.strings.pleaseWait,
          isDismissible: true,
        )
      : null;
  if (dialog != null) await dialog.show();

  late final Tuple2<ReferralView, UserDetails> data;
  try {
    data = await _fetchReferralData();
  } catch (error) {
    if (dialog != null && !await dialog.hide()) return;
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    await showGenericErrorDialog(context: context, error: error);
    return;
  }
  if (dialog != null && !await dialog.hide()) return;
  if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
  await routeToPage(context, _ReferralScreen(initialData: data));
}

Future<Tuple2<ReferralView, UserDetails>> _fetchReferralData() async {
  UserDetails? cachedUserDetails = UserService.instance.getCachedUserDetails();
  cachedUserDetails ??= await UserService.instance.getUserDetailsV2(
    memoryCount: false,
  );
  final referralView = await getReferralView(session: authenticatedSession());
  return Tuple2(referralView, cachedUserDetails);
}

class _ReferralScreen extends StatefulWidget {
  const _ReferralScreen({required this.initialData});

  final Tuple2<ReferralView, UserDetails> initialData;

  @override
  State<_ReferralScreen> createState() => _ReferralScreenState();
}

class _ReferralScreenState extends State<_ReferralScreen> {
  late Future<Tuple2<ReferralView, UserDetails>> _dataFuture;
  Tuple2<ReferralView, UserDetails>? _initialData;

  @override
  void initState() {
    super.initState();
    _initialData = widget.initialData;
    _dataFuture = Future.value(widget.initialData);
  }

  Future<Tuple2<ReferralView, UserDetails>> _refresh() {
    setState(() {
      _initialData = null;
      _dataFuture = _fetchReferralData();
    });
    return _dataFuture;
  }

  Future<void> _applyCode() async {
    final applied = await showApplyCodeSheet(context);
    if (applied != true || !mounted) return;
    final Tuple2<ReferralView, UserDetails> data;
    try {
      data = await _refresh();
    } catch (_) {
      if (!mounted) return;
      await showChoiceDialog(
        context,
        title: context.strings.codeAppliedPageTitle,
        body: context.strings.failedToFetchReferralDetails,
        firstButtonLabel: context.strings.retry,
        firstButtonOnTap: _refresh,
        secondButtonLabel: context.strings.close,
      );
      return;
    }
    if (!mounted) return;
    await routeToPage(
      context,
      CodeSuccessScreen(data.item1, data.item2.referralStorageCap),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    return FutureBuilder<Tuple2<ReferralView, UserDetails>>(
      future: _dataFuture,
      initialData: _initialData,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return SettingsPageScaffold(
            title: l10n.earnFreeStorage,
            subtitle: l10n.shareCodeEarnStorage,
            children: [
              ReferralWidget(
                referralView: snapshot.data!.item1,
                userDetails: snapshot.data!.item2,
                notifyParent: _refresh,
                applyCode: _applyCode,
              ),
            ],
          );
        } else if (snapshot.hasError) {
          return Scaffold(
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 24),
                    GestureDetector(
                      onTap: () => Navigator.of(context).pop(),
                      child: Icon(
                        Icons.arrow_back,
                        color: context.componentColors.iconColor,
                        size: 24,
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: Text(
                          l10n.failedToFetchReferralDetails,
                          style: TextStyles.body.copyWith(
                            color: context.componentColors.textLight,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return const Scaffold(
          body: SafeArea(child: Center(child: EnteLoadingWidget())),
        );
      },
    );
  }
}

class ReferralWidget extends StatelessWidget {
  final ReferralView referralView;
  final UserDetails userDetails;
  final VoidCallback notifyParent;
  final Future<void> Function() applyCode;

  const ReferralWidget({
    required this.referralView,
    required this.userDetails,
    required this.notifyParent,
    required this.applyCode,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final l10n = context.strings;
    final bool isReferralEnabled = referralView.isEnabled;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isReferralEnabled) ...[
          const SizedBox(height: Spacing.xxl),
          ReferralCodeWidget(
            code: referralView.code,
            familyAdminEmail: referralView.isFamilyMember
                ? userDetails.familyData?.members
                          ?.where((m) => m.isAdmin)
                          .firstOrNull
                          ?.email ??
                      ""
                : null,
            onCodeChanged: notifyParent,
          ),
          const SizedBox(height: Spacing.md),
          _buildInstructions(context),
          const SizedBox(height: Spacing.md),
          ButtonComponent(
            label: l10n.share,
            density: ButtonComponentDensity.compact,
            shouldSurfaceExecutionStates: false,
            onTap: () {
              shareText(
                l10n.shareTextReferralInvite(referralCode: referralView.code),
              );
            },
          ),
          const SizedBox(height: 40),
        ] else ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 48),
            child: Center(
              child: Column(
                children: [
                  Icon(Icons.error_outline, color: colors.textLight),
                  const SizedBox(height: Spacing.md),
                  Text(
                    l10n.referralsAreCurrentlyPaused,
                    style: TextStyles.body.copyWith(color: colors.textLight),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (referralView.enableApplyCode) ...[
          MenuComponent(
            title: l10n.applyCodeTitle,
            trailing: _chevron(colors),
            onTap: applyCode,
          ),
          const SizedBox(height: Spacing.sm),
        ],
        MenuComponent(
          title: l10n.details,
          trailing: _chevron(colors),
          onTap: () async {
            await routeToPage(
              context,
              StorageDetailsScreen(
                referralView,
                userDetails.referralStorageCap,
              ),
            );
          },
        ),
        const SizedBox(height: Spacing.sm),
        MenuComponent(
          title: l10n.faqs,
          trailing: _chevron(colors),
          onTap: () async {
            await routeToPage(
              context,
              WebPage(
                l10n.faqs,
                "https://ente.com/help/photos/features/account/referral-program/",
              ),
            );
          },
        ),
        const SizedBox(height: Spacing.xxl),
      ],
    );
  }

  Widget _chevron(ColorTokens colors) => Icon(
    Icons.chevron_right_outlined,
    color: colors.textLight,
    size: IconSizes.medium,
  );

  Widget _buildInstructions(BuildContext context) {
    final colors = context.componentColors;
    final storageInGB = referralView.storageInGb;
    final mutedStyle = TextStyles.mini.copyWith(
      color: colors.textLight,
      height: 2,
    );

    final highlightTokens = [
      "$storageInGB GB free",
      "${storageInGB}GB free",
      "$storageInGB GB",
      "${storageInGB}GB",
    ];

    Widget step(String text) => Text.rich(
      TextSpan(
        style: mutedStyle,
        children: _buildHighlightedSpans(
          text,
          mutedStyle,
          colors.textBase,
          highlightTokens,
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.strings.referralStep1, style: mutedStyle),
        step(context.strings.referralStep2(storageInGB: storageInGB)),
        step(context.strings.referralStep3(storageInGB: storageInGB)),
      ],
    );
  }

  List<TextSpan> _buildHighlightedSpans(
    String text,
    TextStyle baseStyle,
    Color highlightColor,
    List<String> tokens,
  ) {
    if (!tokens.any(text.contains)) {
      return [TextSpan(text: text)];
    }

    final highlightStyle = baseStyle.copyWith(
      color: highlightColor,
      fontWeight: FontWeight.w600,
    );
    final spans = <TextSpan>[];
    var index = 0;

    while (index < text.length) {
      int? nextIndex;
      String? nextToken;
      for (final token in tokens) {
        final tokenIndex = text.indexOf(token, index);
        if (tokenIndex == -1) {
          continue;
        }
        if (nextIndex == null || tokenIndex < nextIndex) {
          nextIndex = tokenIndex;
          nextToken = token;
        }
      }

      if (nextIndex == null || nextToken == null) {
        break;
      }

      if (nextIndex > index) {
        spans.add(TextSpan(text: text.substring(index, nextIndex)));
      }

      spans.add(TextSpan(text: nextToken, style: highlightStyle));

      index = nextIndex + nextToken.length;
    }

    if (index < text.length) {
      spans.add(TextSpan(text: text.substring(index)));
    }

    return spans;
  }
}
