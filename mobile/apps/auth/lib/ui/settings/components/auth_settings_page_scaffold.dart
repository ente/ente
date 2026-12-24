import 'dart:math' as math;

import 'package:ente_components/ente_components.dart';
import 'package:material_ui/material_ui.dart';

class AuthSettingsPageScaffold extends StatelessWidget {
  const AuthSettingsPageScaffold({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.backButton,
    this.bottomNavigationBar,
    this.actions = const [],
  });

  static const double maxContentWidth = 720;

  final String title;
  final String? subtitle;
  final Widget? backButton;
  final Widget? bottomNavigationBar;
  final List<Widget> actions;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final rightPadding = math.max(
          Spacing.lg,
          constraints.maxWidth - Spacing.lg - maxContentWidth,
        );

        return SettingsPageScaffold(
          title: title,
          subtitle: subtitle,
          backButton: backButton,
          bottomNavigationBar: bottomNavigationBar,
          actions: actions,
          padding: EdgeInsets.fromLTRB(Spacing.lg, 0, rightPadding, Spacing.lg),
          children: children,
        );
      },
    );
  }
}
