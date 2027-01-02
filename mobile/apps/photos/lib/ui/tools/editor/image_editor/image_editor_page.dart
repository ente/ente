import "dart:async";
import "dart:math";
import 'dart:ui' as ui show Image, ImageByteFormat;

import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:flutter_image_compress/flutter_image_compress.dart";
import 'package:image/image.dart' as img;
import "package:logging/logging.dart";
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/local_photos_updated_event.dart";
import 'package:photos/models/file/file.dart' as ente;
import "package:photos/models/location/location.dart";
import "package:photos/module/metadata/local_file.dart";
import "package:photos/services/sync/sync_service.dart";
import "package:photos/ui/common/photo_library_add_permission.dart";
import "package:photos/ui/components/action_sheet_widget.dart";
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_app_bar.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_constants.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_crop_rotate.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_filter_bar.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_layer_selection.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_main_bottom_bar.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_paint_bar.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_text_bar.dart";
import "package:photos/ui/tools/editor/image_editor/image_editor_tune_bar.dart";
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/image_util.dart";
import "package:photos/utils/lossless_edits.dart";
import 'package:pro_image_editor/features/crop_rotate_editor/utils/crop_aspect_ratios.dart';
import 'package:pro_image_editor/pro_image_editor.dart';

class ImageEditorPage extends StatefulWidget {
  final ente.EnteFile originalFile;
  final Uint8List imageBytes;
  final Size? imageSize;
  final DetailPageConfiguration detailPageConfig;

  const ImageEditorPage({
    super.key,
    required this.imageBytes,
    required this.originalFile,
    required this.detailPageConfig,
    this.imageSize,
  });

  @override
  State<ImageEditorPage> createState() => _ImageEditorPageState();
}

class _ImageEditorPageState extends State<ImageEditorPage>
    with SingleTickerProviderStateMixin {
  final _mainEditorBarKey = GlobalKey<ImageEditorMainBottomBarState>();
  final editorKey = GlobalKey<ProImageEditorState>();
  final _imageReady = Completer<void>();
  Size? _imageSize;
  bool _isApplyingImageSize = false;
  late final _layerDoubleTap = ImageEditorLayerDoubleTap(
    () => editorKey.currentState,
  );
  final _layerScaleRotate = ImageEditorLayerScaleRotate();
  late final _straightenGrid = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );
  SubEditor? _activeSubEditor;
  final _logger = Logger("ImageEditor");

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _imageReady.isCompleted) return;
      _imageSize = widget.imageSize;
      _applyImageSize();
    });
  }

  void _applyImageSize() {
    final editor = editorKey.currentState;
    final imageSize = _imageSize;
    if (editor == null || imageSize == null) return;
    final sizes = editor.sizesManager;
    final screenSize = Size(sizes.lastScreenSize.width, sizes.bodySize.height);
    if (screenSize.isEmpty) return;
    final configs = editor.stateManager.transformConfigs;
    _isApplyingImageSize = true;
    unawaited(
      editor
          .decodeImage(
            configs,
            imageEditorImageInfos(imageSize, screenSize, configs),
          )
          .whenComplete(() => _isApplyingImageSize = false),
    );
  }

  Future<Uint8List> compressImage(Uint8List bytes) async {
    final ui.Image decodedResult = await decodeImageFromList(bytes);
    var result = await FlutterImageCompress.compressWithList(
      bytes,
      minWidth: decodedResult.width,
      minHeight: decodedResult.height,
      quality: 95,
      format: CompressFormat.jpeg,
    );
    try {
      final image = img.decodePng(bytes);
      if (image != null) {
        await copyEXIF(widget.originalFile, image, copyRenderingFields: false);
        result = img.encodeJpg(image, quality: 95);
      }
    } catch (e, s) {
      _logger.warning("Image Editor: copyEXIF failed", e, s);
    }
    return result;
  }

  Future<void> saveImage(ProImageEditorState editorState) async {
    if (!await ensurePhotoLibraryAddPermission(context)) return;
    if (!mounted) return;

    final l10n = context.strings;
    final dialog = createProgressDialog(context, l10n.saving);
    await dialog.show();

    bool hasStoppedChangeNotify = false;

    try {
      final losslessTransform = getLosslessTransform(editorState);
      final losslessBytes = losslessTransform == null
          ? null
          : await tryTransformFileLossless(
              widget.originalFile,
              losslessTransform,
            );
      final bytes =
          losslessBytes ??
          await compressImage(await editorState.captureEditorImage());

      final fileName =
          path.basenameWithoutExtension(widget.originalFile.title!) +
          "_edited_" +
          DateTime.now().microsecondsSinceEpoch.toString() +
          ".JPEG";
      // Insert into FilesDB before asset-change notifications resume.
      await PhotoManager.stopChangeNotify();
      hasStoppedChangeNotify = true;
      final AssetEntity newAsset = await (PhotoManager.editor.saveImage(
        bytes,
        filename: fileName,
      ));
      final newFile = fileFromAsset(
        widget.originalFile.deviceFolder ?? '',
        newAsset,
      );

      newFile.creationTime = widget.originalFile.creationTime;
      newFile.collectionID = widget.originalFile.collectionID;
      newFile.location = widget.originalFile.location;
      if (!newFile.hasLocation && widget.originalFile.localID != null) {
        final assetEntity = await widget.originalFile.getAsset;
        if (assetEntity != null) {
          final latLong = await assetEntity.latlngAsync();
          newFile.location = Location(
            latitude: latLong?.latitude,
            longitude: latLong?.longitude,
          );
        }
      }
      newFile.generatedID = await FilesDB.instance.insertAndGetId(newFile);
      Bus.instance.fire(LocalPhotosUpdatedEvent([newFile], source: "editSave"));
      unawaited(SyncService.instance.sync());
      if (!mounted) {
        await dialog.hide();
        return;
      }
      showShortToast(context, l10n.editsSaved);
      _logger.info("Original file " + widget.originalFile.toString());
      _logger.info("Saved edits to file " + newFile.toString());
      final files = List<ente.EnteFile>.of(widget.detailPageConfig.files);

      int selectionIndex = files.indexWhere(
        (file) => file.generatedID == newFile.generatedID,
      );
      if (selectionIndex == -1) {
        final fallbackIndex = min(
          max(widget.detailPageConfig.selectedIndex, 0),
          files.length,
        );
        final originalIndex = widget.originalFile.generatedID == null
            ? -1
            : files.indexWhere(
                (file) => file.generatedID == widget.originalFile.generatedID,
              );
        selectionIndex = originalIndex == -1 ? fallbackIndex : originalIndex;
        files.insert(selectionIndex, newFile);
      }
      await dialog.hide();
      if (!mounted) return;
      replacePage(
        context,
        DetailPage(
          widget.detailPageConfig.copyWith(
            files: files,
            selectedIndex: min(selectionIndex, files.length - 1),
          ),
        ),
      );
    } catch (e, s) {
      await dialog.hide();
      if (mounted) {
        showToast(context, l10n.oopsCouldNotSaveEdits);
      }
      _logger.severe("Failed to save image edits", e, s);
    } finally {
      if (hasStoppedChangeNotify) {
        await PhotoManager.startChangeNotify();
      }
    }
  }

  Future<bool> _confirmDiscardEdits(BuildContext context) async {
    final l10n = context.strings;
    final actionResult = await showActionSheet(
      context: context,
      title: l10n.discardEditsQuestion,
      buttons: [
        ButtonWidget(
          labelText: l10n.yesDiscardChanges,
          buttonType: ButtonType.critical,
          buttonSize: ButtonSize.large,
          shouldStickToDarkTheme: true,
          buttonAction: ButtonAction.first,
          isInAlert: true,
        ),
        ButtonWidget(
          labelText: l10n.no,
          buttonType: ButtonType.secondary,
          buttonSize: ButtonSize.large,
          buttonAction: ButtonAction.second,
          shouldStickToDarkTheme: true,
          isInAlert: true,
        ),
      ],
      body: l10n.doYouWantToDiscardTheEditsYouHaveMade,
      actionSheetType: ActionSheetType.defaultActionSheet,
    );
    return actionResult?.action == ButtonAction.first;
  }

  Future<void> _showExitConfirmationDialog(BuildContext context) async {
    if (await _confirmDiscardEdits(context) && context.mounted) {
      replacePage(context, DetailPage(widget.detailPageConfig));
    }
  }

  Future<void> _showSubEditorDiscardDialog(BuildContext context) async {
    if (await _confirmDiscardEdits(context) && context.mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _straightenGrid.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLightMode = Theme.of(context).brightness == Brightness.light;
    final colors = context.componentColors;
    final actionTextStyle = TextStyles.large.copyWith(color: colors.textBase);
    final editorUiOverlayStyle =
        (isLightMode ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light)
            .copyWith(
              systemNavigationBarContrastEnforced: true,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: isLightMode
                  ? Brightness.dark
                  : Brightness.light,
            );
    final tuneI18n = I18nTuneEditor(
      brightness: context.strings.imageEditorBrightness,
      contrast: context.strings.imageEditorContrast,
      saturation: context.strings.imageEditorSaturation,
      exposure: context.strings.imageEditorExposure,
      hue: context.strings.imageEditorHue,
      temperature: context.strings.imageEditorTemperature,
      tint: context.strings.imageEditorTint,
      fade: context.strings.imageEditorFade,
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        editorKey.currentState?.isPopScopeDisabled = true;
        _showExitConfirmationDialog(context);
      },
      child: Scaffold(
        extendBodyBehindAppBar: true,
        resizeToAvoidBottomInset: false,
        backgroundColor: colors.backgroundBase,
        body: Listener(
          onPointerDown: _layerDoubleTap.onPointerDown,
          onPointerMove: _layerDoubleTap.onPointerMove,
          onPointerUp: _layerDoubleTap.onPointerUp,
          onPointerCancel: _layerDoubleTap.onPointerCancel,
          child: ProImageEditor.memory(
            key: editorKey,
            widget.imageBytes,
            callbacks: ProImageEditorCallbacks(
              cropRotateEditorCallbacks: CropRotateEditorCallbacks(
                onKeyboardEvent: (event) => imageEditorHandleCropUndoKey(
                  event,
                  editorKey.currentState?.cropRotateEditor.currentState,
                ),
              ),
              onCloseEditor: (mode) {
                if (mode != EditorMode.main) {
                  _showSubEditorDiscardDialog(context);
                  return;
                }
                editorKey.currentState?.isPopScopeDisabled = true;
                _showExitConfirmationDialog(context);
              },
              mainEditorCallbacks: MainEditorCallbacks(
                onImageDecoded: () {
                  if (!_imageReady.isCompleted) _imageReady.complete();
                  if (!_isApplyingImageSize) _applyImageSize();
                },
                onOpenSubEditor: (editor) => _activeSubEditor = editor,
                onLayerTapDown: _layerDoubleTap.onLayerDown,
                onLayerTapUp: _layerDoubleTap.onLayerUp,
                onScaleStart: _layerScaleRotate.onScaleStart,
                onCreateTextLayer: () =>
                    imageEditorCreateTextLayer(() => editorKey.currentState),
                onEndCloseSubEditor: (editor) {
                  if (editor == SubEditor.paint) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      editorKey.currentState?.unselectAllLayers();
                    });
                  }
                },
                onStartCloseSubEditor: (value) {
                  if (value == SubEditor.cropRotate) _straightenGrid.reset();
                  _mainEditorBarKey.currentState?.setState(() {});
                },
                onPopInvoked: (didPop, result) {
                  editorKey.currentState?.isPopScopeDisabled = false;
                },
              ),
            ),
            configs: ProImageEditorConfigs(
              i18n: I18n(
                textEditor: I18nTextEditor(
                  inputHintText: context.strings.imageEditorEnterText,
                  bottomNavigationBarText: context.strings.imageEditorText,
                  back: context.strings.cancel,
                  done: context.strings.done,
                  textAlign: context.strings.align,
                  backgroundMode: context.strings.background,
                ),
                tuneEditor: tuneI18n,
              ),
              imageGeneration: const ImageGenerationConfigs(
                jpegQuality: 100,
                enableIsolateGeneration: true,
                captureImageByteFormat: ui.ImageByteFormat.rawStraightRgba,
                outputFormat: OutputFormat.png,
                pngLevel: 0,
              ),
              layerInteraction: imageEditorLayerInteractionConfigs(
                context,
                () => editorKey.currentState,
                _layerScaleRotate,
              ),
              theme: ThemeData(
                scaffoldBackgroundColor: colors.backgroundBase,
                appBarTheme: AppBarTheme(
                  titleTextStyle: actionTextStyle,
                  backgroundColor: colors.backgroundBase,
                ),
                bottomAppBarTheme: BottomAppBarThemeData(
                  color: colors.backgroundBase,
                ),
                brightness: isLightMode ? Brightness.light : Brightness.dark,
              ),
              mainEditor: MainEditorConfigs(
                enableZoom: true,
                tools: const [
                  SubEditorMode.cropRotate,
                  SubEditorMode.filter,
                  SubEditorMode.tune,
                  SubEditorMode.paint,
                  SubEditorMode.text,
                  SubEditorMode.emoji,
                ],
                style: MainEditorStyle(
                  subEditorPage: imageEditorSubEditorPageStyle(
                    () => _activeSubEditor,
                  ),
                  uiOverlayStyle: editorUiOverlayStyle,
                  appBarBackground: colors.backgroundBase,
                  background: colors.backgroundBase,
                  bottomBarBackground: colors.backgroundBase,
                ),
                widgets: MainEditorWidgets(
                  removeLayerArea: (removeAreaKey, _, _, _) =>
                      SizedBox.shrink(key: removeAreaKey),
                  appBar: (editor, rebuildStream) {
                    return ReactiveAppbar(
                      builder: (context) {
                        return ImageEditorAppBar(
                          enableRedo: editor.canRedo,
                          enableUndo: editor.canUndo,
                          key: const Key('image_editor_app_bar'),
                          redo: () => editor.redoAction(),
                          undo: () => editor.undoAction(),
                          configs: editor.configs,
                          done: () async {
                            await saveImage(editorKey.currentState!);
                          },
                          close: () {
                            _showExitConfirmationDialog(context);
                          },
                          isMainEditor: true,
                        );
                      },
                      stream: rebuildStream,
                    );
                  },
                  bottomBar: (editor, rebuildStream, key) => ReactiveWidget(
                    key: key,
                    builder: (context) {
                      return ImageEditorMainBottomBar(
                        key: _mainEditorBarKey,
                        editor: editor,
                        imageReady: _imageReady.future,
                        configs: editor.configs,
                        callbacks: editor.callbacks,
                      );
                    },
                    stream: rebuildStream,
                  ),
                ),
              ),
              paintEditor: PaintEditorConfigs(
                style: PaintEditorStyle(
                  initialColor: const Color(0xFF00FFFF),
                  background: colors.backgroundBase,
                  uiOverlayStyle: editorUiOverlayStyle,
                ),
                widgets: PaintEditorWidgets(
                  appBar: (editor, rebuildStream) {
                    return ReactiveAppbar(
                      builder: (context) {
                        return ImageEditorAppBar(
                          enableRedo: editor.canRedo,
                          enableUndo: editor.canUndo,
                          key: const Key('image_editor_app_bar'),
                          redo: () => editor.redoAction(),
                          undo: () => editor.undoAction(),
                          configs: editor.configs,
                          done: () => editor.done(),
                          close: () => editor.close(),
                        );
                      },
                      stream: rebuildStream,
                    );
                  },
                  colorPicker:
                      (paintEditor, rebuildStream, currentColor, setColor) =>
                          null,
                  bottomBar: (editorState, rebuildStream) {
                    return ReactiveWidget(
                      builder: (context) {
                        return ImageEditorPaintBar(
                          configs: editorState.configs,
                          callbacks: editorState.callbacks,
                          editor: editorState,
                          i18nColor: 'Color',
                        );
                      },
                      stream: rebuildStream,
                    );
                  },
                ),
              ),
              textEditor: imageEditorTextConfigs(context),
              cropRotateEditor: CropRotateEditorConfigs(
                initAspectRatio: CropAspectRatios.original,
                rotateDirection: RotateDirection.right,
                style: CropRotateEditorStyle(
                  background: colors.backgroundBase,
                  cropCornerColor: colors.primary,
                  helperLineColor: colors.specialWhite,
                  helperLineWidth: 0.75,
                  uiOverlayStyle: editorUiOverlayStyle,
                ),
                widgets: CropRotateEditorWidgets(
                  bodyItems: (editor, stream) => [
                    ReactiveWidget(
                      stream: stream,
                      builder: (context) => Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            foregroundPainter: StraightenGridPainter(
                              editor,
                              context,
                              _straightenGrid,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  appBar: (editor, rebuildStream) {
                    return ReactiveAppbar(
                      builder: (context) {
                        return ImageEditorAppBar(
                          key: const Key('image_editor_app_bar'),
                          configs: editor.configs,
                          done: () => editor.done(),
                          close: () => editor.close(),
                          enableRedo: editor.canRedo,
                          enableUndo: editor.canUndo,
                          redo: () => editor.redoAction(),
                          undo: () => imageEditorUndoCrop(editor),
                        );
                      },
                      stream: rebuildStream,
                    );
                  },
                  bottomBar: (cropRotateEditor, rebuildStream) =>
                      ReactiveWidget(
                        stream: rebuildStream,
                        builder: (_) => ImageEditorCropRotateBar(
                          configs: cropRotateEditor.configs,
                          callbacks: cropRotateEditor.callbacks,
                          editor: cropRotateEditor,
                          straightenGrid: _straightenGrid,
                        ),
                      ),
                ),
              ),
              filterEditor: FilterEditorConfigs(
                fadeInUpDuration: fadeInDuration,
                fadeInUpStaggerDelayDuration: fadeInDelay,
                filterList: filterList,
                style: FilterEditorStyle(
                  background: colors.backgroundBase,
                  uiOverlayStyle: editorUiOverlayStyle,
                ),
                widgets: FilterEditorWidgets(
                  slider:
                      (
                        editorState,
                        rebuildStream,
                        value,
                        onChanged,
                        onChangeEnd,
                      ) => ReactiveWidget(
                        builder: (context) {
                          return const SizedBox.shrink();
                        },
                        stream: rebuildStream,
                      ),
                  filterButton:
                      (
                        filter,
                        isSelected,
                        scaleFactor,
                        onSelectFilter,
                        editorImage,
                        filterKey,
                      ) {
                        return ImageEditorFilterBar(
                          filterModel: filter,
                          isSelected: isSelected,
                          onSelectFilter: () {
                            onSelectFilter.call();
                            editorKey.currentState?.setState(() {});
                          },
                          editorImage: editorImage,
                          filterKey: filterKey,
                        );
                      },
                  appBar: (editor, rebuildStream) {
                    return ReactiveAppbar(
                      builder: (context) {
                        return ImageEditorAppBar(
                          key: const Key('image_editor_app_bar'),
                          configs: editor.configs,
                          done: () => editor.done(),
                          close: () => editor.close(),
                        );
                      },
                      stream: rebuildStream,
                    );
                  },
                ),
              ),
              tuneEditor: TuneEditorConfigs(
                style: TuneEditorStyle(
                  background: colors.backgroundBase,
                  uiOverlayStyle: editorUiOverlayStyle,
                ),
                widgets: TuneEditorWidgets(
                  appBar: (editor, rebuildStream) {
                    return ReactiveAppbar(
                      builder: (context) {
                        return ImageEditorAppBar(
                          enableRedo: editor.canRedo,
                          enableUndo: editor.canUndo,
                          key: const Key('image_editor_app_bar'),
                          redo: () => editor.redo(),
                          undo: () => editor.undo(),
                          configs: editor.configs,
                          done: () => editor.done(),
                          close: () => editor.close(),
                        );
                      },
                      stream: rebuildStream,
                    );
                  },
                  bottomBar: (editorState, rebuildStream) {
                    return ReactiveWidget(
                      builder: (context) {
                        return ImageEditorTuneBar(
                          configs: editorState.configs,
                          callbacks: editorState.callbacks,
                          editor: editorState,
                        );
                      },
                      stream: rebuildStream,
                    );
                  },
                ),
              ),
              blurEditor: const BlurEditorConfigs(),
              emojiEditor: EmojiEditorConfigs(
                checkPlatformCompatibility: true,
                style: EmojiEditorStyle(
                  bottomActionBarConfig: BottomActionBarConfig(
                    showSearchViewButton: true,
                    buttonColor: colors.backgroundBase,
                    buttonIconColor: colors.iconColor,
                    backgroundColor: colors.backgroundBase,
                  ),
                  backgroundColor: colors.backgroundBase,
                ),
              ),
              stickerEditor: StickerEditorConfigs(
                builder: (setLayer, scrollController) {
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
