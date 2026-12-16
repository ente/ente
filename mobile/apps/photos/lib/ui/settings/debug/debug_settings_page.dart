import "package:ente_components/hugeicons.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/christmas_banner_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/push_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/components/menu_item_widget/menu_item_widget_new.dart";
import "package:photos/ui/components/settings/settings_grouped_card.dart";
import "package:photos/ui/components/toggle_switch_widget.dart";
import "package:photos/ui/home/christmas/christmas_utils.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/notification/update/change_log_page.dart";
import "package:photos/ui/settings/debug/social_debug_screen.dart";
import "package:photos/utils/background_tasks.dart";

class DebugSettingsPage extends StatefulWidget {
  const DebugSettingsPage({super.key});

  @override
  State<DebugSettingsPage> createState() => _DebugSettingsPageState();
}

class _DebugSettingsPageState extends State<DebugSettingsPage> {
  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final textTheme = getEnteTextTheme(context);

    return Scaffold(
      backgroundColor: colorScheme.backgroundColour,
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
                  color: colorScheme.strokeBase,
                  size: 24,
                ),
              ),
              const SizedBox(height: 24),
              Text("Debug", style: textTheme.h3Bold),
              const SizedBox(height: 24),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      SettingsGroupedCard(
                        children: [
                          MenuItemWidgetNew(
                            title: "Disable internal user features",
                            leadingIconWidget: _buildIconWidget(
                              context,
                              HugeIcons.strokeRoundedUserBlock01,
                            ),
                            trailingWidget: ToggleSwitchWidget(
                              value: () => localSettings.isInternalUserDisabled,
                              onChanged: () async {
                                final newValue =
                                    !localSettings.isInternalUserDisabled;
                                await localSettings.setInternalUserDisabled(
                                  newValue,
                                );
                                await BackgroundTasks.configure().catchError(
                                  (Object _) {},
                                );
                                if (!mounted) return;
                                setState(() {});
                                if (!context.mounted) return;
                                showShortToast(
                                  context,
                                  newValue
                                      ? "Internal user disabled. Restart app."
                                      : "Internal user enabled. Restart app.",
                                );
                              },
                            ),
                          ),
                          MenuItemWidgetNew(
                            title: "Use Cloudflare upload proxy",
                            leadingIconWidget: _buildIconWidget(
                              context,
                              HugeIcons.strokeRoundedUpload04,
                            ),
                            trailingWidget: ToggleSwitchWidget(
                              value: () =>
                                  localSettings.cfUploadProxyEnabled ??
                                  flagService.cloudflareUploadWorker,
                              onChanged: () async {
                                final newValue =
                                    !(localSettings.cfUploadProxyEnabled ??
                                        flagService.cloudflareUploadWorker);
                                await localSettings.setCFUploadProxyEnabled(
                                  newValue,
                                );
                                if (!mounted) return;
                                setState(() {});
                                if (!context.mounted) return;
                                showShortToast(
                                  context,
                                  newValue
                                      ? "Cloudflare upload proxy enabled."
                                      : "Cloudflare upload proxy disabled.",
                                );
                              },
                            ),
                          ),
                          if (flagService.flags.internalUser)
                            MenuItemWidgetNew(
                              title: "Background sync notification",
                              leadingIconWidget: _buildIconWidget(
                                context,
                                HugeIcons.strokeRoundedNotification01,
                              ),
                              trailingWidget: ToggleSwitchWidget(
                                value: () =>
                                    localSettings.isBGDebugNotificationsEnabled,
                                onChanged: () async {
                                  final newValue = !localSettings
                                      .isBGDebugNotificationsEnabled;
                                  await localSettings
                                      .setBGDebugNotificationsEnabled(newValue);
                                  if (!mounted) return;
                                  setState(() {});
                                  if (!context.mounted) return;
                                  showShortToast(
                                    context,
                                    newValue
                                        ? "Background debug notifications enabled. Restart app."
                                        : "Background debug notifications disabled. Restart app.",
                                  );
                                },
                              ),
                            ),
                          if (PushService.canRefreshPushRegistration)
                            MenuItemWidgetNew(
                              title: "Refresh push registration",
                              leadingIconWidget: _buildIconWidget(
                                context,
                                HugeIcons.strokeRoundedRefresh,
                              ),
                              showOnlyLoadingState: true,
                              onTap: _refreshPushRegistration,
                            ),
                          MenuItemWidgetNew(
                            title: "Show local ID over thumbnails",
                            leadingIconWidget: _buildIconWidget(
                              context,
                              HugeIcons.strokeRoundedImage01,
                            ),
                            trailingWidget: ToggleSwitchWidget(
                              value: () =>
                                  localSettings.showLocalIDOverThumbnails,
                              onChanged: () async {
                                await localSettings
                                    .setShowLocalIDOverThumbnails(
                                      !localSettings.showLocalIDOverThumbnails,
                                    );
                                if (!mounted) return;
                                setState(() {});
                                if (!context.mounted) return;
                                showShortToast(
                                  context,
                                  localSettings.showLocalIDOverThumbnails
                                      ? "Local IDs will be shown. Restart app."
                                      : "Local IDs hidden. Restart app.",
                                );
                              },
                            ),
                          ),
                          if (isChristmasDateRange())
                            MenuItemWidgetNew(
                              title: "Christmas banner",
                              leadingIconWidget: _buildIconWidget(
                                context,
                                HugeIcons.strokeRoundedSparkles,
                              ),
                              trailingWidget: ToggleSwitchWidget(
                                value: () =>
                                    localSettings.isChristmasBannerEnabled,
                                onChanged: () async {
                                  await localSettings.setChristmasBannerEnabled(
                                    !localSettings.isChristmasBannerEnabled,
                                  );
                                  Bus.instance.fire(ChristmasBannerEvent());
                                  setState(() {});
                                },
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SettingsGroupedCard(
                        children: [
                          MenuItemWidgetNew(
                            title: "Show change log",
                            leadingIconWidget: _buildIconWidget(
                              context,
                              HugeIcons.strokeRoundedInformationCircle,
                            ),
                            trailingIcon: Icons.chevron_right_outlined,
                            trailingIconIsMuted: true,
                            onTap: () async {
                              await showChangeLogPage(context);
                            },
                          ),
                          MenuItemWidgetNew(
                            title: "Social settings",
                            leadingIconWidget: _buildIconWidget(
                              context,
                              HugeIcons.strokeRoundedShare01,
                            ),
                            trailingIcon: Icons.chevron_right_outlined,
                            trailingIconIsMuted: true,
                            onTap: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (context) =>
                                      const SocialDebugScreen(),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _refreshPushRegistration() async {
    final refreshed = await PushService.instance.refreshPushRegistration();
    if (!mounted) return;
    showShortToast(
      context,
      refreshed
          ? "Push registration refreshed"
          : "Could not refresh push registration",
    );
  }

  Widget _buildIconWidget(BuildContext context, List<List<dynamic>> icon) {
    final colorScheme = getEnteColorScheme(context);
    return HugeIcon(
      icon: icon,
      color: colorScheme.menuItemIconStroke,
      size: 20,
    );
  }
}
