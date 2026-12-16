import "dart:async";

import "package:logging/logging.dart";
import 'package:material_ui/material_ui.dart';
import 'package:photos/core/event_bus.dart';
import "package:photos/db/offline_files_db.dart";
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import "package:photos/events/magic_sort_change_event.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/gallery_type.dart';
import "package:photos/models/search/hierarchical/magic_filter.dart";
import 'package:photos/models/selected_files.dart';
import "package:photos/service_locator.dart" show isLocalGalleryMode;
import 'package:photos/ui/viewer/actions/file_selection_overlay_bar.dart';
import 'package:photos/ui/viewer/gallery/gallery.dart';
import 'package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart';
import "package:photos/ui/viewer/gallery/hierarchical_search_gallery.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/inherited_search_filter_data.dart";
import "package:photos/ui/viewer/gallery/state/search_filter_data_provider.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";
import "package:photos/utils/file_sort_util.dart";

class MagicResultScreen extends StatefulWidget {
  // Files must be ordered from most to least relevant.
  final List<EnteFile> files;
  final String name;
  final String heroTag;
  final bool enableGrouping;
  final Map<int, int> fileIdToPosMap;
  final MagicFilter magicFilter;

  static const GalleryType appBarType = GalleryType.magic;
  static const GalleryType overlayType = GalleryType.magic;

  const MagicResultScreen(
    this.files, {
    required this.name,
    required this.magicFilter,
    this.enableGrouping = false,
    this.fileIdToPosMap = const {},
    this.heroTag = "",
    super.key,
  });

  @override
  State<MagicResultScreen> createState() => _MagicResultScreenState();
}

class _MagicResultScreenState extends State<MagicResultScreen> {
  final _selectedFiles = SelectedFiles();
  final _coverAppBarKey = GlobalKey();
  late final List<EnteFile> files;
  late final String? _coverHeroTag;
  late final StreamSubscription<LocalPhotosUpdatedEvent> _filesUpdatedEvent;
  late final StreamSubscription<MagicSortChangeEvent> _magicSortChangeEvent;
  late final Logger _logger = Logger("_MagicResultScreenState");
  late Map<int, int> fileIDToRelevantPos;
  Map<String, int> _localIdToIntId = const {};
  Future<void>? _localIdsLoaded;
  bool _enableGrouping = false;
  late final SearchFilterDataProvider _searchFilterDataProvider;

  @override
  void initState() {
    super.initState();
    files = List.of(widget.files);
    _coverHeroTag = files.isEmpty ? null : widget.heroTag + files.first.tag;
    _enableGrouping = widget.enableGrouping;
    fileIDToRelevantPos = getFileIDToRelevantPos();
    if (isLocalGalleryMode) {
      _localIdsLoaded = _loadLocalIntIds();
    }
    _filesUpdatedEvent = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((
      event,
    ) {
      if (event.type == EventType.deletedFromDevice ||
          event.type == EventType.deletedFromEverywhere ||
          event.type == EventType.deletedFromRemote ||
          event.type == EventType.hide) {
        if (event.updatedFiles.isNotEmpty) {
          final updatedFiles = event.updatedFiles.toSet();
          files.removeWhere(updatedFiles.contains);
          widget.files.removeWhere(updatedFiles.contains);
        }
        setState(() {});
      }
    });

    _magicSortChangeEvent = Bus.instance.on<MagicSortChangeEvent>().listen((
      event,
    ) async {
      await _localIdsLoaded;
      if (!mounted) return;
      if (event.sortType == MagicSortType.mostRelevant) {
        if (_enableGrouping) {
          if (fileIDToRelevantPos.isNotEmpty) {
            files.sort((a, b) => _posForFile(a) - _posForFile(b));
          } else {
            _logger.warning(
              "fileIdToPosMap is empty, cannot sort by most relevant.",
            );
          }
        }
        setState(() {
          _enableGrouping = false;
        });
      } else if (event.sortType == MagicSortType.mostRecent) {
        if (!_enableGrouping) {
          sortFilesByGalleryTime(files);
        }
        setState(() {
          _enableGrouping = true;
        });
      }
    });

    _searchFilterDataProvider = SearchFilterDataProvider(
      initialGalleryFilter: widget.magicFilter,
    );
  }

  Future<void> _loadLocalIntIds() async {
    final localIds = files
        .map((file) => file.localID)
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet();
    if (localIds.isEmpty) return;
    final mapping = await OfflineFilesDB.instance.ensureLocalIntIds(localIds);
    if (!mounted) return;
    setState(() {
      _localIdToIntId = mapping;
      if (widget.fileIdToPosMap.isEmpty && !_enableGrouping) {
        fileIDToRelevantPos = getFileIDToRelevantPos();
      }
    });
  }

  Map<int, int> getFileIDToRelevantPos() {
    if (widget.fileIdToPosMap.isNotEmpty) {
      return widget.fileIdToPosMap;
    } else if (widget.enableGrouping == false) {
      _logger.warning(
        "fileIdToPosMap is empty, assuming existing list of files is sorted by most relevant.",
      );
      final map = <int, int>{};
      for (int i = 0; i < files.length; i++) {
        final fileId = _fileIdForSort(files[i]);
        if (fileId != null) {
          map[fileId] = i;
        }
      }
      return map;
    } else {
      _logger.warning("fileIdToPosMap is empty, cannot sort by most relevant.");
      return <int, int>{};
    }
  }

  int _posForFile(EnteFile file) {
    final fileId = _fileIdForSort(file);
    if (fileId == null) return 0;
    return fileIDToRelevantPos[fileId] ?? 0;
  }

  int? _fileIdForSort(EnteFile file) {
    if (isLocalGalleryMode) {
      final localId = file.localID;
      if (localId == null || localId.isEmpty) return null;
      return _localIdToIntId[localId];
    }
    return file.uploadedFileID ?? file.generatedID;
  }

  @override
  void dispose() {
    _filesUpdatedEvent.cancel();
    _magicSortChangeEvent.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appBar = GalleryAppBarWidget.sliverConfig(
      MagicResultScreen.appBarType,
      widget.name,
      _selectedFiles,
      coverAppBarKey: _coverAppBarKey,
      cover: files.firstOrNull,
      coverHeroTag: _coverHeroTag,
      files: files,
      magicSortType: _enableGrouping
          ? MagicSortType.mostRecent
          : MagicSortType.mostRelevant,
    );
    final gallery = Gallery(
      key: ValueKey(_enableGrouping),
      appBar: appBar,
      asyncLoader: (creationStartTime, creationEndTime, {limit, asc}) {
        final result = files
            .where(
              (file) =>
                  file.creationTime! >= creationStartTime &&
                  file.creationTime! <= creationEndTime,
            )
            .toList();
        return Future.value(
          FileLoadResult(result, result.length < files.length),
        );
      },
      reloadEvent: Bus.instance.on<LocalPhotosUpdatedEvent>(),
      removalEventTypes: const {
        EventType.deletedFromRemote,
        EventType.deletedFromEverywhere,
        EventType.hide,
      },
      tagPrefix: "${widget.heroTag}_files",
      selectedFiles: _selectedFiles,
      enableFileGrouping: _enableGrouping,
      initialFiles: files.isNotEmpty ? [files.first] : const [],
    );
    return GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: InheritedSearchFilterDataWrapper(
          searchFilterDataProvider: _searchFilterDataProvider,
          child: Scaffold(
            body: SelectionState(
              selectedFiles: _selectedFiles,
              child: Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  Builder(
                    builder: (context) {
                      return ValueListenableBuilder(
                        valueListenable: InheritedSearchFilterData.of(
                          context,
                        ).searchFilterDataProvider!.isSearchingNotifier,
                        builder: (context, value, _) {
                          return value
                              ? HierarchicalSearchGallery(
                                  tagPrefix: "${widget.heroTag}_files",
                                  selectedFiles: _selectedFiles,
                                  appBar: appBar,
                                )
                              : gallery;
                        },
                      );
                    },
                  ),
                  FileSelectionOverlayBar(
                    MagicResultScreen.overlayType,
                    _selectedFiles,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
