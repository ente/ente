import "dart:async";

import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photo_manager/photo_manager.dart";
import "package:rive/rive.dart" as rive;

class WizardDuckyWidget extends StatefulWidget {
  const WizardDuckyWidget({super.key, this.isDone = false});

  final bool isDone;

  static const double width = 314;
  static const double height = 176;

  @override
  State<WizardDuckyWidget> createState() => _WizardDuckyWidgetState();
}

class _WizardDuckyWidgetState extends State<WizardDuckyWidget> {
  static const double _artboardHeight = 263;
  static const double _artTop = 62;
  static const _artAlignment = Alignment(
    0,
    2 * _artTop / (_artboardHeight - WizardDuckyWidget.height) - 1,
  );
  static const _cardCount = 7;
  static const _photoPoolSize = 28;
  static const _thumbnailSize = ThumbnailSize.square(300);
  static const _viewModelName = "WizardDucky";
  static const _doneProperty = "done";
  static const _swapEventPrefix = "swapPhoto";

  final _logger = Logger("WizardDuckyWidget");
  final _cardImages = <int, rive.RenderImage>{};
  rive.FileLoader? _loader;
  rive.ViewModelInstance? _viewModel;
  List<AssetEntity> _photos = const [];
  Future<rive.RenderImage?>? _nextImage;
  int _nextPhotoIndex = 0;
  bool _hasFilledCards = false;

  @override
  void initState() {
    super.initState();
    _loader = _createLoader();
    if (_loader != null) {
      unawaited(_loadPhotos());
    }
  }

  rive.FileLoader? _createLoader() {
    try {
      return rive.FileLoader.fromAsset(
        "assets/wizard_ducky.riv",
        riveFactory: rive.Factory.flutter,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  void didUpdateWidget(WizardDuckyWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isDone != widget.isDone) {
      _applyDone();
    }
  }

  void _applyDone() {
    _viewModel?.boolean(_doneProperty)?.value = widget.isDone;
  }

  @override
  void dispose() {
    _viewModel?.dispose();
    _loader?.dispose();
    for (final image in _cardImages.values) {
      image.dispose();
    }
    unawaited(_nextImage?.then((image) => image?.dispose()));
    super.dispose();
  }

  Future<void> _loadPhotos() async {
    try {
      final albums = await PhotoManager.getAssetPathList(
        onlyAll: true,
        type: RequestType.image,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate)],
        ),
      );
      if (albums.isEmpty) return;
      final photos = await albums.first.getAssetListRange(
        start: 0,
        end: _photoPoolSize,
      );
      if (!mounted || photos.isEmpty) return;
      _photos = photos;
      await _fillCards();
    } catch (e, s) {
      _logger.warning("Failed to load photos for the animation", e, s);
    }
  }

  void _onLoaded(rive.RiveLoaded state) {
    final viewModel = state.file.viewModelByName(_viewModelName);
    final instance = viewModel?.createDefaultInstance();
    viewModel?.dispose();
    if (instance == null) {
      _logger.warning("The animation has no $_viewModelName view model");
      return;
    }
    state.controller.dataBind(rive.DataBind.byInstance(instance));
    _viewModel = instance;
    _applyDone();
    state.controller.stateMachine.addEventListener(_onRiveEvent);
    unawaited(_fillCards());
  }

  void _onRiveEvent(rive.Event event) {
    if (!event.name.startsWith(_swapEventPrefix)) return;
    final card =
        event.numberProperty("card")?.value.toInt() ??
        int.tryParse(event.name.substring(_swapEventPrefix.length));
    if (card != null) {
      unawaited(_showNextPhoto(card));
    }
  }

  Future<void> _fillCards() async {
    if (_viewModel == null || _photos.isEmpty || _hasFilledCards) {
      return;
    }
    _hasFilledCards = true;
    for (var card = 1; card <= _cardCount; card++) {
      await _showNextPhoto(card);
    }
  }

  Future<void> _showNextPhoto(int card) async {
    if (!mounted || _photos.isEmpty) return;
    final image = await _takeNextImage();
    if (image == null) return;
    final property = mounted ? _viewModel?.image("photo$card") : null;
    if (property == null) {
      image.dispose();
      return;
    }
    property.value = image;
    _cardImages.remove(card)?.dispose();
    _cardImages[card] = image;
  }

  Future<rive.RenderImage?> _takeNextImage() {
    final next = _nextImage ?? _decodeNextPhoto();
    _nextImage = _decodeNextPhoto();
    return next;
  }

  Future<rive.RenderImage?> _decodeNextPhoto() async {
    final photo = _photos[_nextPhotoIndex++ % _photos.length];
    try {
      final bytes = await photo.thumbnailDataWithSize(_thumbnailSize);
      if (bytes == null) return null;
      return await rive.Factory.flutter.decodeImage(bytes);
    } catch (e, s) {
      _logger.warning("Failed to decode a photo for the animation", e, s);
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final loader = _loader;
    return Center(
      child: AspectRatio(
        aspectRatio: WizardDuckyWidget.width / WizardDuckyWidget.height,
        child: loader == null
            ? const SizedBox.shrink()
            : ExcludeSemantics(
                child: RepaintBoundary(
                  child: rive.RiveWidgetBuilder(
                    fileLoader: loader,
                    artboardSelector: const rive.ArtboardNamed("Wizard Ducky"),
                    stateMachineSelector: const rive.StateMachineNamed(
                      "State Machine 1",
                    ),
                    onLoaded: _onLoaded,
                    builder: (context, state) {
                      if (state is rive.RiveLoaded) {
                        return rive.RiveWidget(
                          controller: state.controller,
                          fit: rive.Fit.cover,
                          alignment: _artAlignment,
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ),
      ),
    );
  }
}
