import 'dart:async';
import 'dart:io';

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import 'package:ente_pure_utils/ente_pure_utils.dart';
import "package:ente_strings/ente_strings.dart";
import "package:local_auth/local_auth.dart";
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/core/configuration.dart';
import "package:photos/core/constants.dart";
import 'package:photos/core/event_bus.dart';
import "package:photos/db/device_files_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/collection_meta_event.dart";
import "package:photos/events/guest_view_event.dart";
import "package:photos/events/magic_sort_change_event.dart";
import 'package:photos/events/subscription_purchased_event.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/models/device_collection.dart';
import "package:photos/models/file/file.dart";
import 'package:photos/models/freeable_space_info.dart';
import 'package:photos/models/gallery_type.dart';
import "package:photos/models/metadata/common_keys.dart";
import 'package:photos/models/selected_files.dart';
import 'package:photos/module/download/gallery.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/collections_service.dart';
import "package:photos/services/files_service.dart";
import "package:photos/services/review_service.dart";
import "package:photos/states/location_screen_state.dart";
import "package:photos/theme/ente_theme.dart";
import 'package:photos/ui/actions/collection/collection_sharing_actions.dart';
import "package:photos/ui/cast/cast.dart";
import "package:photos/ui/collections/album/smart_album_people.dart";
import "package:photos/ui/common/photo_library_add_permission.dart";
import "package:photos/ui/common/web_page.dart";
import 'package:photos/ui/components/action_sheet_widget.dart';
import 'package:photos/ui/components/buttons/button_widget.dart';
import 'package:photos/ui/components/models/button_type.dart';
import "package:photos/ui/map/map_screen.dart";
import 'package:photos/ui/notification/toast.dart';
import 'package:photos/ui/sharing/album_participants_page.dart';
import "package:photos/ui/sharing/manage_links_widget.dart";
import 'package:photos/ui/sharing/moderation/review_uploads_page.dart';
import 'package:photos/ui/sharing/share_collection_page.dart';
import "package:photos/ui/sharing/share_components.dart";
import 'package:photos/ui/tools/free_space_page.dart';
import "package:photos/ui/viewer/album_slideshow/album_slideshow.dart";
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/ui/viewer/gallery/component/album_cover_app_bar.dart";
import "package:photos/ui/viewer/gallery/component/album_description_header.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_actions.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_config.dart";
import "package:photos/ui/viewer/gallery/hooks/add_photos_sheet.dart";
import "package:photos/ui/viewer/gallery/hooks/album_sort_sheet.dart";
import "package:photos/ui/viewer/gallery/hooks/edit_album_details_sheet.dart";
import "package:photos/ui/viewer/gallery/state/gallery_context_state.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/inherited_search_filter_data.dart";
import "package:photos/ui/viewer/hierarchical_search/app_bar_filter_chips.dart";
import "package:photos/ui/viewer/location/edit_location_sheet.dart";
import "package:photos/ui/viewer/photobook/photobook_button_stars.dart";
import "package:photos/ui/viewer/photobook/photobook_sheet.dart";
import 'package:photos/utils/dialog_util.dart';
import "package:photos/utils/file_sort_util.dart";
import 'package:photos/utils/magic_util.dart';

class GalleryAppBarWidget extends StatefulWidget {
  static const double toolbarHeight = kToolbarHeight;
  static const double _sliverExpandedHeight = 92.0;

  static Color backgroundColor(BuildContext context) {
    return getEnteColorScheme(context).backgroundColour;
  }

  static GalleryAppBarConfig sliverConfig(
    GalleryType type,
    String? title,
    SelectedFiles selectedFiles, {
    String? subtitle,
    DeviceCollection? deviceCollection,
    bool? isDeviceFolderBackedUp,
    Future<void> Function()? onDisableDeviceFolderBackup,
    Collection? collection,
    EnteFile? cover,
    Widget? coverWidget,
    List<Widget> Function({required bool onCover, Color? foregroundColor})?
    actionsBuilder,
    String? coverHeroTag,
    Key? coverAppBarKey,
    List<EnteFile>? files,
    MagicSortType magicSortType = MagicSortType.mostRelevant,
    PreferredSizeWidget? bottom,
    bool showOverflowMenu = true,
    bool showPlaceMap = false,
  }) {
    assert(
      cover == null ||
          collection != null ||
          deviceCollection != null ||
          files != null,
    );
    return GalleryAppBarConfig(
      extendBodyForCollapse:
          (cover != null || coverWidget != null) && bottom == null,
      sliverBuilder: (_) => GalleryAppBarWidget._(
        type,
        title,
        selectedFiles,
        subtitle: subtitle,
        deviceCollection: deviceCollection,
        isDeviceFolderBackedUp: isDeviceFolderBackedUp,
        onDisableDeviceFolderBackup: onDisableDeviceFolderBackup,
        collection: collection,
        cover: cover,
        coverWidget: coverWidget,
        actionsBuilder: actionsBuilder,
        coverHeroTag: coverHeroTag,
        coverAppBarKey: coverAppBarKey,
        files: files,
        magicSortType: magicSortType,
        bottom: bottom,
        showOverflowMenu: showOverflowMenu,
        showPlaceMap: showPlaceMap,
      ),
      geometryBuilder: (context) => _resolveSliverGeometry(
        context,
        subtitle: subtitle,
        description: collection?.displayDescription,
        bottomHeight: bottom?.preferredSize.height,
        hasCover: cover != null || coverWidget != null,
      ),
    );
  }

  static HeaderAppBarGeometry _resolveSliverGeometry(
    BuildContext context, {
    String? subtitle,
    String? description,
    double? bottomHeight,
    required bool hasCover,
  }) {
    final inheritedSearchFilterData = InheritedSearchFilterData.maybeOf(
      context,
    );
    final isHierarchicalSearchable =
        inheritedSearchFilterData?.isHierarchicalSearchable ?? false;
    final hasCustomBottom = bottomHeight != null;
    bottomHeight ??= isHierarchicalSearchable
        ? AppBarFilterChips.preferredHeight(context)
        : 0.0;
    final isSearching =
        isHierarchicalSearchable &&
        (inheritedSearchFilterData
                ?.searchFilterDataProvider
                ?.isSearchingNotifier
                .value ??
            false);
    if (_usesCoverHeader(
      hasCover: hasCover,
      hasCustomBottom: hasCustomBottom,
      isSearching: isSearching,
    )) {
      return AlbumCoverAppBar.resolveGeometry(
        context,
        collapsedHeight: toolbarHeight,
        bottomHeight: bottomHeight,
      );
    }
    final collapsibleBottomHeight = hasCustomBottom
        ? 0.0
        : AlbumDescriptionHeader.preferredHeight(context, description);
    return SliverAppBarComponent.resolveGeometry(
      context,
      subtitle: subtitle,
      expandedHeight: _sliverExpandedHeight,
      collapsedHeight: toolbarHeight,
      titleBuilderHeight: null,
      bottomHeight: bottomHeight,
      collapsibleBottomHeight: collapsibleBottomHeight,
    );
  }

  static bool _usesCoverHeader({
    required bool hasCover,
    required bool hasCustomBottom,
    required bool isSearching,
  }) => hasCover && !hasCustomBottom && !isSearching;

  final GalleryType type;
  final String? title;
  final String? subtitle;
  final SelectedFiles selectedFiles;
  final DeviceCollection? deviceCollection;
  final bool? isDeviceFolderBackedUp;
  final Future<void> Function()? onDisableDeviceFolderBackup;
  final Collection? collection;
  final EnteFile? cover;
  final Widget? coverWidget;
  final List<Widget> Function({required bool onCover, Color? foregroundColor})?
  actionsBuilder;
  final String? coverHeroTag;
  final Key? coverAppBarKey;
  final List<EnteFile>? files;
  final MagicSortType magicSortType;
  final PreferredSizeWidget? bottom;
  final bool showOverflowMenu;
  final bool showPlaceMap;

  const GalleryAppBarWidget._(
    this.type,
    this.title,
    this.selectedFiles, {
    this.subtitle,
    this.deviceCollection,
    this.isDeviceFolderBackedUp,
    this.onDisableDeviceFolderBackup,
    this.collection,
    this.cover,
    this.coverWidget,
    this.actionsBuilder,
    this.coverHeroTag,
    this.coverAppBarKey,
    this.files,
    required this.magicSortType,
    this.bottom,
    required this.showOverflowMenu,
    required this.showPlaceMap,
  });

  @override
  State<GalleryAppBarWidget> createState() => _GalleryAppBarWidgetState();
}

enum AlbumPopupAction {
  editDetails,
  convertToAlbum,
  delete,
  map,
  ownedArchive,
  sharedArchive,
  ownedHide,
  sharedHide,
  castAlbum,
  albumSlideshow,
  autoAddPhotos,
  sort,
  leave,
  freeUpSpace,
  disableBackup,
  addPhotos,
  pinAlbum,
  shareePinAlbum,
  removeLink,
  cleanUncategorized,
  downloadAlbum,
  editLocation,
  deleteLocation,
  galleryGuestView,
  makePhotobook,
}

class _GalleryAppBarWidgetState extends State<GalleryAppBarWidget> {
  final _logger = Logger("GalleryAppBar");
  late StreamSubscription _userAuthEventSubscription;
  late StreamSubscription<CollectionMetaEvent> _collectionMetaEventSubscription;
  late Function() _selectedFilesListener;
  late String _appBarTitle;
  late CollectionActions collectionActions;
  bool isQuickLink = false;
  late GalleryType galleryType;

  bool _isICloudSharedAlbum = false;
  @override
  void initState() {
    super.initState();
    _selectedFilesListener = () {
      setState(() {});
    };
    collectionActions = CollectionActions(CollectionsService.instance);
    widget.selectedFiles.addListener(_selectedFilesListener);
    _userAuthEventSubscription = Bus.instance
        .on<SubscriptionPurchasedEvent>()
        .listen((event) {
          setState(() {});
        });
    _collectionMetaEventSubscription = Bus.instance
        .on<CollectionMetaEvent>()
        .where(
          (event) =>
              event.id == widget.collection?.id &&
              event.type == CollectionMetaEventType.autoAddPeople,
        )
        .listen(stateRefresh);

    _appBarTitle = widget.title ?? "";
    galleryType = widget.type;
    _checkIfICloudSharedAlbum();
  }

  Future<void> _checkIfICloudSharedAlbum() async {
    if (!Platform.isIOS ||
        widget.type != GalleryType.localFolder ||
        widget.deviceCollection == null) {
      return;
    }
    final sharedPathIDs = await FilesService.instance
        .getICloudSharedAlbumPathIDs();
    if (mounted && sharedPathIDs.contains(widget.deviceCollection!.id)) {
      setState(() {
        _isICloudSharedAlbum = true;
      });
    }
  }

  @override
  void didUpdateWidget(covariant GalleryAppBarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) {
      _appBarTitle = widget.title ?? "";
    }
  }

  @override
  void dispose() {
    _userAuthEventSubscription.cancel();
    _collectionMetaEventSubscription.cancel();
    widget.selectedFiles.removeListener(_selectedFilesListener);
    super.dispose();
  }

  void stateRefresh(dynamic event) {
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final inheritedSearchFilterData = InheritedSearchFilterData.maybeOf(
      context,
    );
    final isHierarchicalSearchable =
        inheritedSearchFilterData?.isHierarchicalSearchable ?? false;

    if (galleryType == GalleryType.homepage) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    if (widget.bottom != null || !isHierarchicalSearchable) {
      return _buildHeader(bottom: widget.bottom);
    }

    return ValueListenableBuilder(
      valueListenable: inheritedSearchFilterData!
          .searchFilterDataProvider!
          .isSearchingNotifier,
      child: PreferredSize(
        preferredSize: Size.fromHeight(
          AppBarFilterChips.preferredHeight(context),
        ),
        child: AppBarFilterChips(
          animateRecommendations:
              widget.cover != null || widget.coverWidget != null,
        ),
      ),
      builder: (context, isSearching, child) => _buildHeader(
        bottom: child as PreferredSizeWidget,
        isSearching: isSearching,
      ),
    );
  }

  Widget _buildHeader({PreferredSizeWidget? bottom, bool isSearching = false}) {
    if (GalleryAppBarWidget._usesCoverHeader(
      hasCover: widget.cover != null || widget.coverWidget != null,
      hasCustomBottom: widget.bottom != null,
      isSearching: isSearching,
    )) {
      return _albumCoverAppBar(bottom: bottom);
    }
    return _GallerySliverAppBar(
      title: _appBarTitle,
      subtitle: widget.subtitle,
      actions: isSearching
          ? const []
          : _getDefaultActions(context, onCover: false),
      bottom: bottom,
      collapsibleBottom: widget.bottom == null
          ? AlbumDescriptionHeader.maybeOf(
              context,
              widget.collection?.displayDescription,
            )
          : null,
    );
  }

  VoidCallback? _photobookAction(BuildContext context) {
    final collection = widget.collection;
    if (!flagService.photobook ||
        collection == null ||
        (galleryType != GalleryType.ownedCollection &&
            galleryType != GalleryType.sharedCollection &&
            galleryType != GalleryType.favorite) ||
        collection.isHidden() ||
        collection.isArchived() ||
        GalleryContextState.of(context)?.allFilesLoaded != true) {
      return null;
    }
    final origin = endpointConfig.photobookOrigin;
    if (origin == null) return null;
    final files = GalleryFilesState.of(context).galleryFiles;
    if (files.isEmpty) return null;
    return () {
      if (!localSettings.hasOpenedPhotobook) {
        unawaited(localSettings.markPhotobookOpened());
        setState(() {});
      }
      unawaited(showPhotobookSheet(context, collection, origin, files));
    };
  }

  Widget _photobookButton(Widget button) => localSettings.hasOpenedPhotobook
      ? button
      : PhotobookButtonStars(child: button);

  Widget _albumCoverAppBar({PreferredSizeWidget? bottom}) {
    final strings = context.strings;
    return AlbumCoverAppBar(
      key: widget.coverAppBarKey,
      collection: widget.collection,
      cover: widget.cover,
      coverWidget: widget.coverWidget,
      subtitle: widget.subtitle,
      heroTag: widget.coverHeroTag,
      title: _appBarTitle,
      backgroundColor: GalleryAppBarWidget.backgroundColor(context),
      collapsedHeight: GalleryAppBarWidget.toolbarHeight,
      bottom: bottom,
      actionsBuilder: (foregroundColor) => _getDefaultActions(
        context,
        onCover: true,
        foregroundColor: foregroundColor,
      ),
      coverActions: [
        if (widget.selectedFiles.files.isEmpty) ...[
          AlbumCoverActionButton(
            icon: HugeIcons.strokeRoundedPlay,
            tooltip: strings.slideshow,
            onTap: _startAlbumSlideshow,
          ),
          if (galleryType.showMap() || widget.showPlaceMap)
            AlbumCoverActionButton(
              icon: HugeIcons.strokeRoundedMapsLocation02,
              tooltip: strings.map,
              onTap: showOnMap,
            ),
          if (_photobookAction(context) case final open?)
            _photobookButton(
              AlbumCoverActionButton(
                icon: HugeIcons.strokeRoundedBookOpen01,
                tooltip: strings.makeAPhotobook,
                onTap: open,
              ),
            ),
        ],
      ],
    );
  }

  Future<void> _editAlbumDetails(BuildContext context) async {
    final collection = widget.collection;
    if (collection == null) {
      return;
    }

    await showEditAlbumDetailsSheet(
      context: context,
      collection: collection,
      onSave: (update) async {
        try {
          if (update.name != collection.displayName.trim()) {
            try {
              await CollectionsService.instance.rename(collection, update.name);
            } catch (_) {
              if (context.mounted) {
                showShortToast(context, context.strings.somethingWentWrong);
              }
              rethrow;
            }
            _appBarTitle = update.name;
          }
          if (update.description != (collection.displayDescription ?? "")) {
            if (!context.mounted) return;
            await changeAlbumDescription(
              context,
              collection,
              update.description,
            );
          }
          if (update.coverID != null) {
            if (!context.mounted) return;
            await changeCoverPhoto(context, collection, update.coverID!);
          }
        } finally {
          if (mounted) {
            setState(() {});
          }
        }
      },
    );
  }

  Future<void> _convertQuickLinkToAlbum(BuildContext context) async {
    final collection = widget.collection;
    if (collection == null || galleryType != GalleryType.quickLink) {
      return;
    }

    final result = await showTextInputDialog(
      context,
      title: context.strings.enterAlbumName,
      submitButtonLabel: context.strings.done,
      hintText: context.strings.enterAlbumName,
      alwaysShowSuccessState: true,
      initialValue: collection.displayName,
      textCapitalization: TextCapitalization.words,
      onSubmit: (text) async {
        final name = text.trim();
        if (name.isEmpty) {
          return;
        }

        await CollectionsService.instance.rename(collection, name);
        if (mounted) {
          _appBarTitle = name;
          galleryType = GalleryType.ownedCollection;
          isQuickLink = false;
          setState(() {});
        }
      },
    );
    if (result is Exception && context.mounted) {
      await showGenericErrorDialog(context: context, error: result);
    }
  }

  Future<dynamic> _leaveAlbum(BuildContext context) async {
    final actionResult = await showActionSheet(
      context: context,
      buttons: [
        ButtonWidget(
          buttonType: ButtonType.critical,
          isInAlert: true,
          shouldStickToDarkTheme: true,
          buttonAction: ButtonAction.first,
          shouldSurfaceExecutionStates: true,
          labelText: context.strings.leaveAlbum,
          onTap: () async {
            await CollectionsService.instance.leaveAlbum(widget.collection!);
          },
        ),
        ButtonWidget(
          buttonType: ButtonType.secondary,
          buttonAction: ButtonAction.cancel,
          isInAlert: true,
          shouldStickToDarkTheme: true,
          labelText: context.strings.cancel,
        ),
      ],
      title: context.strings.leaveSharedAlbum,
      body: context.strings.photosAddedByYouWillBeRemovedFromTheAlbum,
    );
    if (actionResult?.action != null && mounted) {
      if (actionResult!.action == ButtonAction.error) {
        if (!context.mounted) return null;
        await showGenericErrorDialog(
          context: context,
          error: actionResult.exception,
        );
      } else if (actionResult.action == ButtonAction.first) {
        if (!context.mounted) return null;
        Navigator.of(context).pop();
      }
    }
  }

  // TODO: Remove this duplicate flow when the new design opens the
  // free-up-space page directly and calculates there.
  Future<dynamic> _deleteBackedUpFiles(BuildContext context) async {
    final dialog = createProgressDialog(context, context.strings.calculating);
    await dialog.show();
    FreeableSpaceInfo status;
    try {
      status = await FilesService.instance.getFreeableSpaceInfo(
        pathID: widget.deviceCollection!.id,
      );
    } catch (e) {
      await dialog.hide();
      if (!context.mounted) return null;
      unawaited(showGenericErrorDialog(context: context, error: e));
      return;
    }

    await dialog.hide();
    if (status.localIDs.isEmpty) {
      if (!context.mounted) return null;
      await showErrorDialog(
        context,
        context.strings.allClear,
        context.strings.youveNoFilesInThisAlbumThatCanBeDeleted,
      );
    } else {
      if (!context.mounted) return null;
      final bool? result = await routeToPage(
        context,
        FreeSpacePage(status, clearSpaceForFolder: true),
      );
      if (result == true) {
        _showSpaceFreedDialog(status);
      }
    }
  }

  void _showSpaceFreedDialog(FreeableSpaceInfo status) {
    showChoiceDialog(
      context,
      title: context.strings.success,
      body: context.strings.youHaveSuccessfullyFreedUp(
        storageSaved: formatBytes(status.size),
      ),
      firstButtonLabel: context.strings.rateUs,
      firstButtonOnTap: () async {
        await ReviewService.launch();
      },
      firstButtonType: ButtonType.primary,
      secondButtonLabel: context.strings.ok,
      secondButtonOnTap: () async {
        if (Platform.isIOS) {
          showToast(context, context.strings.remindToEmptyDeviceTrash);
        }
      },
    );
  }

  List<Widget> _getDefaultActions(
    BuildContext context, {
    required bool onCover,
    Color? foregroundColor,
  }) {
    if (widget.actionsBuilder != null) {
      return widget.actionsBuilder!(
        onCover: onCover,
        foregroundColor: foregroundColor,
      );
    }
    final List<Widget> actions = <Widget>[];
    final iconButtonVariant = onCover
        ? IconButtonComponentVariant.unfilled
        : IconButtonComponentVariant.primary;
    if (widget.selectedFiles.files.isNotEmpty) {
      return actions;
    }

    final strings = context.strings;
    if (galleryType == GalleryType.magic) {
      actions.add(
        IconButtonComponent(
          tooltip: strings.sort,
          icon: HugeIcon(
            icon: HugeIcons.strokeRoundedFilterHorizontal,
            color: foregroundColor,
          ),
          variant: iconButtonVariant,
          size: onCover ? kMinInteractiveDimension : 36,
          iconSize: onCover ? IconSizes.medium : IconSizes.small,
          shouldSurfaceExecutionStates: false,
          onTap: () async {
            final sortType = await showMagicSortSheet(
              context,
              sortType: widget.magicSortType,
            );
            if (mounted &&
                sortType != null &&
                sortType != widget.magicSortType) {
              Bus.instance.fire(MagicSortChangeEvent(sortType));
            }
          },
        ),
      );
    }

    if (!Configuration.instance.hasConfiguredAccount()) {
      if (!onCover &&
          widget.showOverflowMenu &&
          widget.deviceCollection != null) {
        actions.add(
          galleryAppBarPopupMenuAction<AlbumPopupAction>(
            tooltip: strings.more,
            icon: const HugeIcon(icon: HugeIcons.strokeRoundedMoreVertical),
            optionsBuilder: () => [
              _slideshowMenuOption(strings),
              _mapMenuOption(strings),
            ],
            onSelected: (AlbumPopupAction value) async {
              if (value == AlbumPopupAction.albumSlideshow) {
                await _startAlbumSlideshow();
              } else if (value == AlbumPopupAction.map) {
                await showOnMap();
              }
            },
          ),
        );
      }
      return actions;
    }

    final int userId = Configuration.instance.getUserID()!;
    isQuickLink = widget.collection?.isQuickLinkCollection() ?? false;
    final collection = widget.collection;
    final openPhotobook = _photobookAction(context);
    if (!onCover && openPhotobook != null) {
      actions.add(
        _photobookButton(
          IconButtonComponent(
            tooltip: strings.makeAPhotobook,
            icon: const HugeIcon(icon: HugeIcons.strokeRoundedBookOpen01),
            variant: iconButtonVariant,
            size: 36,
            iconSize: IconSizes.small,
            shouldSurfaceExecutionStates: false,
            onTap: openPhotobook,
          ),
        ),
      );
    }
    if (collection != null &&
        (collection.isOwner(userId) || collection.isAdmin(userId)) &&
        collection.publicURLs.any((url) => url.requireApproval)) {
      actions.add(
        IconButtonComponent(
          tooltip: strings.reviewUploads,
          icon: HugeIcon(
            icon: HugeIcons.strokeRoundedShield01,
            color: foregroundColor,
          ),
          variant: iconButtonVariant,
          size: onCover ? kMinInteractiveDimension : 36,
          iconSize: onCover ? IconSizes.medium : IconSizes.small,
          shouldSurfaceExecutionStates: false,
          onTap: () => routeToPage(context, ReviewUploadsPage(collection)),
        ),
      );
    }
    if (galleryType.canAddFiles(widget.collection, userId)) {
      actions.add(
        IconButtonComponent(
          tooltip: strings.addFiles,
          icon: HugeIcon(
            icon: HugeIcons.strokeRoundedImageAdd01,
            color: foregroundColor,
          ),
          variant: iconButtonVariant,
          size: onCover ? kMinInteractiveDimension : 36,
          iconSize: onCover ? IconSizes.medium : IconSizes.small,
          shouldSurfaceExecutionStates: false,
          onTap: () async {
            await _showAddPhotoDialog(context);
          },
        ),
      );
    }

    if (galleryType.isSharable()) {
      actions.add(
        IconButtonComponent(
          tooltip: strings.share,
          icon: HugeIcon(
            icon: isQuickLink && (widget.collection!.hasLink)
                ? HugeIcons.strokeRoundedLink02
                : sharePlatformHugeIcon,
            color: foregroundColor,
          ),
          variant: iconButtonVariant,
          size: onCover ? kMinInteractiveDimension : 36,
          iconSize: onCover ? IconSizes.medium : IconSizes.small,
          shouldSurfaceExecutionStates: false,
          onTap: () async {
            await _showShareCollectionDialog();
          },
        ),
      );
    }

    final bool isArchived = widget.collection?.isArchived() ?? false;
    final bool isHidden = widget.collection?.isHidden() ?? false;

    if (!widget.showOverflowMenu ||
        !_hasOverflowMenuActions(
          userId,
          isArchived,
          isHidden,
          onCover: onCover,
        )) {
      return actions;
    }

    final overflowMenuAction = onCover
        ? galleryAppBarActionsSheetAction
        : galleryAppBarPopupMenuAction;
    actions.add(
      overflowMenuAction<AlbumPopupAction>(
        tooltip: strings.more,
        icon: HugeIcon(
          icon: HugeIcons.strokeRoundedMoreVertical,
          color: foregroundColor,
        ),
        optionsBuilder: () => _buildOverflowMenuOptions(
          strings: strings,
          userId: userId,
          isArchived: isArchived,
          isHidden: isHidden,
          onCover: onCover,
          canMakePhotobook: openPhotobook != null,
        ),
        onSelected: (AlbumPopupAction value) async {
          if (value == AlbumPopupAction.editDetails) {
            await _editAlbumDetails(context);
          } else if (value == AlbumPopupAction.convertToAlbum) {
            await _convertQuickLinkToAlbum(context);
          } else if (value == AlbumPopupAction.pinAlbum) {
            await updateOrder(
              context,
              widget.collection!,
              widget.collection!.isPinned ? 0 : 1,
            );
            if (mounted) setState(() {});
          } else if (value == AlbumPopupAction.shareePinAlbum) {
            await updateShareeOrder(
              context,
              widget.collection!,
              widget.collection!.hasShareePinned() ? 0 : 1,
            );
            if (mounted) setState(() {});
          } else if (value == AlbumPopupAction.ownedArchive) {
            await archiveOrUnarchive();
          } else if (value == AlbumPopupAction.ownedHide) {
            await hideOrUnhide();
          } else if (value == AlbumPopupAction.delete) {
            await _trashCollection();
          } else if (value == AlbumPopupAction.removeLink) {
            await _removeQuickLink();
          } else if (value == AlbumPopupAction.leave) {
            await _leaveAlbum(context);
          } else if (value == AlbumPopupAction.castAlbum) {
            await showCastSheet(context, widget.collection!);
          } else if (value == AlbumPopupAction.albumSlideshow) {
            await _startAlbumSlideshow();
          } else if (value == AlbumPopupAction.autoAddPhotos) {
            await routeToPage(
              context,
              SmartAlbumPeople(collectionId: widget.collection!.id),
            );
            setState(() {});
          } else if (value == AlbumPopupAction.freeUpSpace) {
            await _deleteBackedUpFiles(context);
          } else if (value == AlbumPopupAction.disableBackup) {
            await widget.onDisableDeviceFolderBackup!.call();
          } else if (value == AlbumPopupAction.sort) {
            await _showSortOption(context);
          } else if (value == AlbumPopupAction.sharedArchive) {
            final hasShareeArchived = widget.collection!.hasShareeArchived();
            final int prevVisiblity = hasShareeArchived
                ? archiveVisibility
                : visibleVisibility;
            final int newVisiblity = hasShareeArchived
                ? visibleVisibility
                : archiveVisibility;

            await changeCollectionVisibility(
              context,
              collection: widget.collection!,
              newVisibility: newVisiblity,
              prevVisibility: prevVisiblity,
              isOwner: false,
            );
            if (mounted) {
              setState(() {});
            }
          } else if (value == AlbumPopupAction.sharedHide) {
            final hasShareeHidden = widget.collection!.hasShareeHidden();
            final int prevVisiblity = hasShareeHidden
                ? hiddenVisibility
                : visibleVisibility;
            final int newVisiblity = hasShareeHidden
                ? visibleVisibility
                : hiddenVisibility;

            await changeCollectionVisibility(
              context,
              collection: widget.collection!,
              newVisibility: newVisiblity,
              prevVisibility: prevVisiblity,
              isOwner: false,
            );
            if (mounted) {
              setState(() {});
            }
          } else if (value == AlbumPopupAction.map) {
            await showOnMap();
          } else if (value == AlbumPopupAction.cleanUncategorized) {
            await onCleanUncategorizedClick(context);
          } else if (value == AlbumPopupAction.downloadAlbum) {
            await _downloadPublicAlbumToGallery(widget.files!);
          } else if (value == AlbumPopupAction.editLocation) {
            editLocation();
          } else if (value == AlbumPopupAction.deleteLocation) {
            await deleteLocation();
          } else if (value == AlbumPopupAction.galleryGuestView) {
            await _onGalleryGuestViewClick();
          } else if (value == AlbumPopupAction.makePhotobook) {
            openPhotobook?.call();
          } else {
            showToast(context, context.strings.somethingWentWrong);
          }
        },
      ),
    );

    return actions;
  }

  bool _hasOverflowMenuActions(
    int userId,
    bool isArchived,
    bool isHidden, {
    required bool onCover,
  }) {
    if (widget.deviceCollection != null && onCover) {
      return !_isICloudSharedAlbum || _canDisableDeviceFolderBackup;
    }
    return galleryType.canEditDetails() ||
        galleryType == GalleryType.quickLink ||
        galleryType.showMap() ||
        galleryType.canSort() ||
        galleryType == GalleryType.uncategorized ||
        galleryType.canPin() ||
        galleryType == GalleryType.locationTag ||
        isArchived ||
        (galleryType.canArchive() && !isHidden) ||
        (!isArchived && galleryType.canHide()) ||
        widget.collection != null ||
        widget.deviceCollection != null ||
        galleryType.canDelete() ||
        galleryType == GalleryType.sharedCollection ||
        (galleryType == GalleryType.localFolder && !_isICloudSharedAlbum) ||
        _canDisableDeviceFolderBackup ||
        (galleryType == GalleryType.sharedPublicCollection &&
            (widget.collection?.isDownloadEnabledForPublicLink() ?? false));
  }

  Future<List<EntePopupMenuOption<AlbumPopupAction>>>
  _buildOverflowMenuOptions({
    required StringsLocalizations strings,
    required int userId,
    required bool isArchived,
    required bool isHidden,
    required bool onCover,
    required bool canMakePhotobook,
  }) async {
    final warningColor = context.componentColors.warning;
    final canAutoAdd =
        hasGrantedMLConsent && (widget.collection?.canAutoAdd(userId) ?? false);
    final hasAutoAddPeople = canAutoAdd
        ? !((await smartAlbumsService.getSmartConfigs())[widget.collection!.id]
                  ?.personIDs
                  .isEmpty ??
              true)
        : false;

    return [
      if (galleryType.canEditDetails())
        _menuOption(
          AlbumPopupAction.editDetails,
          strings.editDetails,
          HugeIcon(
            icon: onCover
                ? HugeIcons.strokeRoundedEdit02
                : HugeIcons.strokeRoundedEdit03,
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.quickLink)
        _menuOption(
          AlbumPopupAction.convertToAlbum,
          strings.convertToAlbum,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedAlbum02,
            size: IconSizes.small,
          ),
        ),
      if (galleryType.showMap() && !onCover) _mapMenuOption(strings),
      if (galleryType.canSort())
        _menuOption(
          AlbumPopupAction.sort,
          strings.sort,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedSorting01,
            size: IconSizes.small,
          ),
          secondaryLabel: albumSortOrderLabel(
            widget.collection!.pubMagicMetadata.fileSortOrder,
            strings,
          ),
          trailingWidget: const HugeIcon(
            icon: HugeIcons.strokeRoundedArrowRight01,
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.uncategorized)
        _menuOption(
          AlbumPopupAction.cleanUncategorized,
          strings.cleanUncategorized,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedClean,
            size: IconSizes.small,
          ),
        ),
      if (galleryType.canPin())
        _menuOption(
          AlbumPopupAction.pinAlbum,
          widget.collection!.isPinned ? strings.unpin : strings.pin,
          HugeIcon(
            icon: widget.collection!.isPinned
                ? HugeIcons.strokeRoundedPinOff
                : HugeIcons.strokeRoundedPin,
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.locationTag)
        _menuOption(
          AlbumPopupAction.editLocation,
          strings.editLocation,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedLocation01,
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.locationTag)
        _menuOption(
          AlbumPopupAction.deleteLocation,
          strings.deleteLocation,
          Builder(
            builder: (context) => HugeIcon(
              icon: HugeIcons.strokeRoundedDelete01,
              size: IconSizes.small,
              color: context.componentColors.warning,
            ),
          ),
          labelColor: warningColor,
        ),
      if (galleryType != GalleryType.sharedCollection &&
          (isArchived || (galleryType.canArchive() && !isHidden)))
        _menuOption(
          AlbumPopupAction.ownedArchive,
          isArchived ? strings.unarchive : strings.archive,
          HugeIcon(
            icon: isArchived
                ? (onCover
                      ? HugeIcons.strokeRoundedInboxUpload
                      : HugeIcons.strokeRoundedUnarchive03)
                : (onCover
                      ? HugeIcons.strokeRoundedInboxDownload
                      : HugeIcons.strokeRoundedArchive03),
            size: IconSizes.small,
          ),
        ),
      if (!isArchived && galleryType.canHide())
        _menuOption(
          AlbumPopupAction.ownedHide,
          isHidden ? strings.unhide : strings.hide,
          HugeIcon(
            icon: isHidden
                ? HugeIcons.strokeRoundedView
                : (onCover
                      ? HugeIcons.strokeRoundedViewOff
                      : HugeIcons.strokeRoundedViewOffSlash),
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.sharedCollection)
        _menuOption(
          AlbumPopupAction.shareePinAlbum,
          widget.collection!.hasShareePinned() ? strings.unpin : strings.pin,
          HugeIcon(
            icon: widget.collection!.hasShareePinned()
                ? HugeIcons.strokeRoundedPinOff
                : HugeIcons.strokeRoundedPin,
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.sharedCollection)
        _menuOption(
          AlbumPopupAction.sharedArchive,
          widget.collection!.hasShareeArchived()
              ? strings.unarchive
              : strings.archive,
          HugeIcon(
            icon: widget.collection!.hasShareeArchived()
                ? (onCover
                      ? HugeIcons.strokeRoundedInboxUpload
                      : HugeIcons.strokeRoundedUnarchive03)
                : (onCover
                      ? HugeIcons.strokeRoundedInboxDownload
                      : HugeIcons.strokeRoundedArchive03),
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.sharedCollection)
        _menuOption(
          AlbumPopupAction.sharedHide,
          widget.collection!.hasShareeHidden() ? strings.unhide : strings.hide,
          HugeIcon(
            icon: widget.collection!.hasShareeHidden()
                ? HugeIcons.strokeRoundedView
                : (onCover
                      ? HugeIcons.strokeRoundedViewOff
                      : HugeIcons.strokeRoundedViewOffSlash),
            size: IconSizes.small,
          ),
        ),
      if (widget.collection != null)
        _menuOption(
          AlbumPopupAction.galleryGuestView,
          strings.guestView,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedIncognito,
            size: IconSizes.small,
          ),
        ),
      if (widget.collection != null && castService.isSupported)
        _menuOption(
          AlbumPopupAction.castAlbum,
          strings.castAlbum,
          HugeIcon(
            icon: onCover
                ? HugeIcons.strokeRoundedAirplayLine
                : HugeIcons.strokeRoundedTv02,
            size: IconSizes.small,
          ),
        ),
      if (_isAlbumSlideshowAvailable && !onCover) _slideshowMenuOption(strings),
      if (canAutoAdd)
        _menuOption(
          AlbumPopupAction.autoAddPhotos,
          hasAutoAddPeople ? strings.editAutoAddPeople : strings.autoAddPeople,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedUserAdd01,
            size: IconSizes.small,
          ),
        ),
      if (galleryType.canDelete())
        _menuOption(
          isQuickLink ? AlbumPopupAction.removeLink : AlbumPopupAction.delete,
          isQuickLink ? strings.removeLink : strings.delete,
          HugeIcon(
            icon: isQuickLink
                ? HugeIcons.strokeRoundedLinkBackward
                : HugeIcons.strokeRoundedDelete01,
            size: IconSizes.small,
            color: warningColor,
          ),
          labelColor: warningColor,
        ),
      if (galleryType == GalleryType.sharedCollection)
        _menuOption(
          AlbumPopupAction.leave,
          strings.leaveAlbum,
          HugeIcon(
            icon: HugeIcons.strokeRoundedLogout05,
            size: IconSizes.small,
            color: warningColor,
          ),
          labelColor: warningColor,
        ),
      if (galleryType == GalleryType.localFolder && !_isICloudSharedAlbum)
        _menuOption(
          AlbumPopupAction.freeUpSpace,
          strings.freeUpSpace,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedClean,
            size: IconSizes.small,
          ),
        ),
      if (_canDisableDeviceFolderBackup)
        _menuOption(
          AlbumPopupAction.disableBackup,
          strings.disableBackup,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedUpload01,
            size: IconSizes.small,
          ),
        ),
      if (galleryType == GalleryType.sharedPublicCollection &&
          (widget.collection?.isDownloadEnabledForPublicLink() ?? false))
        _menuOption(
          AlbumPopupAction.downloadAlbum,
          strings.download,
          HugeIcon(
            icon: onCover
                ? HugeIcons.strokeRoundedDownload04
                : HugeIcons.strokeRoundedDownload01,
            size: IconSizes.small,
          ),
        ),
      if (canMakePhotobook)
        _menuOption(
          AlbumPopupAction.makePhotobook,
          strings.makeAPhotobook,
          const HugeIcon(
            icon: HugeIcons.strokeRoundedBookOpen01,
            size: IconSizes.small,
          ),
        ),
    ];
  }

  bool get _isDeviceFolderBackedUp =>
      widget.isDeviceFolderBackedUp ??
      widget.deviceCollection?.shouldBackup ??
      false;

  bool get _canDisableDeviceFolderBackup =>
      galleryType == GalleryType.localFolder &&
      _isDeviceFolderBackedUp &&
      widget.onDisableDeviceFolderBackup != null;

  bool get _isAlbumSlideshowAvailable =>
      widget.collection != null || widget.deviceCollection != null;

  EntePopupMenuOption<AlbumPopupAction> _mapMenuOption(
    StringsLocalizations strings,
  ) {
    return _menuOption(
      AlbumPopupAction.map,
      strings.map,
      const HugeIcon(
        icon: HugeIcons.strokeRoundedLocation01,
        size: IconSizes.small,
      ),
    );
  }

  EntePopupMenuOption<AlbumPopupAction> _slideshowMenuOption(
    StringsLocalizations strings,
  ) {
    return _menuOption(
      AlbumPopupAction.albumSlideshow,
      strings.slideshow,
      const HugeIcon(
        icon: HugeIcons.strokeRoundedPresentation03,
        size: IconSizes.small,
      ),
    );
  }

  EntePopupMenuOption<AlbumPopupAction> _menuOption(
    AlbumPopupAction value,
    String label,
    Widget leadingWidget, {
    Color? labelColor,
    String? secondaryLabel,
    Widget? trailingWidget,
  }) {
    return EntePopupMenuOption(
      value: value,
      label: label,
      labelColor: labelColor,
      leadingWidget: leadingWidget,
      secondaryLabel: secondaryLabel,
      trailingWidget: trailingWidget,
    );
  }

  Future<void> _downloadPublicAlbumToGallery(List<EnteFile>? files) async {
    if (files == null || files.isEmpty) {
      return;
    }
    if (!await ensurePhotoLibraryAddPermission(context)) return;
    if (!mounted) return;

    if (flagService.internalUser) {
      try {
        await galleryDownloadQueueService.enqueueFiles(
          files,
          persistToFilesDB: false,
        );
      } catch (e, s) {
        _logger.severe("Failed to download album", e, s);
        if (!mounted) return;
        await showGenericErrorDialog(context: context, error: e);
      }
      return;
    }

    final totalFiles = files.length;
    final dialog = createProgressDialog(
      context,
      "Downloading... 0/$totalFiles",
      isDismissible: false,
    );
    await dialog.show();

    try {
      for (var i = 0; i < files.length; i++) {
        await downloadToGallery(files[i], persistToFilesDB: false);
        dialog.update(message: "Downloading... ${i + 1}/$totalFiles");
      }
    } catch (e, s) {
      _logger.severe("Failed to download album", e, s);
      if (!mounted) return;
      await showGenericErrorDialog(context: context, error: e);
    }
    await dialog.hide();
  }

  Future<void> _startAlbumSlideshow() async {
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    List<EnteFile>? galleryFiles;
    try {
      galleryFiles = await _loadAllGalleryFiles();
    } catch (e, s) {
      _logger.severe("Failed to load files for album slideshow", e, s);
    } finally {
      await dialog.hide();
    }
    if (!mounted) return;
    if (galleryFiles == null) {
      showToast(context, context.strings.somethingWentWrong);
      return;
    }

    await showAlbumSlideshow(
      context,
      files: galleryFiles,
      title:
          widget.deviceCollection?.name ??
          widget.collection?.displayName ??
          _appBarTitle,
      includeBackupExcludedFiles:
          widget.deviceCollection != null ||
          (galleryType == GalleryType.cluster && isLocalGalleryMode),
    );
  }

  Future<List<EnteFile>?> _loadAllGalleryFiles() async {
    if (widget.files != null) {
      return widget.files!;
    }

    final deviceCollection = widget.deviceCollection;
    if (deviceCollection != null) {
      final filesResult = await FilesDB.instance.getFilesInDeviceCollection(
        deviceCollection,
        Configuration.instance.getUserID(),
        galleryLoadStartTime,
        galleryLoadEndTime,
      );
      return filesResult.files;
    }

    final collection = widget.collection;
    if (collection == null) {
      return null;
    }

    final sortOrder = collection.pubMagicMetadata.fileSortOrder;
    final filesResult = await FilesDB.instance.getFilesInCollection(
      collection.id,
      galleryLoadStartTime,
      galleryLoadEndTime,
      asc: sortOrder.ascending,
    );
    if (sortOrder.isFilename) {
      sortFilesByName(filesResult.files, sortOrder);
    }
    return filesResult.files;
  }

  void editLocation() {
    showEditLocationSheet(
      context,
      InheritedLocationScreenState.of(context).locationTagEntity,
    );
  }

  Future<void> deleteLocation() async {
    try {
      await locationService.deleteLocationTag(
        InheritedLocationScreenState.of(context).locationTagEntity.id,
      );
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      await showGenericErrorDialog(context: context, error: e);
    }
  }

  Future<void> onCleanUncategorizedClick(BuildContext buildContext) async {
    var removedFilesCount = 0;
    final actionResult = await showChoiceActionSheet(
      context,
      isCritical: true,
      title: context.strings.cleanUncategorized,
      firstButtonLabel: context.strings.confirm,
      body: context.strings.cleanUncategorizedDescription,
      firstButtonOnTap: () async {
        removedFilesCount = await collectionActions
            .removeFromUncatIfPresentInOtherAlbum(widget.collection!, context);
      },
    );
    if (actionResult?.action != null && mounted) {
      if (actionResult!.action == ButtonAction.first) {
        if (!buildContext.mounted) return;
        showShortToast(
          buildContext,
          removedFilesCount > 0
              ? buildContext.strings.removedItems(count: removedFilesCount)
              : buildContext.strings.nothingToCleanUp,
        );
      } else if (actionResult.action == ButtonAction.error) {
        if (!buildContext.mounted) return;
        await showGenericErrorDialog(
          context: buildContext,
          error: actionResult.exception,
        );
      }
    }
  }

  Future<void> showOnMap() async {
    if (!mapEnabled) {
      try {
        await setMapEnabled(true);
      } catch (e) {
        if (!mounted) return;
        showShortToast(context, context.strings.somethingWentWrong);
        return;
      }
    }
    if (!mounted) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => MapScreen(
            isLocalOnlyContext: widget.deviceCollection != null,
            flyToFiles: widget.showPlaceMap,
            filesFutureFn: () async {
              if (widget.deviceCollection != null) {
                return await _loadAllGalleryFiles() ?? [];
              }
              if (widget.files != null) return widget.files!;
              return FilesDB.instance.getAllFilesCollection(
                widget.collection!.id,
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _showSortOption(BuildContext bContext) async {
    final collection = widget.collection!;
    final sortOrder = await showAlbumSortSheet(
      bContext,
      sortOrder: collection.pubMagicMetadata.fileSortOrder,
    );
    if (sortOrder != null &&
        sortOrder != collection.pubMagicMetadata.fileSortOrder &&
        bContext.mounted) {
      await changeSortOrder(bContext, collection, sortOrder);
    }
  }

  Future<void> _trashCollection() async {
    final int count = await CollectionsService.instance.getFileCount(
      widget.collection!,
      useCache: false,
    );
    if (!mounted) return;
    final bool isEmptyCollection = count == 0;
    if (isEmptyCollection) {
      final dialog = createProgressDialog(
        context,
        context.strings.pleaseWaitDeletingAlbum,
      );
      await dialog.show();
      try {
        await CollectionsService.instance.trashEmptyCollection(
          widget.collection!,
        );
        await dialog.hide();
        if (!mounted) return;
        Navigator.of(context).pop();
      } catch (e, s) {
        _logger.warning("failed to trash collection", e, s);
        await dialog.hide();
        if (!mounted) return;
        await showGenericErrorDialog(context: context, error: e);
      }
    } else {
      final bool result = await collectionActions.deleteCollectionSheet(
        context,
        widget.collection!,
      );
      if (!mounted) return;
      if (result == true) {
        Navigator.of(context).pop();
      } else {
        debugPrint("No pop");
      }
    }
  }

  Future<void> _removeQuickLink() async {
    try {
      final bool result = await CollectionActions(
        CollectionsService.instance,
      ).disableUrl(context, widget.collection!);
      if (result && mounted) {
        Navigator.of(context).pop();
      }
    } catch (e, s) {
      _logger.severe("failed to trash collection", e, s);
      if (!mounted) return;
      await showGenericErrorDialog(context: context, error: e);
    }
  }

  Future<void> _showShareCollectionDialog() async {
    final collection = widget.collection;
    try {
      if (collection == null ||
          (galleryType != GalleryType.ownedCollection &&
              galleryType != GalleryType.sharedCollection &&
              galleryType != GalleryType.hiddenOwnedCollection &&
              galleryType != GalleryType.favorite &&
              !isQuickLink)) {
        throw Exception("Cannot share collection of type $galleryType");
      }
      final int? userID = Configuration.instance.getUserID();
      final bool isOwner = userID == collection.owner.id;
      if (isOwner) {
        final bool shouldOpenManageLink = isQuickLink && collection.hasLink;
        unawaited(
          routeToPage(
            context,
            shouldOpenManageLink
                ? ManageSharedLinkWidget(collection: collection)
                : ShareCollectionPage(collection),
          ),
        );
      } else {
        unawaited(routeToPage(context, AlbumParticipantsPage(collection)));
      }
    } catch (e, s) {
      _logger.severe("Failed to open share collection dialog", e, s);
      await showGenericErrorDialog(context: context, error: e);
    }
  }

  Future<void> _showAddPhotoDialog(BuildContext bContext) async {
    final collection = widget.collection;
    try {
      if (galleryType == GalleryType.sharedPublicCollection &&
          collection!.isCollectEnabledForPublicLink()) {
        final authToken = CollectionsService.instance.getSharedPublicAlbumToken(
          collection.id,
        );
        final albumKey = CollectionsService.instance.getSharedPublicAlbumKey(
          collection.id,
        );

        final res = await showChoiceDialog(
          context,
          title: context.strings.addPhotos,
          body: context.strings.openAlbumInBrowserTitle,
          firstButtonLabel: context.strings.openAlbumInBrowser,
          secondButtonLabel: context.strings.cancel,
          firstButtonType: ButtonType.primary,
        );

        if (res != null && res.action == ButtonAction.first) {
          if (!mounted) return;
          await Navigator.of(context).push(
            MaterialPageRoute(
              builder: (context) => WebPage(
                widget.title ?? "",
                "https://albums.ente.com/?t=$authToken#$albumKey",
              ),
            ),
          );
        }
      } else {
        await showAddPhotosSheet(bContext, collection!);
      }
    } catch (e, s) {
      _logger.severe("Failed to show add photo dialog", e, s);
      if (!bContext.mounted) return;
      await showGenericErrorDialog(context: bContext, error: e);
    }
  }

  Future<void> hideOrUnhide() async {
    final isHidden = widget.collection!.isHidden();
    final int prevVisiblity = isHidden ? hiddenVisibility : visibleVisibility;
    final int newVisiblity = isHidden ? visibleVisibility : hiddenVisibility;

    await changeCollectionVisibility(
      context,
      collection: widget.collection!,
      newVisibility: newVisiblity,
      prevVisibility: prevVisiblity,
    );
    setState(() {});
  }

  Future<void> archiveOrUnarchive() async {
    final isArchived = widget.collection!.isArchived();
    final int prevVisiblity = isArchived
        ? archiveVisibility
        : visibleVisibility;
    final int newVisiblity = isArchived ? visibleVisibility : archiveVisibility;

    await changeCollectionVisibility(
      context,
      collection: widget.collection!,
      newVisibility: newVisiblity,
      prevVisibility: prevVisiblity,
    );
    setState(() {});
  }

  Future<void> _onGalleryGuestViewClick() async {
    if (await LocalAuthentication().isDeviceSupported()) {
      final collectionFiles = await _loadAllGalleryFiles();
      if (!mounted) return;
      if (collectionFiles == null) {
        showToast(context, context.strings.somethingWentWrong);
        return;
      }

      if (collectionFiles.isEmpty) {
        showToast(context, context.strings.nothingToSeeHere);
        return;
      }

      final page = DetailPage(
        DetailPageConfiguration(
          collectionFiles,
          0,
          "guest_view",
          galleryType: galleryType,
        ),
      );
      await localSettings.setOnGuestView(true);
      if (!mounted) {
        await localSettings.setOnGuestView(false);
        return;
      }
      routeToPage(context, page, forceCustomPageRoute: true).ignore();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (localSettings.isOnGuestView()) {
          Bus.instance.fire(GuestViewEvent(true, false));
        }
      });
    } else {
      if (!mounted) return;
      await showErrorDialog(
        context,
        context.strings.noSystemLockFound,
        context.strings.guestViewEnablePreSteps,
      );
    }
  }
}

class _GallerySliverAppBar extends StatelessWidget {
  const _GallerySliverAppBar({
    required this.title,
    this.subtitle,
    required this.actions,
    this.bottom,
    this.collapsibleBottom,
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final PreferredSizeWidget? bottom;
  final PreferredSizeWidget? collapsibleBottom;

  @override
  Widget build(BuildContext context) {
    return SliverAppBarComponent(
      title: title,
      subtitle: subtitle,
      actions: actions,
      bottom: bottom,
      collapsibleBottom: collapsibleBottom,
      expandedHeight: GalleryAppBarWidget._sliverExpandedHeight,
      collapsedHeight: GalleryAppBarWidget.toolbarHeight,
      backgroundColor: GalleryAppBarWidget.backgroundColor(context),
    );
  }
}
