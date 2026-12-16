import 'package:ente_components/ente_components.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:flutter/services.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:material_ui/material_ui.dart';

const double _bottomControlToastMargin = 96;

void showToast(
  BuildContext context,
  String message, {
  toastLength = Toast.LENGTH_LONG,
  iOSDismissOnTap = true,
  double mobileBottomMargin = 16,
}) async {
  final bool isMobile = PlatformDetector.isMobile();
  final colors = context.componentColors;

  if (isMobile) {
    final baseToast = Container(
      padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 12.0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(25.0),
        color: colors.fillBase,
      ),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyles.body.copyWith(color: colors.textReverse),
      ),
    );

    final fToast = FToast()..init(context);

    Widget toastChild = baseToast;
    if (iOSDismissOnTap == true) {
      toastChild = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          fToast.removeCustomToast();
          fToast.removeQueuedCustomToasts();
        },
        child: baseToast,
      );
    }

    fToast.showToast(
      child: toastChild,
      gravity: ToastGravity.BOTTOM,
      toastDuration: const Duration(seconds: 2),
      positionedToastBuilder: (context, child, _) {
        final mediaQuery = MediaQuery.of(context);
        final double keyboardInset = mediaQuery.viewInsets.bottom;
        final double bottomInset = keyboardInset > 0
            ? keyboardInset
            : mediaQuery.viewPadding.bottom;
        return Positioned(
          left: 16,
          right: 16,
          bottom: bottomInset + mobileBottomMargin,
          child: child,
        );
      },
    );
    return;
  }

  try {
    if (!context.mounted) return;
    await Fluttertoast.cancel();
    if (!context.mounted) return;
    await Fluttertoast.showToast(
      msg: message,
      toastLength: toastLength,
      gravity: ToastGravity.BOTTOM,
      timeInSecForIosWeb: 1,
      backgroundColor: colors.fillBase,
      textColor: colors.textReverse,
      fontSize: 16.0,
    );
  } on MissingPluginException catch (_) {
    if (!context.mounted) return;
    final fToast = FToast()..init(context);
    final Widget baseToast = Container(
      padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 12.0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(25.0),
        color: colors.fillBase,
      ),
      child: Text(
        message,
        style: TextStyles.body.copyWith(color: colors.textReverse),
      ),
    );

    fToast.showToast(
      child: baseToast,
      gravity: ToastGravity.BOTTOM,
      toastDuration: const Duration(seconds: 2),
    );
  }
}

void showToastAboveBottomControls(
  BuildContext context,
  String message, {
  toastLength = Toast.LENGTH_LONG,
}) {
  showToast(
    context,
    message,
    toastLength: toastLength,
    mobileBottomMargin: _bottomControlToastMargin,
  );
}

void showShortToast(BuildContext context, String message) {
  showToast(context, message, toastLength: Toast.LENGTH_SHORT);
}
