import "dart:async";
import 'dart:math';

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:ente_ui/components/loading_widget.dart';
import "package:logging/logging.dart";
import 'package:material_ui/material_ui.dart';
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/create_new_album_event.dart";
import 'package:photos/models/collection/collection.dart';
import 'package:photos/models/selected_files.dart';
import "package:photos/service_locator.dart";
import 'package:photos/services/collections_service.dart';
import "package:photos/ui/actions/collection/collection_file_actions.dart";
import "package:photos/ui/actions/collection/collection_sharing_actions.dart";
import 'package:photos/ui/collections/album/vertical_list.dart';
import "package:photos/ui/common/progress_dialog.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/separators_util.dart";
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

enum CollectionActionType {
  addFiles,
  moveFiles,
  restoreFiles,
  unHide,
  shareCollection,
  addToHiddenAlbum,
  moveToHiddenCollection,
  autoAddPeople,
}

extension CollectionActionTypeExtension on CollectionActionType {
  bool get isHiddenAction =>
      this == CollectionActionType.moveToHiddenCollection ||
      this == CollectionActionType.addToHiddenAlbum;
}

String _actionName(
  BuildContext context,
  CollectionActionType type,
  int fileCount,
) {
  String text = "";
  switch (type) {
    case CollectionActionType.addFiles:
      text = context.strings.addItem(count: fileCount);
      break;
    case CollectionActionType.moveFiles:
      text = context.strings.moveItem(count: fileCount);
      break;
    case CollectionActionType.restoreFiles:
      text = context.strings.restoreToAlbum;
      break;
    case CollectionActionType.unHide:
      text = context.strings.unhideToAlbum;
      break;
    case CollectionActionType.shareCollection:
      text = context.strings.share;
      break;
    case CollectionActionType.addToHiddenAlbum:
      text = context.strings.addToHiddenAlbum;
      break;
    case CollectionActionType.moveToHiddenCollection:
      text = context.strings.moveToHiddenAlbum;
      break;
    case CollectionActionType.autoAddPeople:
      text = context.strings.autoAddToAlbum;
      break;
  }
  return text;
}

Future<void> showCollectionActionSheet(
  BuildContext context, {
  SelectedFiles? selectedFiles,
  List<SharedMediaFile>? sharedFiles,
  CollectionActionType actionType = CollectionActionType.addFiles,
  bool showOptionToCreateNewAlbum = true,
  List<String>? selectedPeople,
  String skippedFilesMessage = "",
}) {
  const sheetHeaderHeight = 76.0;
  final filesCount = sharedFiles != null
      ? sharedFiles.length
      : selectedPeople != null
      ? selectedPeople.length
      : selectedFiles?.files.length ?? 0;

  return showBottomSheetComponent<void>(
    context: context,
    builder: (sheetContext) {
      final mediaQuery = MediaQuery.of(sheetContext);
      final availableHeight =
          mediaQuery.size.height - mediaQuery.viewInsets.bottom;
      final sheetTopGap = availableHeight * 0.20;
      final height = max(
        0.0,
        availableHeight -
            mediaQuery.padding.top -
            mediaQuery.padding.bottom -
            sheetTopGap -
            sheetHeaderHeight,
      );
      return BottomSheetComponent(
        title: _actionName(sheetContext, actionType, filesCount),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        isKeyboardAware: true,
        content: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          height: height,
          child: CollectionActionSheet(
            selectedFiles: selectedFiles,
            sharedFiles: sharedFiles,
            actionType: actionType,
            showOptionToCreateNewAlbum: showOptionToCreateNewAlbum,
            selectedPeople: selectedPeople,
            skippedFilesMessage: skippedFilesMessage,
          ),
        ),
      );
    },
  );
}

class CollectionActionSheet extends StatefulWidget {
  final SelectedFiles? selectedFiles;
  final List<SharedMediaFile>? sharedFiles;
  final List<String>? selectedPeople;
  final CollectionActionType actionType;
  final bool showOptionToCreateNewAlbum;
  final String skippedFilesMessage;
  const CollectionActionSheet({
    required this.selectedFiles,
    required this.sharedFiles,
    required this.actionType,
    required this.showOptionToCreateNewAlbum,
    required this.skippedFilesMessage,
    this.selectedPeople,
    super.key,
  });

  @override
  State<CollectionActionSheet> createState() => _CollectionActionSheetState();
}

class _CollectionActionSheetState extends State<CollectionActionSheet> {
  late final bool _showOnlyHiddenCollections;
  late final bool _enableSelection;
  String _searchQuery = "";
  final _selectedCollections = <Collection>[];
  final _recentlyCreatedCollections = <Collection>[];
  final _scrollController = ScrollController();
  late StreamSubscription<CreateNewAlbumEvent> _createNewAlbumSubscription;
  final _logger = Logger("CollectionActionSheet");

  @override
  void initState() {
    super.initState();
    _showOnlyHiddenCollections = widget.actionType.isHiddenAction;
    _enableSelection =
        (widget.actionType == CollectionActionType.autoAddPeople &&
            widget.selectedPeople != null) ||
        ((widget.actionType == CollectionActionType.addFiles ||
                widget.actionType == CollectionActionType.addToHiddenAlbum) &&
            (widget.sharedFiles == null || widget.sharedFiles!.isEmpty));
    _createNewAlbumSubscription = Bus.instance.on<CreateNewAlbumEvent>().listen(
      (event) {
        setState(() {
          _recentlyCreatedCollections.insert(0, event.collection);
          _selectedCollections.add(event.collection);
        });
      },
    );
  }

  @override
  void dispose() {
    _createNewAlbumSubscription.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final actionButtons = _actionButtons();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 428),
        child: Column(
          mainAxisSize: MainAxisSize.max,
          children: [
            Expanded(
              child: Column(
                children: [
                  TextInputComponent(
                    hintText: context.strings.searchByAlbumNameHint,
                    prefix: HugeIcon(
                      icon: HugeIcons.strokeRoundedSearch01,
                      size: 18,
                      color: context.componentColors.textLight,
                    ),
                    onChanged: (value) {
                      setState(() {
                        _searchQuery = value.trim();
                      });
                    },
                    isClearable: true,
                    shouldUnfocusOnClearOrSubmit: true,
                  ),
                  _getCollectionItems(),
                ],
              ),
            ),
            if (actionButtons.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(
                  top: Spacing.sm,
                  bottom: Spacing.md,
                ),
                child: Column(children: actionButtons),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _actionButtons() {
    final List<Widget> widgets = [];
    if (_enableSelection && _selectedCollections.isNotEmpty) {
      widgets.add(
        ButtonComponent(
          key: const ValueKey('add_button'),
          label: context.strings.add,
          shouldSurfaceExecutionStates: false,
          dismissModalOnSuccess: widget.selectedPeople == null,
          onTap: () async {
            if (widget.selectedPeople != null) {
              final ProgressDialog dialog = createProgressDialog(
                context,
                context.strings.uploadingFilesToAlbum,
                isDismissible: false,
              );
              final updatedAlbumIds = <int>{};
              Object? firstError;
              try {
                await dialog.show();
                for (final collection in _selectedCollections) {
                  try {
                    await smartAlbumsService.addPeopleToSmartAlbum(
                      collection.id,
                      widget.selectedPeople!,
                    );
                    updatedAlbumIds.add(collection.id);
                  } catch (error, stackTrace) {
                    firstError ??= error;
                    _logger.severe(
                      "Error while adding people to smart album",
                      error,
                      stackTrace,
                    );
                  }
                }
                if (updatedAlbumIds.isNotEmpty) {
                  await smartAlbumsService.syncSmartAlbumsFor(updatedAlbumIds);
                }
              } catch (error, stackTrace) {
                firstError ??= error;
                _logger.severe("Error syncing smart albums", error, stackTrace);
              } finally {
                await dialog.hide();
              }
              if (!mounted) return;
              if (firstError != null) {
                await showGenericErrorDialog(
                  context: context,
                  error: firstError,
                );
                return;
              }
              Navigator.pop(context);
              return;
            }
            final CollectionActions collectionActions = CollectionActions(
              CollectionsService.instance,
            );
            final result = await collectionActions.addToMultipleCollections(
              context,
              _selectedCollections,
              true,
              selectedFiles: widget.selectedFiles?.files.toList(),
            );
            if (result) {
              if (!mounted) return;
              widget.selectedFiles?.clearAll();
            }
          },
        ),
      );
    }
    final widgetsWithSpaceBetween = addSeparators(
      widgets,
      const SizedBox(height: 8),
    );
    return widgetsWithSpaceBetween;
  }

  Flexible _getCollectionItems() {
    return Flexible(
      child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: FutureBuilder<List<Collection>>(
          future: _getCollections(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const SizedBox.shrink();
            } else if (snapshot.hasData) {
              final collections = snapshot.data as List<Collection>;
              _removeIncomingCollections(collections);
              List<Collection> recentCollections = [];
              if (_searchQuery.isEmpty && !_showOnlyHiddenCollections) {
                recentCollections = CollectionsService.instance
                    .getRecentlyUsedCollections()
                    .where((c) => !c.isQuickLinkCollection())
                    .toList();
                final recentIds = recentCollections.map((c) => c.id).toSet();
                collections.removeWhere((c) => recentIds.contains(c.id));
              }

              if (widget.actionType == CollectionActionType.autoAddPeople) {
                final userID = Configuration.instance.getUserID()!;
                collections.removeWhere((c) => !c.canAutoAdd(userID));
                recentCollections.removeWhere((c) => !c.canAutoAdd(userID));
              }

              List<Collection> sharedCollections = [];
              if (widget.actionType == CollectionActionType.moveFiles) {
                sharedCollections = _getSharedCollections();
                if (_searchQuery.isNotEmpty) {
                  sharedCollections = sharedCollections
                      .where(
                        (c) => c.displayName.toLowerCase().contains(
                          _searchQuery.toLowerCase(),
                        ),
                      )
                      .toList();
                }
              }

              final searchResults = _searchQuery.isNotEmpty
                  ? collections
                        .where(
                          (element) => element.displayName
                              .toLowerCase()
                              .contains(_searchQuery.toLowerCase()),
                        )
                        .toList()
                  : collections;
              final shouldShowCreateAlbum =
                  widget.showOptionToCreateNewAlbum &&
                  (_searchQuery.isEmpty ||
                      (searchResults.isEmpty && sharedCollections.isEmpty));
              return LayoutBuilder(
                builder: (context, constraints) {
                  return OverflowBox(
                    alignment: Alignment.centerLeft,
                    maxWidth: constraints.maxWidth + 20,
                    child: SizedBox(
                      width: constraints.maxWidth + 20,
                      child: Scrollbar(
                        controller: _scrollController,
                        radius: const Radius.circular(2),
                        child: Padding(
                          padding: const EdgeInsets.only(right: 20),
                          child: AlbumVerticalListWidget(
                            searchResults,
                            widget.actionType,
                            widget.selectedFiles,
                            widget.sharedFiles,
                            widget.selectedPeople,
                            _searchQuery,
                            shouldShowCreateAlbum,
                            skippedFilesMessage: widget.skippedFilesMessage,
                            recentCollections: recentCollections,
                            sharedCollections: sharedCollections,
                            enableSelection: _enableSelection,
                            selectedCollections: _selectedCollections,
                            scrollController: _scrollController,
                            onSelectionChanged: () {
                              setState(() {});
                            },
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            } else {
              return const EnteLoadingWidget();
            }
          },
        ),
      ),
    );
  }

  List<Collection> _getSharedCollections() {
    final userID = Configuration.instance.getUserID()!;
    final allCollections = CollectionsService.instance.getCollectionsForUI(
      includeCollab: true,
      includeUncategorized: false,
    );
    final sharedCollections = allCollections
        .where(
          (c) =>
              !c.isOwner(userID) &&
              !c.isQuickLinkCollection() &&
              c.type != CollectionType.favorites,
        )
        .toList();
    sharedCollections.sort((first, second) {
      return compareNames(first.displayName, second.displayName);
    });
    return sharedCollections;
  }

  Future<List<Collection>> _getCollections() async {
    if (_showOnlyHiddenCollections) {
      final List<Collection> recentlyCreated = [];
      final List<Collection> hidden = [];

      final hiddenCollections = CollectionsService.instance
          .getHiddenCollections(includeDefaultHidden: false);
      for (final collection in hiddenCollections) {
        if (_recentlyCreatedCollections.contains(collection)) {
          recentlyCreated.add(collection);
        } else {
          hidden.add(collection);
        }
      }
      hidden.sort((first, second) {
        return compareNames(first.displayName, second.displayName);
      });
      return recentlyCreated + hidden;
    } else {
      final List<Collection> collections = CollectionsService.instance
          .getCollectionsForUI(
            // Collaborators can only add or remove files.
            includeCollab: widget.actionType == CollectionActionType.addFiles,
            includeUncategorized: true,
          );
      collections.sort((first, second) {
        return compareNames(first.displayName, second.displayName);
      });
      final List<Collection> pinned = [];
      final List<Collection> unpinned = [];
      final List<Collection> recentlyCreated = [];
      final userID = Configuration.instance.getUserID()!;
      Collection? uncategorized;
      for (final collection in collections) {
        if (collection.isQuickLinkCollection() ||
            collection.type == CollectionType.favorites ||
            (collection.type == CollectionType.uncategorized &&
                collection.isOwner(userID))) {
          if (collection.type == CollectionType.uncategorized) {
            uncategorized = collection;
          }
          continue;
        }
        if (_recentlyCreatedCollections.contains(collection)) {
          recentlyCreated.add(collection);
          continue;
        }
        final bool isPinned =
            collection.isPinned || collection.hasShareePinned();
        if (isPinned) {
          pinned.add(collection);
        } else {
          unpinned.add(collection);
        }
      }

      return uncategorized != null
          ? [uncategorized] + recentlyCreated + pinned + unpinned
          : recentlyCreated + pinned + unpinned;
    }
  }

  void _removeIncomingCollections(List<Collection> items) {
    if (widget.actionType == CollectionActionType.shareCollection) {
      final ownerID = Configuration.instance.getUserID();
      items.removeWhere((e) => !e.isOwner(ownerID!));
    }
  }
}
