import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/ocr/text_detection.dart";
import "package:ente_ui/ocr/text_overlay_widget.dart";
import "package:ente_ui/utils/toast_util.dart";
import "package:locker/services/ocr/document_ocr.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";

class DocumentTextSelection extends StatefulWidget {
  const DocumentTextSelection({
    super.key,
    required this.transformation,
    required this.viewport,
    required this.recognize,
    required this.child,
    this.sceneOrigin = Offset.zero,
    this.active = true,
    this.panFirst = false,
    this.topInset = 0,
    this.onActivate,
    this.onLongPressSelection,
    this.onTap,
  });

  final TransformationController transformation;
  final Size viewport;
  final Future<TextDetectionResult> Function() recognize;
  final Widget child;
  final Offset sceneOrigin;
  final bool active;
  final bool panFirst;
  final double topInset;
  final VoidCallback? onActivate;
  final VoidCallback? onLongPressSelection;
  final VoidCallback? onTap;

  @override
  State<DocumentTextSelection> createState() => _DocumentTextSelectionState();
}

class _DocumentTextSelectionState extends State<DocumentTextSelection> {
  static final _logger = Logger("DocumentOcr");
  final _selection = TextOverlayController();
  Future<TextDetectionResult>? _pending;
  TextDetectionResult? _result;
  bool _needsNetwork = false;
  Rect? _selectionView;

  @override
  void didUpdateWidget(DocumentTextSelection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _pending = null;
      _result = null;
      _needsNetwork = false;
    }
  }

  Future<void> _recognize([LongPressStartDetails? details]) async {
    if (_pending != null) return;
    final cached = _result;
    final view = _visibleSceneRect();
    if (cached != null && cached.blocks.isNotEmpty && _selectionView == view) {
      if (details != null &&
          _selection.isPointOnSelectableText(details.globalPosition)) {
        _selection.selectTextAtPosition(details.globalPosition);
      }
      return;
    }
    final viewportAtPress = widget.viewport;
    widget.onActivate?.call();
    final pending = cached != null && cached.blocks.isNotEmpty
        ? Future.value(cached)
        : Future.sync(widget.recognize);
    setState(() {
      _selectionView = view;
      _pending = pending;
      _result = null;
      _needsNetwork = false;
    });
    try {
      final result = await pending;
      if (!mounted || _pending != pending) return;
      setState(() => _result = result);
      if (ModalRoute.isCurrentOf(context) == false) return;
      if (result.blocks.isEmpty || details == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _result != result ||
            !widget.active ||
            widget.viewport != viewportAtPress ||
            ModalRoute.isCurrentOf(context) == false) {
          return;
        }
        final box = context.findRenderObject() as RenderBox;
        _selection.selectTextAtPosition(
          box.localToGlobal(details.localPosition),
        );
      });
    } catch (error, stackTrace) {
      if (!mounted || _pending != pending) return;
      _logger.warning(
        "Could not recognize text",
        error.runtimeType,
        stackTrace,
      );
      if (isOcrModelNetworkError(error)) {
        setState(() => _needsNetwork = true);
      } else if (ModalRoute.isCurrentOf(context) != false) {
        showShortToast(
          context,
          context.strings.somethingWentWrongPleaseTryAgain,
        );
      }
    } finally {
      if (mounted && _pending == pending) setState(() => _pending = null);
    }
  }

  void _onTap() {
    if (_selection.hasActiveSelection) {
      _selection.clearSelection();
    }
    widget.onTap?.call();
  }

  Rect _visibleSceneRect() {
    final view = widget.transformation;
    return Rect.fromPoints(
      view.toScene(Offset(0, widget.topInset)) - widget.sceneOrigin,
      view.toScene(widget.viewport.bottomRight(Offset.zero)) -
          widget.sceneOrigin,
    );
  }

  Widget _feedback() {
    final strings = context.strings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _needsNetwork
                  ? strings.ocrModelsNetworkRequiredError
                  : strings.ocrNoTextDetected,
              textAlign: TextAlign.center,
            ),
            if (_needsNetwork)
              TextButton(onPressed: _recognize, child: Text(strings.retry)),
          ],
        ),
      ),
    );
  }

  Widget _centerInVisibleArea(Widget content) {
    return ListenableBuilder(
      listenable: widget.transformation,
      child: SizedBox(
        width: widget.viewport.width,
        child: Center(child: content),
      ),
      builder: (context, child) => LayoutBuilder(
        builder: (_, constraints) {
          final visible = _visibleSceneRect().intersect(
            Offset.zero & constraints.biggest,
          );
          if (visible.isEmpty) return const SizedBox.shrink();
          return Stack(
            children: [
              Positioned.fromRect(
                rect: visible,
                child: FittedBox(fit: BoxFit.scaleDown, child: child),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildOverlay(TextDetectionResult result, Size page) {
    final view = _visibleSceneRect();
    if (view != _selectionView) return const SizedBox.shrink();
    final visible = view.intersect(Offset.zero & page);
    if (visible.isEmpty) return const SizedBox.shrink();

    final zoom = widget.transformation.value.getMaxScaleOnAxis();
    final viewport = visible.size * zoom;
    final image = applyBoxFit(
      BoxFit.contain,
      result.imageSize,
      page,
    ).destination;
    final origin =
        (page.center(Offset.zero) -
            image.center(Offset.zero) -
            visible.topLeft) *
        zoom;
    final scale = image.width / result.imageSize.width * zoom;
    List<Offset> project(List<Offset> points) => [
      for (final point in points) point * scale + origin,
    ];
    return Stack(
      children: [
        Positioned.fromRect(
          rect: visible,
          child: FittedBox(
            fit: BoxFit.fill,
            child: SizedBox.fromSize(
              size: viewport,
              child: TextOverlayWidget(
                key: ValueKey((visible, zoom, page)),
                imageSize: viewport,
                textBlocks: [
                  for (final block in result.blocks)
                    TextBlock(
                      text: block.text,
                      confidence: block.confidence,
                      points: project(block.points),
                      characters: [
                        for (final char in block.characters)
                          CharacterBox(
                            text: char.text,
                            confidence: char.confidence,
                            points: project(char.points),
                          ),
                      ],
                    ),
                ],
                controller: _selection,
                toolbarButtonTextStyle: TextStyles.body.copyWith(
                  color: Colors.white,
                ),
                isImageZoomed: widget.panFirst || zoom > 1.01,
                uiScale: 1,
                uiOffset: Offset.zero,
                onLongPressSelection: widget.onLongPressSelection,
                onTextCopied: () =>
                    showShortToast(context, context.strings.copiedToClipboard),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: _recognize,
      onTap: result == null ? null : _onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_pending != null)
            IgnorePointer(
              child: _centerInVisibleArea(
                LoadingComponent(
                  semanticsLabel: context.strings.ocrRecognizingText,
                ),
              ),
            ),
          if (widget.active &&
              (_needsNetwork || (result?.blocks.isEmpty ?? false)))
            _centerInVisibleArea(_feedback()),
          if (widget.active && result != null && result.blocks.isNotEmpty)
            ListenableBuilder(
              listenable: widget.transformation,
              builder: (_, _) => LayoutBuilder(
                builder: (_, constraints) =>
                    _buildOverlay(result, constraints.biggest),
              ),
            ),
        ],
      ),
    );
  }
}
