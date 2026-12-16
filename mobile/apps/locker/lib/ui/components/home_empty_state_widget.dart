import 'dart:async';

import "package:ente_components/ente_components.dart";
import 'package:ente_strings/ente_strings.dart';
import "package:material_ui/material_ui.dart";
import 'package:rive/rive.dart' as rive;

class HomeEmptyStateWidget extends StatefulWidget {
  const HomeEmptyStateWidget({
    super.key,
    this.isLoading = false,
    this.onSetupLegacy,
    this.onSaveToLocker,
  });

  final bool isLoading;
  final FutureOr<void> Function()? onSetupLegacy;
  final FutureOr<void> Function()? onSaveToLocker;

  @override
  State<HomeEmptyStateWidget> createState() => _HomeEmptyStateWidgetState();
}

class _HomeEmptyStateWidgetState extends State<HomeEmptyStateWidget> {
  late final rive.FileLoader _animationLoader;

  @override
  void initState() {
    super.initState();
    _animationLoader = rive.FileLoader.fromAsset(
      'assets/legacy_setup.riv',
      riveFactory: rive.Factory.flutter,
    );
  }

  @override
  void dispose() {
    _animationLoader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return widget.isLoading
        ? CircularProgressIndicator(strokeWidth: 3, color: colors.primary)
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 234,
                height: 140,
                child: rive.RiveWidgetBuilder(
                  fileLoader: _animationLoader,
                  builder: (context, state) {
                    if (state is rive.RiveLoaded) {
                      return rive.RiveWidget(
                        controller: state.controller,
                        fit: rive.Fit.contain,
                      );
                    }
                    return const SizedBox.expand();
                  },
                ),
              ),
              const SizedBox(height: 40),
              Text(
                context.strings.homeEmptyStateLegacyDescription,
                style: TextStyles.body.copyWith(color: colors.textLight),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 40),
              Column(
                children: [
                  ButtonComponent(
                    label: context.strings.setupYourLegacy,
                    onTap: widget.onSetupLegacy,
                    shouldSurfaceExecutionStates: false,
                  ),
                  const SizedBox(height: 12),
                  ButtonComponent(
                    label: context.strings.saveToLocker,
                    variant: ButtonComponentVariant.neutral,
                    onTap: widget.onSaveToLocker,
                    shouldSurfaceExecutionStates: false,
                  ),
                ],
              ),
            ],
          );
  }
}
