import 'package:ente_auth/ente_theme_data.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_auth/theme/ente_theme.dart';
import 'package:ente_auth/ui/components/remote_icon_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/svg.dart';
import 'package:logging/logging.dart';

class IconUtils {
  IconUtils._privateConstructor();

  static final IconUtils instance = IconUtils._privateConstructor();

  static final Logger _logger = Logger('IconUtils');

  final Map<Color, double> _colorLuminance = {};
  icons_api.IconCatalog? _catalog;

  icons_api.IconCatalog? get catalog => _catalog;

  Future<void> init() async {
    try {
      final simpleData = await rootBundle.load(
        'assets/simple-icons/_data/simple-icons.json',
      );
      final customData = await rootBundle.load(
        'assets/custom-icons/_data/custom-icons.json',
      );
      Uint8List bytesFor(ByteData data) =>
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      _catalog = await icons_api.loadIconCatalog(
        simpleIconsJson: bytesFor(simpleData),
        customIconsJson: bytesFor(customData),
      );
    } catch (e, s) {
      _logger.severe('Error loading icons', e, s);
      if (kDebugMode) {
        rethrow;
      }
    }
  }

  String bundledIconAssetPath(icons_api.BundledIcon icon) {
    final dir = icon.source == icons_api.BundledIconSource.simple
        ? 'assets/simple-icons/icons'
        : 'assets/custom-icons/icons';
    return '$dir/${icon.stem}.svg';
  }

  Widget getIcon(
    BuildContext context,
    String provider, {
    double width = 24,
    String? iconSrc,
  }) {
    try {
      final catalog = _catalog;
      if (catalog == null) {
        return _fallbackAvatar(provider, width, context);
      }
      switch (catalog.resolve(
        provider: provider,
        iconSrc: iconSrc,
        remoteIconsEnabled: PreferenceService.instance.shouldFetchRemoteIcons(),
      )) {
        case icons_api.ResolvedIcon_Empty():
          return const SizedBox.shrink();
        case icons_api.ResolvedIcon_Bundled(:final icon):
          return _bundledSVGIcon(icon, width, context);
        case icons_api.ResolvedIcon_Website(:final host, :final fallback):
          return RemoteIconImage(
            host: host,
            width: width,
            fallback: fallback != null
                ? _bundledSVGIcon(fallback, width, context)
                : _fallbackAvatar(provider, width, context),
          );
        case icons_api.ResolvedIcon_Fallback():
          return _fallbackAvatar(provider, width, context);
      }
    } catch (e, s) {
      _logger.warning("Failed to get icon for provider '$provider'", e, s);
      return _fallbackAvatar(provider, width, context);
    }
  }

  Widget _bundledSVGIcon(
    icons_api.BundledIcon icon,
    double width,
    BuildContext context,
  ) {
    return getSVGIcon(
      bundledIconAssetPath(icon),
      icon.title,
      icon.hexColor,
      width,
      context,
    );
  }

  Widget getSVGIcon(
    String path,
    String title,
    String? color,
    double width,
    BuildContext context,
  ) {
    final iconColor = _getAdaptiveColor(color, context);
    try {
      return SvgPicture.asset(
        path,
        width: width,
        semanticsLabel: title,
        colorFilter: iconColor != null
            ? ColorFilter.mode(iconColor, BlendMode.srcIn)
            : null,
        errorBuilder: (context, error, stackTrace) {
          _logger.warning("Failed to load icon $path", error, stackTrace);
          return _fallbackAvatar(title, width, context);
        },
      );
    } catch (e, s) {
      _logger.warning(
        "Failed to create SVG icon for '$title' at path '$path'",
        e,
        s,
      );
      return _fallbackAvatar(title, width, context);
    }
  }

  Widget _fallbackAvatar(String provider, double width, BuildContext context) {
    final providerTitle = provider.replaceAll(' ', '').toLowerCase();
    if (providerTitle.isEmpty) return const SizedBox.shrink();
    final bool showLargeIcon = width > 24;
    return CircleAvatar(
      radius: width / 2,
      backgroundColor:
          getEnteColorScheme(context).avatarColors[providerTitle.hashCode %
              getEnteColorScheme(context).avatarColors.length],
      child: Text(
        providerTitle.toUpperCase()[0],
        style: showLargeIcon
            ? getEnteTextTheme(
                context,
              ).h3Bold.copyWith(color: Colors.white, fontSize: width * 0.6)
            : getEnteTextTheme(
                context,
              ).body.copyWith(color: Colors.white, fontSize: width * 0.6),
      ),
    );
  }

  Color? _getAdaptiveColor(String? hexColor, BuildContext context) {
    if (hexColor == null) return null;
    final theme = Theme.of(context).brightness;
    final color = Color(int.parse("0xFF$hexColor"));
    // Use the theme icon color when a neutral grey lacks contrast.
    if (_isCloseToNeutralGrey(color) &&
        ((theme == Brightness.light && _getColorLuminance(color) > 0.70) ||
            (theme == Brightness.dark && _getColorLuminance(color) < 0.05))) {
      return Theme.of(context).colorScheme.iconColor;
    }
    return color;
  }

  double _getColorLuminance(Color color) {
    return _colorLuminance.putIfAbsent(color, () => color.computeLuminance());
  }

  bool _isCloseToNeutralGrey(Color color, {double tolerance = 3}) {
    final red = (color.r * 255.0).round() & 0xff;
    final green = (color.g * 255.0).round() & 0xff;
    final blue = (color.b * 255.0).round() & 0xff;
    return (red - green).abs() <= tolerance &&
        (green - blue).abs() <= tolerance &&
        (blue - red).abs() <= tolerance;
  }
}
