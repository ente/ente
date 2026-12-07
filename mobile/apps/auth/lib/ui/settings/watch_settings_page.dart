import 'dart:async';
import 'dart:io';

import 'package:ente_auth/models/watch/state.dart';
import 'package:ente_auth/services/watch/service.dart';
import 'package:ente_auth/ui/settings/components/auth_settings_page_scaffold.dart';
import 'package:ente_auth/utils/toast_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_lock_screen/local_authentication_service.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher_string.dart';

class WatchSettingsPage extends StatefulWidget {
  const WatchSettingsPage({super.key});

  @override
  State<WatchSettingsPage> createState() => _WatchSettingsPageState();
}

enum _WatchAction { install, approve, disable, refresh }

class _WatchSettingsPageState extends State<WatchSettingsPage> {
  final service = WatchService.instance;
  _WatchAction? activeAction;
  bool get busy => activeAction != null;

  @override
  void initState() {
    super.initState();
    unawaited(service.refresh());
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: service,
    builder: (context, _) {
      final state = service.state;
      final colors = context.componentColors;
      final warningColor = Theme.of(context).brightness == Brightness.light
          ? colors.warningDarker
          : colors.warning;
      final statusText = switch (state.phase) {
        WatchPhase.pending || WatchPhase.synced
            when state.device != WatchDevice.missing =>
          pendingTranslation("Your codes are shared with this watch."),
        WatchPhase.failed => pendingTranslation(
          "Couldn't update your watch. Open Ente Auth on both devices and try again.",
        ),
        WatchPhase.replacement => pendingTranslation(
          "Another watch wants your codes. Stop sharing with this watch first.",
        ),
        WatchPhase.ambiguous => pendingTranslation(
          "More than one watch is asking. Keep only one nearby and try again.",
        ),
        _ when Platform.isIOS && state.device == WatchDevice.unsupported =>
          pendingTranslation("Apple Watch works only with iPhone."),
        _
            when !service.isPlatformSupported ||
                state.device == WatchDevice.unsupported =>
          pendingTranslation(
            "Needs Android 8, Wear OS 3, Google Play services and matching Ente Auth on both devices.",
          ),
        _ => null,
      };
      return AuthSettingsPageScaffold(
        title: pendingTranslation("Watch"),
        children: [
          MenuGroupComponent(
            items: [
              if (statusText != null)
                Padding(
                  padding: const EdgeInsets.all(Spacing.lg),
                  child: Text(
                    statusText,
                    style: TextStyles.body.copyWith(color: colors.textBase),
                  ),
                )
              else
                ..._steps(state),
            ],
          ),
          if (service.errorCode != null) ...[
            const SizedBox(height: Spacing.md),
            Text(
              _errorMessage(service.errorCode!),
              style: TextStyles.body.copyWith(color: warningColor),
            ),
          ],
          if (service.omittedCount > 0 && state.canPublish) ...[
            const SizedBox(height: Spacing.md),
            Text(
              service.omittedCount == 1
                  ? pendingTranslation(
                      "1 account couldn't be added to your watch.",
                    )
                  : pendingTranslation(
                      "${service.omittedCount} accounts couldn't be added to your watch.",
                    ),
              style: TextStyles.body.copyWith(color: colors.textLight),
            ),
          ],
          if (state.phase == WatchPhase.failed ||
              state.phase == WatchPhase.ambiguous) ...[
            const SizedBox(height: Spacing.lg),
            ButtonComponent(
              label: pendingTranslation("Check again"),
              variant: ButtonComponentVariant.secondary,
              isDisabled: busy && activeAction != _WatchAction.refresh,
              shouldShowSuccessState: false,
              onTap: () => _run(_WatchAction.refresh, service.refresh),
            ),
          ],
          if (state.canDisable) ...[
            const SizedBox(height: Spacing.xl),
            MenuGroupComponent(
              items: [
                MenuComponent(
                  title: pendingTranslation("Stop sharing"),
                  titleColor: warningColor,
                  showOnlyLoadingState: true,
                  onTap: busy && activeAction != _WatchAction.disable
                      ? null
                      : () => _run(
                          _WatchAction.disable,
                          () => changeWatchSharing(context, service.disable),
                        ),
                ),
              ],
            ),
          ],
        ],
      );
    },
  );

  List<Widget> _steps(WatchState state) {
    final requested = state.phase == WatchPhase.approval;
    final current = requested
        ? 3
        : state.device == WatchDevice.ready
        ? 2
        : 1;
    const independent = appFlavor == 'independent';
    return [
      _WatchStep(
        number: 1,
        current: current,
        title: switch (state.device) {
          _ when current > 1 =>
            Platform.isIOS
                ? pendingTranslation("Installed on your Apple Watch")
                : pendingTranslation("Installed on your watch"),
          WatchDevice.missing =>
            Platform.isIOS
                ? pendingTranslation("Install on your Apple Watch")
                : pendingTranslation("Install on your watch"),
          _ =>
            Platform.isIOS
                ? pendingTranslation("Pair an Apple Watch")
                : pendingTranslation("Connect a watch"),
        },
        body: switch (state.device) {
          WatchDevice.missing when Platform.isIOS => pendingTranslation(
            "In the Watch app, tap My Watch, find Ente Auth under Available Apps and tap Install. Needs watchOS 10 or later.",
          ),
          WatchDevice.missing when independent => pendingTranslation(
            "Download the ente-watch APK for this version from GitHub and install it on your watch with adb. Needs Wear OS 3 or later.",
          ),
          WatchDevice.missing => pendingTranslation(
            "Opens Ente Auth in Play Store on your watch. Needs Wear OS 3 or later.",
          ),
          _ when Platform.isIOS => pendingTranslation(
            "Pair your watch with this iPhone in the Watch app. Needs watchOS 10 or later.",
          ),
          _ => pendingTranslation(
            "Connect a watch with Wear OS 3 or later to this phone.",
          ),
        },
        action: state.device == WatchDevice.missing || Platform.isIOS
            ? ButtonComponent(
                label: Platform.isIOS
                    ? pendingTranslation("Open Watch app")
                    : independent
                    ? pendingTranslation("Download watch app")
                    : pendingTranslation("Install on watch"),
                isDisabled: busy && activeAction != _WatchAction.install,
                shouldShowSuccessState: false,
                onTap: () => _run(
                  _WatchAction.install,
                  independent ? _openRelease : _install,
                ),
              )
            : null,
      ),
      _WatchStep(
        number: 2,
        current: current,
        title: pendingTranslation("Open Ente Auth on your watch"),
        body: pendingTranslation(
          "Your watch asks for your codes when it opens. If it shows Set up watch, tap it.",
        ),
      ),
      _WatchStep(
        number: 3,
        current: current,
        title: pendingTranslation("Share codes"),
        body: pendingTranslation(
          "Your watch keeps a copy of all your codes so they work without your phone.",
        ),
        action: ButtonComponent(
          label: pendingTranslation("Share codes"),
          isDisabled: busy && activeAction != _WatchAction.approve,
          shouldShowSuccessState: false,
          onTap: () => _run(
            _WatchAction.approve,
            () => changeWatchSharing(context, service.approve),
          ),
        ),
      ),
    ];
  }

  Future<void> _install() async {
    try {
      await service.install();
    } on PlatformException {
      if (mounted) {
        showToast(
          context,
          Platform.isIOS
              ? pendingTranslation("Couldn't open the Watch app.")
              : pendingTranslation("Couldn't reach your watch."),
        );
      }
    }
  }

  Future<void> _openRelease() async {
    final version = (await PackageInfo.fromPlatform()).version;
    await launchUrlString(
      "https://github.com/ente/ente/releases/tag/auth-v$version",
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _run(_WatchAction kind, Future<void> Function() action) async {
    if (busy) return;
    setState(() => activeAction = kind);
    try {
      await action();
    } on Object catch (error) {
      if (mounted) showToast(context, watchErrorMessage(error));
    } finally {
      if (mounted) setState(() => activeAction = null);
    }
  }
}

class _WatchStep extends StatelessWidget {
  const _WatchStep({
    required this.number,
    required this.current,
    required this.title,
    required this.body,
    this.action,
  });

  final int number;
  final int current;
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final done = number < current;
    final active = number == current;
    return Padding(
      padding: const EdgeInsets.all(Spacing.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: IconSizes.medium,
            height: IconSizes.medium,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: done
                  ? colors.primaryLight
                  : active
                  ? colors.primary
                  : colors.fillDark,
            ),
            child: done
                ? Icon(Icons.check, size: IconSizes.tiny, color: colors.primary)
                : Text(
                    "$number",
                    style: TextStyles.mini.copyWith(
                      color: active ? colors.specialWhite : colors.textLight,
                    ),
                  ),
          ),
          const SizedBox(width: Spacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: (active ? TextStyles.bodyBold : TextStyles.body)
                      .copyWith(
                        color: active ? colors.textBase : colors.textLight,
                      ),
                ),
                if (active) ...[
                  const SizedBox(height: Spacing.xs),
                  Text(
                    body,
                    style: TextStyles.body.copyWith(color: colors.textLight),
                  ),
                  if (action != null) ...[
                    const SizedBox(height: Spacing.md),
                    action!,
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> changeWatchSharing(
  BuildContext context,
  Future<void> Function(WatchState target, String scope) action,
) async {
  final service = WatchService.instance;
  final target = service.state;
  final scope = service.vaultScope();
  if (await _authenticate(context) && context.mounted) {
    await action(target, scope);
  }
}

Future<bool> _authenticate(BuildContext context) async {
  final auth = LocalAuthenticationService.instance;
  final supported = await auth.isLocalAuthSupportedOnDevice();
  if (!context.mounted) return false;
  if (!supported && !LockScreenSettings.instance.getIsAppLockSet()) {
    showToast(
      context,
      pendingTranslation("Set up a device passcode or an Ente app lock first."),
    );
    return false;
  }
  return auth.requestLocalAuthentication(
    context,
    pendingTranslation("Authenticate to change watch sharing."),
    useDebugAuthCache: false,
  );
}

String watchErrorMessage(Object error) =>
    _errorMessage(error is PlatformException ? error.code : 'watchUnavailable');

String _errorMessage(String code) => switch (code) {
  'payloadTooLarge' => pendingTranslation(
    "You have too many accounts to sync to your watch.",
  ),
  'phoneLocked' => pendingTranslation("Unlock Ente Auth, then try again."),
  _ => pendingTranslation(
    "Couldn't update your watch. Open Ente Auth on both devices and try again.",
  ),
};
