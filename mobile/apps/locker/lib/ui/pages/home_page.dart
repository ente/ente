import 'dart:async';
import 'dart:io';

import "package:app_links/app_links.dart";
import 'package:ente_accounts/pages/recovery_key_page.dart';
import "package:ente_accounts/services/user_service.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import 'package:ente_events/event_bus.dart';
import "package:ente_events/models/trigger_logout_event.dart";
import "package:ente_legacy/events/legacy_kit_created_event.dart";
import 'package:ente_strings/ente_strings.dart';
import "package:ente_utils/email_util.dart";
import "package:flutter_svg/flutter_svg.dart";
import 'package:listen_sharing_intent/listen_sharing_intent.dart';
import 'package:locker/events/collections_updated_event.dart';
import 'package:locker/events/opened_settings_event.dart';
import 'package:locker/models/selected_collections.dart';
import 'package:locker/models/selected_files.dart';
import 'package:locker/services/collections/collections_service.dart';
import 'package:locker/services/collections/models/collection.dart';
import 'package:locker/services/configuration.dart';
import 'package:locker/services/files/sync/models/file.dart';
import 'package:locker/services/local_settings.dart';
import "package:locker/states/user_details_state.dart";
import "package:locker/ui/components/empty_state_widget.dart";
import "package:locker/ui/components/home_empty_state_widget.dart";
import "package:locker/ui/components/legacy_setup_banner.dart";
import "package:locker/ui/components/locker_progress_dialog.dart";
import 'package:locker/ui/components/recents_section_widget.dart';
import "package:locker/ui/components/save_to_locker_empty_state_widget.dart";
import 'package:locker/ui/components/search_result_view.dart';
import "package:locker/ui/drawer/drawer_page.dart";
import 'package:locker/ui/mixins/search_mixin.dart';
import 'package:locker/ui/pages/save_page.dart';
import 'package:locker/ui/pages/uploader_page.dart';
import "package:locker/ui/utils/legacy_utils.dart";
import 'package:locker/ui/viewer/actions/collection_selection_overlay_bar.dart';
import "package:locker/ui/viewer/actions/file_selection_overlay_bar.dart";
import "package:locker/utils/bottom_sheet_illustration.dart";
import 'package:locker/utils/collection_sort_util.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

class LockerHomeHeader extends StatelessWidget {
  const LockerHomeHeader({
    super.key,
    required this.scaffoldKey,
    required this.onLegacyTapped,
    this.isSyncing = false,
  });

  final GlobalKey<ScaffoldState> scaffoldKey;
  final VoidCallback onLegacyTapped;
  final bool isSyncing;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              _LockerHeaderAction(
                onTap: () => scaffoldKey.currentState!.openDrawer(),
                label: MaterialLocalizations.of(context).openAppDrawerTooltip,
                child: HugeIcon(
                  icon: HugeIcons.strokeRoundedMenu01,
                  color: colors.textBase,
                ),
              ),
              Expanded(
                child: Center(
                  child: isSyncing
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  colors.textBase,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              context.strings.syncing,
                              style: TextStyles.body.copyWith(
                                color: colors.textBase,
                              ),
                            ),
                          ],
                        )
                      : SvgPicture.asset(
                          'assets/svg/app-logo.svg',
                          colorFilter: ColorFilter.mode(
                            colors.textBase,
                            BlendMode.srcIn,
                          ),
                        ),
                ),
              ),
              _LockerHeaderAction(
                onTap: onLegacyTapped,
                child: SizedBox.square(
                  dimension: 24,
                  child: SvgPicture.asset(
                    'assets/svg/legacy_heartbeat_icon.svg',
                    colorFilter: ColorFilter.mode(
                      colors.textBase,
                      BlendMode.srcIn,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LockerHeaderAction extends StatelessWidget {
  const _LockerHeaderAction({
    required this.onTap,
    required this.child,
    this.label,
  });

  final VoidCallback onTap;
  final Widget child;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(width: 48, height: 48, child: Center(child: child)),
      ),
    );
  }
}

class HomePage extends UploaderPage {
  final String? initialSearchQuery;

  const HomePage({super.key, this.initialSearchQuery});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends UploaderPageState<HomePage>
    with TickerProviderStateMixin, SearchMixin {
  late final _settingsPage = DrawerPage(
    emailNotifier: UserService.instance.emailValueNotifier,
    scaffoldKey: scaffoldKey,
  );
  final scaffoldKey = GlobalKey<ScaffoldState>();
  final _selectedFiles = SelectedFiles();
  final _selectedCollections = SelectedCollections();
  final _scrollController = ScrollController();
  final _keyboardFocusNode = FocusNode();
  bool _isLoading = true;
  bool _hasCompletedInitialLoad = false;
  bool _isSettingsOpen = false;
  bool get _isSyncing => !_hasCompletedInitialLoad || _isLoading;
  bool get _isHomeEmptyState => _error == null && _recentFiles.isEmpty;

  List<Collection> _collections = [];
  List<Collection> _filteredCollections = [];
  List<EnteFile> _recentFiles = [];
  List<EnteFile> _filteredFiles = [];
  final ValueNotifier<List<EnteFile>> _displayedFilesNotifier = ValueNotifier(
    [],
  );

  String? _error;
  // Accumulated rightward drag distance for the open-drawer swipe.
  double _drawerDragDx = 0;
  late bool _hasSetupLegacyKit;
  final _logger = Logger('HomePage');
  StreamSubscription? _mediaStreamSubscription;
  StreamSubscription<Uri>? _deepLinkSubscription;
  StreamSubscription<TriggerLogoutEvent>? _triggerLogoutSubscription;
  StreamSubscription<CollectionsUpdatedEvent>? _collectionsUpdatedSubscription;
  StreamSubscription<LegacyKitCreatedEvent>? _legacyKitCreatedSubscription;

  @override
  void onFileUploadComplete() {
    _loadCollections();
  }

  @override
  List<Collection> get allCollections => _collections;

  @override
  List<EnteFile> get allFiles => _recentFiles;

  @override
  void onSearchResultsChanged(
    List<Collection> collections,
    List<EnteFile> files,
  ) {
    if (mounted) {
      setState(() {
        _filteredCollections = _filterOutUncategorized(collections);
        _filteredFiles = files;
      });
      _selectedFiles.retainSelection(files);
      _selectedCollections.retainSelection(collections);
    }
  }

  @override
  void onSearchStateChanged(bool isActive) {
    onSearchFilterChanged();
    if (!isActive && mounted) {
      setState(() {
        _filteredCollections = _filterOutUncategorized(_collections);
        _filteredFiles = _recentFiles;
      });
    }
  }

  @override
  void onSearchFilterChanged() {
    if (_selectedFiles.hasSelections) _selectedFiles.clearAll();
    _selectedCollections.clearAll();
  }

  void _startSearchSelection(SearchScope scope) {
    searchFocusNode.unfocus();
    updateSearchScope(scope);
  }

  List<Collection> _filterOutUncategorized(List<Collection> collections) {
    return CollectionSortUtil.filterAndSortCollections(
      collections,
      Configuration.instance.getUserID()!,
    );
  }

  void _handleMissingRecoveryKey() {
    final config = Configuration.instance;
    if (!config.hasConfiguredAccount()) {
      return;
    }
    final keyAttributes = config.getKeyAttributes();
    if (keyAttributes == null) {
      return;
    }
    if (keyAttributes.recoveryKeyEncryptedWithMasterKey.isEmpty ||
        keyAttributes.recoveryKeyDecryptionNonce.isEmpty) {
      Bus.instance.fire(TriggerLogoutEvent());
    }
  }

  @override
  void initState() {
    super.initState();
    RecoveryKeyPage.resumeSignup(context, Configuration.instance);

    _hasSetupLegacyKit = LocalSettings.instance.hasSetupLegacyKit;

    _loadCollections();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Future.delayed(const Duration(milliseconds: 1000), () {
          if (mounted) {
            initializeSharing();
          }
        });
      }
    });

    _initDeepLinks();

    if (widget.initialSearchQuery != null &&
        widget.initialSearchQuery!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future.delayed(const Duration(milliseconds: 100), () {
          if (mounted) {
            activateSearchWithQuery(widget.initialSearchQuery!);
          }
        });
      });
    }

    _collectionsUpdatedSubscription = Bus.instance
        .on<CollectionsUpdatedEvent>()
        .listen((event) async {
          await _loadCollections();
        });

    _triggerLogoutSubscription = Bus.instance.on<TriggerLogoutEvent>().listen((
      event,
    ) async {
      await _autoLogoutAlert();
    });

    _legacyKitCreatedSubscription = Bus.instance
        .on<LegacyKitCreatedEvent>()
        .listen((_) => unawaited(_evaluateLegacyKit()));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _handleMissingRecoveryKey();
      }
    });
  }

  Future<void> _evaluateLegacyKit() async {
    if (_hasSetupLegacyKit) return;
    if (await hasLegacyKit() != true) return;
    await LocalSettings.instance.setHasSetupLegacyKit(true);
    if (!mounted) return;
    setState(() => _hasSetupLegacyKit = true);
  }

  @override
  void dispose() {
    _keyboardFocusNode.dispose();
    _scrollController.dispose();
    _displayedFilesNotifier.dispose();
    _selectedFiles.dispose();
    _selectedCollections.dispose();
    _deepLinkSubscription?.cancel();
    _triggerLogoutSubscription?.cancel();
    _collectionsUpdatedSubscription?.cancel();
    _legacyKitCreatedSubscription?.cancel();
    disposeSharing();
    super.dispose();
  }

  Future<void> _autoLogoutAlert() async {
    if (!mounted) return;

    final navigator = Navigator.of(context);
    final l10n = context.strings;

    await showBottomSheetComponent(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => BottomSheetComponent(
        title: l10n.sessionExpired,
        message: l10n.pleaseLoginAgain,
        illustration: LockerBottomSheetIllustration.warningGrey,
        actions: [
          ButtonComponent(
            label: context.strings.ok,
            onTap: () async {
              navigator.pop();
              final dialog = await showLockerProgressDialog(
                context,
                l10n.pleaseWait,
              );
              await Configuration.instance.logout();
              await dialog.hide();
              navigator.popUntil((route) => route.isFirst);
            },
          ),
        ],
        showCloseButton: false,
      ),
    );
  }

  void initializeSharing() {
    _logger.info('Initializing sharing functionality...');

    try {
      _mediaStreamSubscription = ReceiveSharingIntent.instance
          .getMediaStream()
          .listen(
            (List<SharedMediaFile> value) {
              _logger.info(
                'Received shared media files via stream: ${value.length}',
              );
              for (var file in value) {
                _logger.info('Shared file received, type: ${file.type}');
              }
              if (value.isNotEmpty) {
                _handleSharedFiles(value);
              }
            },
            onError: (err) {
              _logger.severe('Error receiving shared media: $err');
            },
          );

      _logger.info('Media stream subscription created successfully');
    } catch (e) {
      _logger.severe('Error setting up media stream: $e');
    }

    _checkInitialSharedContent();
  }

  Future<void> _checkInitialSharedContent() async {
    try {
      _logger.info('Checking for initial shared content...');

      final initialMedia = await ReceiveSharingIntent.instance
          .getInitialMedia();
      _logger.info('Initial media check result: ${initialMedia.length} files');

      if (initialMedia.isNotEmpty) {
        _logger.info(
          'Found initial shared media files: ${initialMedia.length}',
        );
        for (var file in initialMedia) {
          _logger.info('Initial shared file, type: ${file.type}');
        }
        await _handleSharedFiles(initialMedia);
      } else {
        _logger.info('No initial shared media files found');
      }
    } catch (e) {
      _logger.severe('Error checking initial shared content: $e');
    }
  }

  Future<void> _handleSharedFiles(List<SharedMediaFile> sharedFiles) async {
    _logger.info('_handleSharedFiles called with ${sharedFiles.length} files');

    if (!mounted) {
      _logger.warning('Context not mounted, cannot handle shared files');
      return;
    }

    try {
      final files = <File>[];
      final seen = <String>{};
      var skippedCount = 0;
      for (final sharedFile in sharedFiles) {
        if (seen.contains(sharedFile.path)) {
          skippedCount++;
          continue;
        }
        final file = File(sharedFile.path);
        try {
          final reader = await file.open();
          try {
            await reader.read(1);
          } finally {
            await reader.close();
          }
          seen.add(sharedFile.path);
          files.add(file);
        } on FileSystemException {
          // The plugin also labels files with captions as text; probe them first.
          if (sharedFile.type != SharedMediaType.text &&
              sharedFile.type != SharedMediaType.url &&
              sharedFile.type != SharedMediaType.mailto) {
            skippedCount++;
          }
        }
      }
      if (!mounted) return;

      if (skippedCount > 0) {
        _logger.warning('Skipped $skippedCount unreadable or repeated files');
        await showBottomSheetComponent(
          context: context,
          builder: (sheetContext) => BottomSheetComponent(
            title: context.strings.skippedFiles,
            message: context.strings.sharedFilesSkipped,
            illustration: LockerBottomSheetIllustration.warningGrey,
            actions: [
              ButtonComponent(
                label: context.strings.ok,
                onTap: () => Navigator.of(sheetContext).pop(),
              ),
            ],
          ),
        );
      }

      if (mounted && files.isNotEmpty) {
        await uploadFiles(files);
      }
    } catch (e) {
      _logger.severe('Error handling shared files: $e');
      if (mounted) {
        await showBottomSheetComponent(
          context: context,
          builder: (_) => BottomSheetComponent(
            title: context.strings.uploadError,
            message: context.strings.somethingWentWrong,
            illustration: LockerBottomSheetIllustration.warningGrey,
            actions: [
              ButtonComponent(
                label: context.strings.contactSupport,
                onTap: () async {
                  await sendLogs(context, "support@ente.com", postShare: () {});
                },
              ),
            ],
          ),
        );
      }
    } finally {
      await ReceiveSharingIntent.instance.reset();
    }
  }

  void disposeSharing() {
    _mediaStreamSubscription?.cancel();
    ReceiveSharingIntent.instance.reset();
    _logger.info('Sharing functionality disposed');
  }

  Future<void> _initDeepLinks() async {
    final appLinks = AppLinks();

    try {
      final initialLink = await appLinks.getInitialLink();
      if (initialLink != null) {
        _logger.info('Initial deep link received');
      }
    } catch (e) {
      _logger.severe('Error getting initial deep link: $e');
    }

    _deepLinkSubscription = appLinks.uriLinkStream.listen(
      (Uri uri) {
        _logger.info('Deep link received via stream');
      },
      onError: (err) {
        _logger.severe('Error receiving deep link: $err');
      },
    );
  }

  Future<void> _loadCollections() async {
    final shouldShowLoading =
        _collections.isEmpty && _recentFiles.isEmpty && !_isLoading;

    try {
      if (mounted && (shouldShowLoading || _error != null)) {
        setState(() {
          if (shouldShowLoading) {
            _isLoading = true;
          }
          _error = null;
        });
      }

      var collections = await CollectionService.instance.getCollections();
      await _loadRecentFiles(collections);

      // Create defaults if initialization ran before the master key was ready.
      final hasCompletedFirstSync = CollectionService.instance
          .hasCompletedFirstSync();
      if (collections.isEmpty && hasCompletedFirstSync) {
        _logger.info("No collections found after sync, setting up defaults");
        await CollectionService.instance.ensureDefaultCollections();
        collections = await CollectionService.instance.getCollections();
        await _loadRecentFiles(collections);
      }

      final sortedCollections = CollectionSortUtil.getSortedCollections(
        collections,
      );

      if (mounted) {
        setState(() {
          _collections = sortedCollections;
          if (!isSearchActive) {
            _filteredCollections = _filterOutUncategorized(sortedCollections);
            _filteredFiles = _recentFiles;
          }
          _isLoading = false;
          _hasCompletedInitialLoad = hasCompletedFirstSync;
        });
        if (isSearchActive) refreshSearch();
        if (_recentFiles.isEmpty) {
          unawaited(_evaluateLegacyKit());
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Error fetching collections: $error';
          _isLoading = false;
          _hasCompletedInitialLoad = CollectionService.instance
              .hasCompletedFirstSync();
        });
      }
    }
  }

  Future<void> _loadRecentFiles(List<Collection> collections) async {
    final allFiles = <EnteFile>[];

    for (final collection in collections) {
      final files = await CollectionService.instance.getFilesInCollection(
        collection,
      );
      allFiles.addAll(files);
    }

    final uniqueFiles = <EnteFile>[];
    final seenHashes = <String>{};
    final seenIds = <int>{};

    for (final file in allFiles) {
      bool isDuplicate = false;

      if (file.hash != null && seenHashes.contains(file.hash)) {
        isDuplicate = true;
      } else if (file.uploadedFileID != null &&
          seenIds.contains(file.uploadedFileID)) {
        isDuplicate = true;
      }

      if (!isDuplicate) {
        uniqueFiles.add(file);
        if (file.hash != null) seenHashes.add(file.hash!);
        if (file.uploadedFileID != null) seenIds.add(file.uploadedFileID!);
      }
    }

    uniqueFiles.sort((a, b) {
      final timeA = a.updationTime ?? a.modificationTime ?? 0;
      final timeB = b.updationTime ?? b.modificationTime ?? 0;
      return timeB.compareTo(timeA);
    });

    _recentFiles = uniqueFiles;
  }

  void _handleSearchChange(String query) {
    updateSearchQuery(query);
  }

  void _handleClearSearch() {
    searchController.clear();
    searchFocusNode.unfocus();

    dismissSearch();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return UserDetailsStateWidget(
      child: ListenableBuilder(
        listenable: Listenable.merge([_selectedFiles, _selectedCollections]),
        builder: (context, _) {
          final hasSelection =
              _selectedFiles.hasSelections ||
              _selectedCollections.hasSelections;
          return PopScope(
            canPop: !isSearchActive && !_isSettingsOpen && !hasSelection,
            onPopInvokedWithResult: (didPop, result) async {
              if (didPop) {
                return;
              }

              if (hasSelection) {
                onSearchFilterChanged();
                return;
              }

              if (isSearchActive) {
                _handleClearSearch();
                return;
              }

              if (_isSettingsOpen) {
                scaffoldKey.currentState!.closeDrawer();
                return;
              }
            },
            child: KeyboardListener(
              focusNode: _keyboardFocusNode,
              onKeyEvent: handleKeyEvent,
              child: Scaffold(
                key: scaffoldKey,
                backgroundColor: colors.backgroundBase,
                drawer: Drawer(
                  width: 428,
                  backgroundColor: colors.backgroundBase,
                  child: _settingsPage,
                ),
                drawerEnableOpenDragGesture: false,
                onDrawerChanged: (isOpened) {
                  _isSettingsOpen = isOpened;
                  if (isOpened) {
                    Bus.instance.fire(OpenedSettingsEvent());
                  }
                },
                bottomNavigationBar: isSearchActive
                    ? SafeArea(
                        top: false,
                        child: UnconstrainedBox(
                          constrainedAxis: Axis.horizontal,
                          child: searchScope == SearchScope.collections
                              ? CollectionSelectionOverlayBar(
                                  selectedCollections: _selectedCollections,
                                  collections: _filteredCollections,
                                )
                              : FileSelectionOverlayBar(
                                  selectedFiles: _selectedFiles,
                                  files: _filteredFiles,
                                  scrollController: _scrollController,
                                ),
                        ),
                      )
                    : null,
                body: Stack(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragStart: (_) => _drawerDragDx = 0,
                      onHorizontalDragUpdate: (details) =>
                          _drawerDragDx += details.delta.dx,
                      onHorizontalDragEnd: (details) {
                        final velocity = details.primaryVelocity ?? 0;
                        if (_drawerDragDx > 60 || velocity > 150) {
                          scaffoldKey.currentState?.openDrawer();
                        }
                      },
                      child: _buildHomeContent(),
                    ),
                    if (!isSearchActive)
                      ValueListenableBuilder<List<EnteFile>>(
                        valueListenable: _displayedFilesNotifier,
                        builder: (context, displayedFiles, _) {
                          return FileSelectionOverlayBar(
                            selectedFiles: _selectedFiles,
                            files: displayedFiles.isNotEmpty
                                ? displayedFiles
                                : _recentFiles,
                            scrollController: _scrollController,
                          );
                        },
                      ),
                  ],
                ),
                floatingActionButton: isSearchActive || _isHomeEmptyState
                    ? null
                    : ListenableBuilder(
                        listenable: _selectedFiles,
                        builder: (context, _) {
                          if (_selectedFiles.files.isNotEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _buildScannerFab(colors),
                              const SizedBox(height: 14),
                              FloatingActionButton(
                                tooltip: context.strings.addItem(count: 1),
                                onPressed: () =>
                                    _openSavePage(includeScanner: false),
                                shape: const CircleBorder(),
                                backgroundColor: colors.primary,
                                elevation: 0,
                                child: HugeIcon(
                                  icon: HugeIcons.strokeRoundedPlusSign,
                                  color: colors.specialWhite,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              EmptyStateWidget(
                assetPath: 'assets/empty_state.png',
                title: context.strings.somethingWentWrong,
                subtitle: _error!,
                showBorder: false,
              ),
              const SizedBox(height: 20),
              ButtonComponent(
                label: context.strings.retry,
                onTap: _loadCollections,
              ),
            ],
          ),
        ),
      );
    }

    if (isSearchActive) {
      return SingleChildScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        child: SearchResultView(
          collections: _filteredCollections,
          files: _filteredFiles,
          searchQuery: searchQuery,
          isHomePage: true,
          selectedFiles: _selectedFiles,
          selectedCollections: _selectedCollections,
          onFileSelectionStarted: () =>
              _startSearchSelection(SearchScope.items),
          onCollectionSelectionStarted: () =>
              _startSearchSelection(SearchScope.collections),
          searchScope: searchScope,
          onScopeChanged: updateSearchScope,
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final scrollBottomPadding = MediaQuery.of(context).padding.bottom + 120;

        return _recentFiles.isEmpty
            ? _buildEmptyState(scrollBottomPadding)
            : SingleChildScrollView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.only(
                  left: 16.0,
                  right: 16.0,
                  top: 0,
                  bottom: scrollBottomPadding,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const LegacySetupBanner(),
                    RecentsSectionWidget(
                      collections: _collections,
                      recentFiles: _recentFiles,
                      loadCollectionIDsByFileID:
                          CollectionService.instance.getCollectionIDsByFileID,
                      selectedFiles: _selectedFiles,
                      displayedFilesNotifier: _displayedFilesNotifier,
                    ),
                  ],
                ),
              );
      },
    );
  }

  Widget _buildEmptyState(double scrollBottomPadding) {
    if (!_isSyncing) {
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(
          left: Spacing.xl,
          right: Spacing.xl,
          bottom: scrollBottomPadding,
        ),
        child: SaveToLockerEmptyStateWidget(
          onUploadDocument: addFile,
          onUploadFiles: uploadFiles,
        ),
      );
    }
    return SizedBox.expand(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: HomeEmptyStateWidget(
            isLoading: _isSyncing,
            onSetupLegacy: () => openLegacyFromHome(context),
            onSaveToLocker: () => _openSavePage(includeScanner: true),
          ),
        ),
      ),
    );
  }

  Widget _buildHomeContent() {
    return Column(
      children: [
        LockerHomeHeader(
          scaffoldKey: scaffoldKey,
          onLegacyTapped: () => unawaited(openLegacyFromHome(context)),
          isSyncing: _isSyncing,
        ),
        _buildSearchBar(),
        Expanded(child: _buildBody()),
      ],
    );
  }

  Widget _buildSearchBar() {
    final colors = context.componentColors;
    final showClearIcon =
        isSearchActive || searchController.text.trim().isNotEmpty;

    return Padding(
      padding: EdgeInsets.only(
        left: Spacing.lg,
        top: Spacing.lg,
        right: Spacing.lg,
        bottom: isSearchActive ? Spacing.xxl : Spacing.xl,
      ),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
          if (!isSearchActive) {
            activateSearchWithQuery('');
          }
        },
        child: TextInputComponent(
          controller: searchController,
          focusNode: searchFocusNode,
          hintText: context.strings.documentSearchHint,
          onChanged: _handleSearchChange,
          autocorrect: false,
          enableSuggestions: false,
          shouldUnfocusOnClearOrSubmit: true,
          prefix: HugeIcon(
            icon: HugeIcons.strokeRoundedSearch01,
            color: colors.primary,
            size: 20,
            strokeWidth: 1.75,
          ),
          suffix: showClearIcon
              ? HugeIcon(
                  icon: HugeIcons.strokeRoundedCancel01,
                  color: colors.textLight,
                  size: 18,
                )
              : null,
          onSuffixTap: showClearIcon ? _handleClearSearch : null,
        ),
      ),
    );
  }

  void _openSavePage({required bool includeScanner}) {
    showSaveBottomSheet(
      context,
      onUploadDocument: addFile,
      onUploadFiles: uploadFiles,
      includeScanner: includeScanner,
    );
  }

  Widget _buildScannerFab(ColorTokens colors) {
    return SizedBox(
      width: 56,
      child: Center(
        child: Semantics(
          button: true,
          label: context.strings.scanDocumentTitle,
          child: FABComponent(
            variant: FABComponentVariant.outlined,
            icon: HugeIcon(
              icon: HugeIcons.strokeRoundedCamera01,
              color: colors.primary,
              size: 24,
            ),
            onTap: _openScanner,
          ),
        ),
      ),
    );
  }

  void _openScanner() {
    handleSaveOption(
      context,
      SaveOptionType.scanDocument,
      onUploadDocument: addFile,
      onUploadFiles: uploadFiles,
    );
  }
}
