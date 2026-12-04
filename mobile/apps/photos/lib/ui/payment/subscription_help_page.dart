import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/ui/common/web_page.dart';
import 'package:photos/utils/email_util.dart';

class SubscriptionHelpPage extends StatefulWidget {
  const SubscriptionHelpPage({super.key});

  @override
  State<SubscriptionHelpPage> createState() => _SubscriptionHelpPageState();
}

class _SubscriptionHelpPageState extends State<SubscriptionHelpPage> {
  static const _faqUrl = 'https://ente.com/help/photos/faq/';
  static const _plansFaqUrl = '${_faqUrl}storage-and-plans';
  static final _whitespace = RegExp(r'\s+');

  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final colors = context.componentColors;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final backButtonHeight = theme.platform == TargetPlatform.iOS
        ? 44.0
        : kMinInteractiveDimension;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final searchTerms = _query.trim().toLowerCase().split(_whitespace);
    final topics =
        [
          (
            title: l10n.subscriptionHelpChangePlan,
            description: l10n.subscriptionHelpChangePlanDescription,
            icon: HugeIcons.strokeRoundedCalendar02,
            url: '$_faqUrl#managing-your-subscription',
            searchText: l10n.cancelSubscription,
          ),
          (
            title: l10n.subscriptionHelpSwitchFromAppStore,
            description: l10n.subscriptionHelpSwitchFromAppStoreDescription,
            icon: HugeIcons.strokeRoundedArrowLeftRight,
            url: '$_plansFaqUrl#update-payment',
            searchText: '',
          ),
          (
            title: l10n.subscriptionHelpPaymentsAndRefunds,
            description: l10n.subscriptionHelpPaymentsAndRefundsDescription,
            icon: HugeIcons.strokeRoundedCreditCard,
            url: '$_plansFaqUrl#update-payment',
            searchText: '',
          ),
          (
            title: l10n.subscriptionHelpPlanExpiry,
            description: l10n.subscriptionHelpPlanExpiryDescription,
            icon: HugeIcons.strokeRoundedClock01,
            url: '$_plansFaqUrl#subscription-expires',
            searchText: l10n.yourSubscriptionHasExpired,
          ),
          (
            title: l10n.subscriptionHelpStudentDiscount,
            description: l10n.subscriptionHelpStudentDiscountDescription,
            icon: HugeIcons.strokeRoundedMortarboard02,
            url: '$_plansFaqUrl#student-discount',
            searchText: '',
          ),
        ].where((topic) {
          final text =
              '${topic.title} ${topic.description} '
                      '${topic.searchText} ${l10n.subscription}'
                  .toLowerCase();
          return searchTerms.every(text.contains);
        }).toList();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarIconBrightness: isDark
                ? Brightness.light
                : Brightness.dark,
          ),
      child: Scaffold(
        backgroundColor: colors.backgroundBase,
        body: SafeArea(
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.only(bottom: Spacing.xxl),
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 2),
                  child: SizedBox(
                    height: backButtonHeight,
                    child: IconButtonComponent(
                      size: kMinInteractiveDimension,
                      variant: IconButtonComponentVariant.unfilled,
                      shouldSurfaceExecutionStates: false,
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).backButtonTooltip,
                      onTap: () async {
                        await Navigator.maybePop(context);
                      },
                      icon: Transform.translate(
                        offset: Offset(0, (52 - backButtonHeight) / 2),
                        child: Transform.flip(
                          flipX: isRtl,
                          child: HugeIcon(
                            icon: HugeIcons.strokeRoundedArrowLeft02,
                            size: IconSizes.medium,
                            color: colors.textBase,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        l10n.subscriptionHelp,
                        style: TextStyles.display2.copyWith(
                          color: colors.textBase,
                        ),
                      ),
                    ),
                    const SizedBox(height: Spacing.xs),
                    Text(
                      l10n.subscriptionHelpDescription,
                      style: TextStyles.mini.copyWith(color: colors.textLight),
                    ),
                    const SizedBox(height: Spacing.lg),
                    TextInputComponent(
                      hintText: l10n.search,
                      textInputAction: TextInputAction.search,
                      isClearable: true,
                      shouldUnfocusOnClearOrSubmit: true,
                      onChanged: (value) {
                        if (value != _query) setState(() => _query = value);
                      },
                      prefix: SizedBox(
                        width: 33,
                        child: Center(
                          child: HugeIcon(
                            icon: HugeIcons.strokeRoundedSearch01,
                            size: IconSizes.small,
                            color: colors.textLight,
                            strokeWidth: 2,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: Spacing.xxl),
                    if (topics.isEmpty) ...[
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          l10n.noResultsFound,
                          textAlign: TextAlign.center,
                          style: TextStyles.body.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                      ),
                      ButtonComponent(
                        label: l10n.viewAllHelpTopics,
                        wrapLabel: true,
                        variant: ButtonComponentVariant.secondary,
                        shouldSurfaceExecutionStates: false,
                        onTap: () =>
                            _openHelpTopic(l10n.storageAndPlans, _plansFaqUrl),
                      ),
                      const SizedBox(height: Spacing.xxl),
                    ] else ...[
                      for (final (index, topic) in topics.indexed) ...[
                        if (index > 0) const SizedBox(height: Spacing.sm),
                        Semantics(
                          key: ValueKey(topic.icon),
                          button: true,
                          child: MenuComponent(
                            title: topic.title,
                            subtitle: topic.description,
                            wrapText: true,
                            leading: HugeIcon(
                              icon: topic.icon,
                              size: IconSizes.small,
                              color: colors.textLighter,
                              strokeWidth: 2,
                            ),
                            trailing: SizedBox(
                              width: 46,
                              child: Center(
                                child: Transform.flip(
                                  flipX: isRtl,
                                  child: HugeIcon(
                                    icon: HugeIcons.strokeRoundedArrowRight01,
                                    size: IconSizes.medium,
                                    color: colors.textBase,
                                  ),
                                ),
                              ),
                            ),
                            onTap: () => _openHelpTopic(topic.title, topic.url),
                          ),
                        ),
                      ],
                      const SizedBox(height: Spacing.xxl),
                    ],
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.fillLight,
                        borderRadius: Radii.buttonBorder,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(Spacing.xxl),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                l10n.subscriptionHelpContactTitle,
                                style: TextStyles.h2.copyWith(
                                  color: colors.textBase,
                                ),
                              ),
                            ),
                            const SizedBox(height: Spacing.sm),
                            Text(
                              l10n.subscriptionHelpContactDescription,
                              style: TextStyles.body.copyWith(
                                color: colors.textLight,
                              ),
                            ),
                            const SizedBox(height: Spacing.xl),
                            ButtonComponent(
                              label: l10n.contactSupport,
                              labelStyle: TextStyles.body,
                              wrapLabel: true,
                              variant: MediaQuery.highContrastOf(context)
                                  ? ButtonComponentVariant.neutral
                                  : ButtonComponentVariant.primary,
                              shouldSurfaceExecutionStates: false,
                              onTap: () =>
                                  openEmailComposer(context, to: supportEmail),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openHelpTopic(String title, String url) async {
    FocusScope.of(context).unfocus();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WebPage(title, url, canOpenInBrowser: true),
      ),
    );
  }
}
