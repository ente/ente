import 'dart:async';
import 'dart:typed_data';

import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/ui/components/icon_circle.dart';
import 'package:ente_auth/ui/utils/website_icon_fit.dart';
import 'package:material_ui/material_ui.dart';

/// Draws an already fetched website icon inside the issuer icon circle.
class WebsiteIcon extends StatefulWidget {
  const WebsiteIcon({
    super.key,
    required this.host,
    required this.bytes,
    required this.width,
    required this.fallback,
  });

  final String host;
  final Uint8List bytes;
  final double width;

  /// Shown until the icon is measured, and if it cannot be decoded.
  final Widget fallback;

  @override
  State<WebsiteIcon> createState() => _WebsiteIconState();
}

class _WebsiteIconState extends State<WebsiteIcon> {
  WebsiteIconFit? _fit;

  @override
  void initState() {
    super.initState();
    _syncOrMeasure();
  }

  @override
  void didUpdateWidget(covariant WebsiteIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.host != widget.host ||
        !identical(oldWidget.bytes, widget.bytes)) {
      _syncOrMeasure();
    }
  }

  void _syncOrMeasure() {
    _fit = RemoteIconService.instance.getCachedFit(widget.host, widget.bytes);
    if (_fit == null) {
      unawaited(_measure(widget.host, widget.bytes));
    }
  }

  Future<void> _measure(String host, Uint8List bytes) async {
    final fit = await RemoteIconService.instance.measureFit(host, bytes);
    if (!mounted || widget.host != host || !identical(widget.bytes, bytes)) {
      return;
    }
    setState(() {
      _fit = fit;
    });
  }

  @override
  Widget build(BuildContext context) {
    final fit = _fit;
    if (fit == null) return widget.fallback;
    final size = widget.width * fit.scale;
    return IconCircle(
      size: widget.width,
      background: fit.background,
      inset: fit.scale == 1 ? 1 : 0,
      child: Image.memory(
        widget.bytes,
        width: size,
        height: size,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => widget.fallback,
      ),
    );
  }
}
