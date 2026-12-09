import 'dart:async';
import 'dart:typed_data';

import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:flutter/material.dart';

class RemoteIconImage extends StatefulWidget {
  const RemoteIconImage({
    super.key,
    required this.host,
    required this.width,
    required this.fallback,
  });

  final String host;
  final double width;
  final Widget fallback;

  @override
  State<RemoteIconImage> createState() => _RemoteIconImageState();
}

class _RemoteIconImageState extends State<RemoteIconImage> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _syncOrFetch();
  }

  @override
  void didUpdateWidget(covariant RemoteIconImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.host != widget.host) {
      _syncOrFetch();
    }
  }

  void _syncOrFetch() {
    final host = widget.host;
    final cached = RemoteIconService.instance.getCachedSync(host);
    _bytes = cached;
    if (cached != null) {
      return;
    }
    unawaited(_load(host));
  }

  Future<void> _load(String host) async {
    final result = await RemoteIconService.instance.fetchIcon(host);
    if (!mounted || widget.host != host) return;
    if (result case icons_api.IconFetchResult_Found(:final bytes)) {
      setState(() {
        _bytes = bytes;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) {
      return widget.fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.width * 0.2),
      child: Image.memory(
        bytes,
        width: widget.width,
        height: widget.width,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => widget.fallback,
      ),
    );
  }
}
