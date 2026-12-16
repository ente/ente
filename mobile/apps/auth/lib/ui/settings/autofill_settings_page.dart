import 'dart:async';

import 'package:ente_auth/services/autofill_service.dart';
import 'package:ente_auth/ui/settings/components/auth_settings_page_scaffold.dart';
import 'package:ente_auth/utils/toast_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:material_ui/material_ui.dart';

class AutoFillSettingsPage extends StatefulWidget {
  const AutoFillSettingsPage({super.key});

  @override
  State<AutoFillSettingsPage> createState() => _AutoFillSettingsPageState();
}

class _AutoFillSettingsPageState extends State<AutoFillSettingsPage>
    with WidgetsBindingObserver {
  bool? _enabled;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshStatus());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshStatus());
    }
  }

  Future<void> _refreshStatus() async {
    final enabled = await AutoFillService.isEnabled();
    if (!mounted || enabled == _enabled) return;
    setState(() => _enabled = enabled);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return AuthSettingsPageScaffold(
      title: pendingTranslation("AutoFill"),
      children: [
        if (_enabled case final enabled?) ...[
          MenuGroupComponent(
            items: [
              Padding(
                padding: const EdgeInsets.all(Spacing.lg),
                child: Text(
                  enabled
                      ? pendingTranslation("AutoFill is on.")
                      : pendingTranslation(
                          "Turn on AutoFill Passwords and Passkeys, then select Ente Auth under AutoFill From. "
                          "You can keep your password manager on.",
                        ),
                  style: TextStyles.body.copyWith(color: colors.textBase),
                ),
              ),
            ],
          ),
          const SizedBox(height: Spacing.lg),
        ],
        ButtonComponent(
          label: pendingTranslation("Open AutoFill settings"),
          shouldShowSuccessState: false,
          onTap: () async {
            if (!await AutoFillService.openSettings() && context.mounted) {
              showToast(
                context,
                pendingTranslation(
                  "Open Settings → General → AutoFill & Passwords and enable Ente Auth.",
                ),
              );
            }
          },
        ),
        const SizedBox(height: Spacing.xl),
        MenuGroupComponent(
          items: [
            Padding(
              padding: const EdgeInsets.all(Spacing.lg),
              child: Text(
                pendingTranslation(
                  "For keyboard suggestions, add a website under Edit → AutoFill suggestions.",
                ),
                style: TextStyles.body.copyWith(color: colors.textLight),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
