import 'package:ente_auth/models/code_display.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_auth/ui/components/icon_circle.dart';
import 'package:ente_auth/ui/components/remote_icon_image.dart';
import 'package:ente_components/ente_components.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/svg.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

class IconUtils {
  IconUtils._privateConstructor();

  static final IconUtils instance = IconUtils._privateConstructor();

  static final Logger _logger = Logger('IconUtils');

  icons_api.IconCatalog? _catalog;

  icons_api.IconCatalog? get catalog => _catalog;

  @visibleForTesting
  void setCatalogForTest(icons_api.IconCatalog? catalog) => _catalog = catalog;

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

  Widget getIcon(
    BuildContext context,
    String provider, {
    double width = 24,
    String? iconSrc,
  }) {
    try {
      final catalog = _catalog ??= icons_api.emptyIconCatalog();
      final preferWebsite =
          iconSrc == IconSource.website.value &&
          PreferenceService.instance.shouldFetchRemoteIcons();
      switch (catalog.resolve(
        provider: provider,
        preferWebsite: preferWebsite,
      )) {
        case icons_api.ResolvedIcon_Empty():
          return const SizedBox.shrink();
        case icons_api.ResolvedIcon_Bundled(:final icon):
          return buildBundledIcon(context, icon, width: width);
        case icons_api.ResolvedIcon_Website(:final host, :final fallback):
          return RemoteIconImage(
            host: host,
            width: width,
            fallback: fallback != null
                ? buildBundledIcon(context, fallback, width: width)
                : _fallbackAvatar(provider, width),
          );
        case icons_api.ResolvedIcon_Fallback():
          return _fallbackAvatar(provider, width);
      }
    } catch (e, s) {
      _logger.warning("Failed to get icon for provider '$provider'", e, s);
      return _fallbackAvatar(provider, width);
    }
  }

  static String assetPath(icons_api.BundledIcon icon) {
    final dir = icon.source == icons_api.BundledIconSource.simple
        ? 'assets/simple-icons/icons'
        : 'assets/custom-icons/icons';
    return '$dir/${icon.stem}.svg';
  }

  Widget buildBundledIcon(
    BuildContext context,
    icons_api.BundledIcon icon, {
    double width = 24,
  }) {
    final path = assetPath(icon);
    // Icons marked as filled keep their own colors and cover the circle.
    final rgb = icon.fill ? null : icon.rgb;
    final background = rgb == null ? Colors.white : Color(0xff000000 | rgb);
    final foreground = background.computeLuminance() > 0.30
        ? Colors.black
        : Colors.white;
    final artSize = width * (icon.fill ? 1 : 0.62);
    return SizedBox.square(
      dimension: width,
      child: SvgPicture.asset(
        path,
        semanticsLabel: icon.title,
        colorFilter: rgb == null
            ? null
            : ColorFilter.mode(foreground, BlendMode.srcIn),
        imageBuilder: (context, child) => IconCircle(
          size: width,
          background: background,
          inset: icon.fill ? 1 : 0,
          child: SizedBox.square(dimension: artSize, child: child),
        ),
        errorBuilder: (context, error, stackTrace) {
          _logger.warning("Failed to load icon $path", error, stackTrace);
          return _fallbackAvatar(icon.title, width);
        },
      ),
    );
  }

  Widget _fallbackAvatar(String provider, double width) {
    final title = provider.replaceAll(' ', '').toLowerCase();
    if (title.isEmpty) return const SizedBox.shrink();
    final color =
        _issuerColors[avatarSeedForIdentity(title) % _issuerColors.length];
    return CircleAvatar(
      radius: width / 2,
      backgroundColor: color,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          title.characters.first.toUpperCase(),
          style: TextStyles.bodyBold.copyWith(
            fontSize: width * 0.42,
            color: color.computeLuminance() > 0.179
                ? Colors.black
                : Colors.white,
          ),
        ),
      ),
    );
  }
}

const _issuerColors = [
  cautionDefaultLight,
  greenDefaultLight,
  accentOrangeDefaultLight,
  accentPinkDefaultLight,
  purpleDefaultLight,
  blueDefaultLight,
  avatarCyan,
  Color(0xFFD4A017),
  Color(0xFF7CB518),
  Color(0xFF00A870),
  Color(0xFF0D9488),
  Color(0xFF4F46E5),
  Color(0xFF7C3AED),
  Color(0xFFD946EF),
  Color(0xFFF43F5E),
  Color(0xFFBE123C),
];
