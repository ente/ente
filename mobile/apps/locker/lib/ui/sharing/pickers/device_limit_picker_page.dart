import "package:ente_accounts/services/user_service.dart";
import 'package:ente_components/ente_components.dart';
import "package:ente_components/hugeicons.dart";
import "package:ente_sharing/errors.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/utils/toast_util.dart";
import "package:locker/core/constants.dart";
import "package:locker/services/collections/collections_api_client.dart";
import "package:locker/services/collections/models/collection.dart";
import "package:locker/utils/bottom_sheet_illustration.dart";
import "package:locker/utils/error_sheet.dart";
import 'package:material_ui/material_ui.dart';
import "package:url_launcher/url_launcher.dart";

class DeviceLimitPickerPage extends StatefulWidget {
  final Collection collection;
  const DeviceLimitPickerPage(this.collection, {super.key});

  @override
  State<DeviceLimitPickerPage> createState() => _DeviceLimitPickerPageState();
}

class _DeviceLimitPickerPageState extends State<DeviceLimitPickerPage> {
  late final _initialLimit = widget.collection.publicURLs.first.deviceLimit;
  late int _currentLimit = _initialLimit;

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final colors = context.componentColors;
    final plan = l10n.linkDeviceLimitUpgradePlan;
    final upgradeParts = l10n.linkDeviceLimitUpgrade(plan: plan).split(plan);
    final userDetails = UserService.instance.getCachedUserDetails();
    final isFree =
        userDetails != null &&
        userDetails.subscription.isFreePlan() &&
        !userDetails.hasPaidSubscription();
    return Scaffold(
      backgroundColor: colors.backgroundBase,
      body: AppBarComponent(
        title: l10n.linkDeviceLimit,
        subtitle: isFree ? l10n.linkDeviceLimitFreePlan : null,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              Spacing.lg,
              Spacing.xl,
              Spacing.lg,
              Spacing.xl,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                children: [
                  MenuGroupComponent(
                    items: [
                      if (!publicLinkDeviceLimits.contains(_initialLimit))
                        _menuItemForPicker(_initialLimit, isFree),
                      for (final limit in publicLinkDeviceLimits)
                        _menuItemForPicker(limit, isFree),
                    ],
                  ),
                  if (isFree)
                    TextButton.icon(
                      iconAlignment: IconAlignment.end,
                      onPressed: _openPlans,
                      icon: HugeIcon(
                        icon: HugeIcons.strokeRoundedArrowUpRight01,
                        color: colors.primary,
                        size: IconSizes.small,
                      ),
                      label: Text.rich(
                        TextSpan(
                          text: upgradeParts.first,
                          children: [
                            for (final part in upgradeParts.skip(1)) ...[
                              TextSpan(
                                text: plan,
                                style: TextStyle(
                                  color: colors.primary,
                                  decoration: TextDecoration.underline,
                                  decorationColor: colors.primary,
                                ),
                              ),
                              TextSpan(text: part),
                            ],
                          ],
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyles.mini.copyWith(color: colors.textBase),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openPlans() async {
    await launchUrl(
      Uri.https("ente.com", "/pricing"),
      mode: LaunchMode.externalApplication,
    );
  }

  Widget _menuItemForPicker(int deviceLimit, bool isFree) {
    final l10n = context.strings;
    final colors = context.componentColors;
    final locked = isFree && (deviceLimit == 0 || deviceLimit > 10);
    return MenuComponent(
      key: ValueKey(deviceLimit),
      title: deviceLimit == 0 ? l10n.noLimit : "$deviceLimit",
      titleColor: locked ? colors.textLight : null,
      leading: locked
          ? HugeIcon(
              icon: HugeIcons.strokeRoundedSquareLock01,
              color: colors.textLight,
              size: IconSizes.small,
            )
          : null,
      trailing: _currentLimit == deviceLimit
          ? Icon(Icons.check, color: colors.primary)
          : null,
      showOnlyLoadingState: !locked,
      onTap: () async {
        if (locked) {
          showShortToast(context, l10n.linkDeviceLimitPaidPlanRequired);
          return;
        }
        try {
          await CollectionApiClient.instance.updateShareUrl(widget.collection, {
            'deviceLimit': deviceLimit,
          });
          if (mounted) {
            setState(() => _currentLimit = deviceLimit);
          }
        } on SharingNotPermittedForFreeAccountsError {
          if (mounted) {
            await showBottomSheetComponent<void>(
              context: context,
              builder: (_) => BottomSheetComponent(
                illustration: LockerBottomSheetIllustration.warningGrey,
                message: l10n.linkDeviceLimitRenewPlan,
                actions: [
                  ButtonComponent(
                    label: l10n.renewSubscription,
                    onTap: _openPlans,
                  ),
                ],
              ),
            );
          }
        } on LinkEditNotAllowedError {
          if (mounted) {
            showShortToast(context, l10n.linkDeviceLimitPaidPlanRequired);
          }
        } catch (e) {
          if (mounted) {
            await showLockerErrorSheet(context, e);
          }
          rethrow;
        }
      },
    );
  }
}
