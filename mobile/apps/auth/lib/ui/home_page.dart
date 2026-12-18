import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:collection/collection.dart';
import 'package:ente_accounts/pages/recovery_key_page.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/codes_updated_event.dart';
import 'package:ente_auth/events/icons_changed_event.dart';
import 'package:ente_auth/events/multi_select_action_requested_event.dart';
import 'package:ente_auth/events/trigger_logout_event.dart';
import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/models/watch/state.dart';
import 'package:ente_auth/onboarding/view/common/tag_chip.dart';
import 'package:ente_auth/onboarding/view/setup_enter_secret_key_page.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/local_backup_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/services/watch/service.dart';
import 'package:ente_auth/store/code_display_store.dart';
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/ui/account/logout_dialog.dart';
import 'package:ente_auth/ui/code_error_widget.dart';
import 'package:ente_auth/ui/code_widget.dart';
import 'package:ente_auth/ui/components/auth_qr_dialog.dart';
import 'package:ente_auth/ui/components/auth_selection_action_button.dart';
import 'package:ente_auth/ui/components/dialog_widget.dart';
import 'package:ente_auth/ui/components/horizontal_scroll_area.dart';
import 'package:ente_auth/ui/components/note_dialog.dart';
import 'package:ente_auth/ui/custom_icon_page.dart';
import 'package:ente_auth/ui/home/add_tag_sheet.dart';
import 'package:ente_auth/ui/home/coach_mark_widget.dart';
import 'package:ente_auth/ui/home/code_filter.dart';
import 'package:ente_auth/ui/home/edit_tags_page.dart';
import 'package:ente_auth/ui/home/home_empty_state.dart';
import 'package:ente_auth/ui/home/shortcuts.dart';
import 'package:ente_auth/ui/home/widgets/auth_logo_widget.dart';
import 'package:ente_auth/ui/home/widgets/home_search_field.dart';
import 'package:ente_auth/ui/reorder_codes_page.dart';
import 'package:ente_auth/ui/scanner_page.dart';
import 'package:ente_auth/ui/settings/data/import/google_auth_import.dart';
import 'package:ente_auth/ui/settings/data/import/import_success.dart';
import 'package:ente_auth/ui/settings/watch_settings_page.dart';
import 'package:ente_auth/ui/settings_page.dart';
import 'package:ente_auth/ui/share/code_share.dart';
import 'package:ente_auth/ui/sort_option_menu.dart';
import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:ente_auth/utils/code_sort.dart';
import 'package:ente_auth/utils/debug_code_deep_link.dart';
import 'package:ente_auth/utils/dialog_util.dart';
import 'package:ente_auth/utils/gallery_import_util.dart';
import 'package:ente_auth/utils/platform_util.dart';
import 'package:ente_auth/utils/toast_util.dart';
import 'package:ente_auth/utils/totp_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_lock_screen/local_authentication_service.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/components/buttons/button_widget.dart';
import 'package:ente_ui/components/buttons/models/button_type.dart';
import 'package:ente_ui/components/loading_widget.dart';
import 'package:ente_ui/pages/base_home_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' as widgets;
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:move_to_background/move_to_background.dart';
import 'package:window_manager/window_manager.dart';

class HomePage extends BaseHomePage {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

String addedCodeFocusSearchQuery(Code code) {
  return code.issuer.trim().isNotEmpty ? code.issuer : code.account;
}

final homeRouteObserver = RouteObserver<ModalRoute<void>>();

class _HomePageState extends State<HomePage> with RouteAware {
  final _codeDisplayStore = CodeDisplayStore.instance;
  late final _settingsPage = SettingsPage(
    emailNotifier: UserService.instance.emailValueNotifier,
    scaffoldKey: scaffoldKey,
  );
  bool _hasLoaded = false;
  bool _isSettingsOpen = false;
  bool _isImportingFromGallery = false;
  final Logger _logger = Logger("HomePage");
  final scaffoldKey = GlobalKey<ScaffoldState>();

  late FocusNode searchBoxFocusNode;

  final TextEditingController _textController = TextEditingController();
  final bool _autoFocusSearch = PreferenceService.instance
      .shouldAutoFocusOnSearchBar();
  bool _showSearchBox = false;
  String get _searchText => _textController.text;
  List<Code>? _allCodes;
  List<String> tags = [];
  List<Code> _filteredCodes = [];
  StreamSubscription<CodesUpdatedEvent>? _streamSubscription;
  StreamSubscription<String>? _deepLinkSubscription;
  StreamSubscription<TriggerLogoutEvent>? _triggerLogoutEvent;
  StreamSubscription<IconsChangedEvent>? _iconsChangedEvent;
  StreamSubscription<MultiSelectActionRequestedEvent>?
  _multiSelectActionSubscription;
  String? _promptedWatchRequest;
  late CodeFilter _filter;
  List<CodeFilter> get _filters => [
    CodeFilter.all,
    ...tags.map(CodeFilter.tag),
    if (tags.isNotEmpty) CodeFilter.untagged,
    if (hasTrashedCodes) CodeFilter.trash,
  ];
  final _tagChipKeys = <CodeFilter, GlobalKey>{};
  double _swipeDistance = 0;
  bool get _isTrashOpen => _filter == CodeFilter.trash;
  bool hasTrashedCodes = false;
  bool hasNonTrashedCodes = false;
  bool isCompactMode = false;

  late CodeSortKey _codeSortKey;
  final Set<LogicalKeyboardKey> _pressedKeys = <LogicalKeyboardKey>{};
  final FocusNode _firstItemFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    RecoveryKeyPage.resumeSignup(context, Configuration.instance);
    _codeSortKey = PreferenceService.instance.codeSortKey();
    final savedTag = PreferenceService.instance.lastSelectedTag;
    _filter = savedTag.isEmpty ? CodeFilter.all : CodeFilter.tag(savedTag);
    _textController.addListener(_applyFilteringAndRefresh);
    _loadCodes();
    LocalBackupService.instance.triggerDailyBackupIfNeeded().ignore();
    _streamSubscription = Bus.instance.on<CodesUpdatedEvent>().listen((event) {
      _loadCodes();
    });
    _multiSelectActionSubscription = Bus.instance
        .on<MultiSelectActionRequestedEvent>()
        .listen(_handleMultiSelectAction);
    _triggerLogoutEvent = Bus.instance.on<TriggerLogoutEvent>().listen((
      event,
    ) async {
      if (!mounted) return;
      await autoLogoutAlert(context);
    });

    _initDeepLinks();
    Future.delayed(
      const Duration(seconds: 1),
      () async => await CodeStore.instance.importOfflineCodes(),
    );
    _iconsChangedEvent = Bus.instance.on<IconsChangedEvent>().listen((event) {
      setState(() {});
    });
    _showSearchBox = _autoFocusSearch;

    searchBoxFocusNode = FocusNode();
    ServicesBinding.instance.keyboard.addHandler(_handleKeyEvent);
    if (WatchService.isSupported) {
      WatchService.instance.addListener(_onWatchChanged);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (WatchService.isSupported) {
      homeRouteObserver.subscribe(this, ModalRoute.of(context)!);
    }
  }

  @override
  void didPush() => _checkWatchRequest();

  @override
  void didPopNext() => _checkWatchRequest();

  void _checkWatchRequest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onWatchChanged();
    });
  }

  void _onWatchChanged() {
    final service = WatchService.instance;
    final request = service.state.requestID;
    if (service.state.phase != WatchPhase.approval ||
        request == null ||
        request == _promptedWatchRequest ||
        !service.isUnlocked ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _promptedWatchRequest = request;
    unawaited(_offerWatchSharing());
  }

  Future<void> _offerWatchSharing() async {
    final result = await showChoiceActionSheet(
      context,
      title: pendingTranslation("Share codes with your watch?"),
      body: pendingTranslation(
        "Your watch keeps a copy of all your codes so they work without your phone.",
      ),
      firstButtonLabel: pendingTranslation("Share codes"),
      secondButtonLabel: pendingTranslation("Not now"),
    );
    if (result?.action != ButtonAction.first || !mounted) return;
    try {
      await changeWatchSharing(context, WatchService.instance.approve);
    } on Object catch (error) {
      if (mounted) showToast(context, watchErrorMessage(error));
    }
  }

  void _onAddTagPressed() {
    final selectedIds = _codeDisplayStore.selectedCodeIds.value;
    final selectedCodes =
        _allCodes
            ?.where((c) => selectedIds.contains(c.selectionKey))
            .toList() ??
        [];

    if (selectedCodes.isEmpty) return;

    showBottomSheetComponent<void>(
      context: context,
      builder: (_) {
        return AddTagSheet(selectedCodes: selectedCodes);
      },
    ).then((_) {
      _codeDisplayStore.clearSelection();
    });
  }

  Future<void> _saveCodesWithSingleSync(List<Code> updatedCodes) async {
    if (updatedCodes.isEmpty) {
      return;
    }
    final results = await Future.wait(
      updatedCodes.map(
        (code) => CodeStore.instance.addCode(code, shouldSync: false),
      ),
    );
    if (results.any((result) => result != AddResult.duplicate)) {
      AuthenticatorService.instance.onlineSync().ignore();
    }
  }

  Future<void> _onRestoreSelectedPressed() async {
    final selectedIds = _codeDisplayStore.selectedCodeIds.value;
    if (selectedIds.isEmpty) return;

    FocusScope.of(context).requestFocus();

    try {
      final codesToRestore =
          _allCodes
              ?.where((c) => selectedIds.contains(c.selectionKey))
              .toList() ??
          [];
      final updatedCodes = codesToRestore
          .map(
            (code) =>
                code.copyWith(display: code.display.copyWith(trashed: false)),
          )
          .toList();
      await _saveCodesWithSingleSync(updatedCodes);
    } catch (e) {
      if (mounted) {
        showGenericErrorDialog(context: context, error: e).ignore();
      }
    } finally {
      _codeDisplayStore.clearSelection();
    }
  }

  Future<void> _onDeleteForeverPressed() async {
    final l10n = context.strings;
    final selectedIds = _codeDisplayStore.selectedCodeIds.value;
    if (selectedIds.isEmpty) return;

    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.deleteCodeAuthMessage,
        );

    if (!isAuthSuccessful) return;

    if (!mounted) return;
    FocusScope.of(context).requestFocus();
    if (!mounted) return;
    await showChoiceActionSheet(
      context,
      title: l10n.deleteCodeTitle,
      body: l10n.deleteCodeMessage,
      firstButtonLabel: l10n.delete,
      isCritical: true,
      firstButtonOnTap: () async {
        try {
          final codesToDelete =
              _allCodes
                  ?.where((c) => selectedIds.contains(c.selectionKey))
                  .toList() ??
              [];
          for (final code in codesToDelete) {
            await CodeStore.instance.removeCode(code);
          }
        } catch (e) {
          if (mounted) {
            showGenericErrorDialog(context: context, error: e).ignore();
          }
        } finally {
          _codeDisplayStore.clearSelection();
        }
      },
    );
  }

  Widget _buildTrashSelectActions() {
    final colors = context.componentColors;
    return Container(
      decoration: BoxDecoration(
        color: colors.fillLight,
        borderRadius: BorderRadius.circular(Radii.sheet),
      ),
      child: Row(
        children: [
          _buildActionButton(
            context.strings.restore,
            _onRestoreSelectedPressed,
            semanticsIdentifier: 'auth_selection_restore',
            iconWidget: HugeIcon(
              icon: HugeIcons.strokeRoundedRestoreBin,
              size: 21,
              color: context.componentColors.textBase,
            ),
          ),
          _buildActionButton(
            context.strings.delete,
            _onDeleteForeverPressed,
            semanticsIdentifier: 'auth_selection_delete_forever',
            iconWidget: HugeIcon(
              icon: HugeIcons.strokeRoundedDelete04,
              size: 21,
              color: context.componentColors.textBase,
            ),
            isDestructive: true,
          ),
        ],
      ),
    );
  }

  List<Code> _selectedCodesForContextMenu() {
    final selectedIds = _codeDisplayStore.selectedCodeIds.value;
    if (selectedIds.isEmpty) return const <Code>[];

    return _allCodes
            ?.where((code) => selectedIds.contains(code.selectionKey))
            .toList() ??
        const <Code>[];
  }

  Future<void> _onPinSelectedPressed() async {
    final selectedIds = _codeDisplayStore.selectedCodeIds.value;
    if (selectedIds.isEmpty) return;

    final codesToUpdate =
        _allCodes
            ?.where((c) => selectedIds.contains(c.selectionKey))
            .toList() ??
        [];
    if (codesToUpdate.isEmpty) return;

    try {
      final bool allArePinned = codesToUpdate.every((code) => code.isPinned);
      final updatedCodes = <Code>[];

      if (allArePinned) {
        for (final code in codesToUpdate) {
          updatedCodes.add(
            code.copyWith(display: code.display.copyWith(pinned: false)),
          );
        }

        if (codesToUpdate.length == 1) {
          showToast(
            context,
            context.strings.unpinnedCodeMessage(
              code: codesToUpdate.first.issuer,
            ),
          );
        } else {
          showToast(
            context,
            context.strings.unpinnedCount(count: codesToUpdate.length),
          );
        }
      } else {
        int pinnedCount = 0;
        for (final code in codesToUpdate) {
          if (!code.isPinned) {
            updatedCodes.add(
              code.copyWith(display: code.display.copyWith(pinned: true)),
            );
            pinnedCount++;
          }
        }

        if (pinnedCount == 1) {
          final pinnedCode = codesToUpdate.firstWhere((c) => !c.isPinned);
          showToast(
            context,
            context.strings.pinnedCodeMessage(code: pinnedCode.issuer),
          );
        } else if (pinnedCount > 0) {
          showToast(context, context.strings.pinnedCount(count: pinnedCount));
        }
      }

      await _saveCodesWithSingleSync(updatedCodes);
    } catch (e, s) {
      _logger.severe('Failed to update pin state for selected code(s)', e, s);
      if (mounted) {
        showGenericErrorDialog(context: context, error: e).ignore();
      }
    } finally {
      _codeDisplayStore.clearSelection();
    }
  }

  Future<void> _onUnpinSelectedPressed() async {
    final selectedIds = _codeDisplayStore.selectedCodeIds.value;
    if (selectedIds.isEmpty) return;

    final codesToUpdate =
        _allCodes
            ?.where((c) => selectedIds.contains(c.selectionKey))
            .toList() ??
        [];
    if (codesToUpdate.isEmpty) return;

    try {
      int unpinnedCount = 0;
      final updatedCodes = <Code>[];
      for (final code in codesToUpdate) {
        if (code.isPinned) {
          updatedCodes.add(
            code.copyWith(display: code.display.copyWith(pinned: false)),
          );
          unpinnedCount++;
        }
      }

      if (unpinnedCount == 1) {
        final unpinnedCode = codesToUpdate.firstWhere((c) => c.isPinned);
        showToast(
          context,
          context.strings.unpinnedCodeMessage(code: unpinnedCode.issuer),
        );
      } else if (unpinnedCount > 0) {
        showToast(context, context.strings.unpinnedCount(count: unpinnedCount));
      }

      await _saveCodesWithSingleSync(updatedCodes);
    } catch (e, s) {
      _logger.severe('Failed to unpin selected code(s)', e, s);
      if (mounted) {
        showGenericErrorDialog(context: context, error: e).ignore();
      }
    } finally {
      _codeDisplayStore.clearSelection();
    }
  }

  Future<void> _onTrashSelectedPressed() async {
    final l10n = context.strings;
    final selectedIds = _codeDisplayStore.selectedCodeIds.value;
    if (selectedIds.isEmpty) return;

    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.deleteCodeAuthMessage,
        );
    if (!isAuthSuccessful) return;

    if (!mounted) return;
    FocusScope.of(context).requestFocus();
    if (!mounted) return;
    await showChoiceActionSheet(
      context,
      title: l10n.trashCode,
      body: (() {
        if (selectedIds.length == 1) {
          final code = _allCodes!.firstWhere(
            (c) => c.selectionKey == selectedIds.first,
          );
          final issuerAccount = code.account.isNotEmpty
              ? '${code.issuer} (${code.account})'
              : code.issuer;
          return l10n.trashCodeMessage(account: issuerAccount);
        } else {
          return l10n.moveMultipleToTrashMessage(count: selectedIds.length);
        }
      })(),
      firstButtonLabel: l10n.trash,
      isCritical: true,
      firstButtonOnTap: () async {
        try {
          final codesToTrash =
              _allCodes
                  ?.where((c) => selectedIds.contains(c.selectionKey))
                  .toList() ??
              [];
          final updatedCodes = codesToTrash
              .map(
                (code) => code.copyWith(
                  display: code.display.copyWith(trashed: true),
                ),
              )
              .toList();
          await _saveCodesWithSingleSync(updatedCodes);
        } catch (e) {
          _logger.severe('Failed to trash code(s): ${e.toString()}');
          if (mounted) {
            showGenericErrorDialog(context: context, error: e).ignore();
          }
        } finally {
          _codeDisplayStore.clearSelection();
        }
      },
    );
  }

  Future<void> _onEditPressed(Code code) async {
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.editCodeAuthMessage,
        );
    await PlatformUtil.refocusWindows();
    if (!isAuthSuccessful) return;

    _codeDisplayStore.clearSelection();
    if (!mounted) return;
    final Code? updatedCode = await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (BuildContext context) {
          return SetupEnterSecretKeyPage(code: code);
        },
      ),
    );

    if (updatedCode != null) {
      await CodeStore.instance.addCode(updatedCode);
    }
  }

  Future<void> _onSharePressed(Code code) async {
    if (!code.type.canShareCodes) {
      return;
    }
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.authenticateGeneric,
        );
    await PlatformUtil.refocusWindows();
    if (!isAuthSuccessful) return;

    _codeDisplayStore.clearSelection();
    if (!mounted) return;
    showShareDialog(context, code);
  }

  Future<void> _onShowQrPressed(Code code) async {
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(context, context.strings.showQRAuthMessage);
    await PlatformUtil.refocusWindows();
    if (!isAuthSuccessful) return;

    _codeDisplayStore.clearSelection();
    await _showQrSheet(code);
  }

  Future<void> _showQrSheet(Code code) async {
    final qrData = code.rawData
        .replaceAll('algorithm=Algorithm.', 'algorithm=')
        .replaceAll('algorithm=sha1', 'algorithm=SHA1')
        .replaceAll('algorithm=sha256', 'algorithm=SHA256')
        .replaceAll('algorithm=sha512', 'algorithm=SHA512');

    if (!mounted) return;
    await showBottomSheetComponent<void>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) {
        return AuthQrDialog(
          data: qrData,
          title: code.issuer,
          subtitle: code.account,
          shareFileName: 'ente_auth_qr_${code.account}.png',
          shareText: 'QR code for ${code.account}',
          dialogTitle: dialogContext.strings.qrCode,
          shareButtonText: dialogContext.strings.share,
        );
      },
    );
  }

  Widget _buildActionButton(
    String label,
    VoidCallback onTap, {
    IconData? icon,
    Widget? iconWidget,
    bool isDestructive = false,
    String? semanticsIdentifier,
  }) {
    return Expanded(
      child: AuthSelectionActionButton(
        label: label,
        onTap: onTap,
        icon: iconWidget ?? Icon(icon, size: IconSizes.medium),
        isDestructive: isDestructive,
        semanticsIdentifier: semanticsIdentifier,
      ),
    );
  }

  Widget _buildSingleSelectActions(Code code) {
    final colors = context.componentColors;
    return Column(
      key: const ValueKey('single_select_actions'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _buildActionButton(
              context.strings.edit,
              () => _onEditPressed(code),
              iconWidget: HugeIcon(
                icon: HugeIcons.strokeRoundedEdit03,
                size: 21,
                color: context.componentColors.textBase,
              ),
            ),
            const SizedBox(width: 10),
            if (code.type.canShareCodes) ...[
              _buildActionButton(
                context.strings.share,
                () => _onSharePressed(code),
                iconWidget: HugeIcon(
                  icon: HugeIcons.strokeRoundedNavigation03,
                  size: 21,
                  color: context.componentColors.textBase,
                ),
              ),
              const SizedBox(width: 10),
            ],
            _buildActionButton(
              context.strings.qrCode,
              () => _onShowQrPressed(code),
              iconWidget: HugeIcon(
                icon: HugeIcons.strokeRoundedQrCode,
                size: 21,
                color: context.componentColors.textBase,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          decoration: BoxDecoration(
            color: colors.fillLight,
            borderRadius: BorderRadius.circular(Radii.sheet),
          ),
          child: Row(
            children: [
              ValueListenableBuilder<Set<String>>(
                valueListenable: _codeDisplayStore.selectedCodeIds,
                builder: (context, selectedIds, child) {
                  if (selectedIds.isEmpty) {
                    return const Expanded(child: SizedBox.shrink());
                  }
                  final selectedCodes =
                      _allCodes
                          ?.where((c) => selectedIds.contains(c.selectionKey))
                          .toList() ??
                      [];
                  if (selectedCodes.isEmpty) {
                    return const Expanded(child: SizedBox.shrink());
                  }
                  final bool allArePinned = selectedCodes.every(
                    (code) => code.isPinned,
                  );

                  return _buildActionButton(
                    allArePinned
                        ? context.strings.unpinText
                        : context.strings.pinText,
                    _onPinSelectedPressed,
                    iconWidget: HugeIcon(
                      icon: allArePinned
                          ? HugeIcons.strokeRoundedPinOff
                          : HugeIcons.strokeRoundedPin,
                      size: 21,
                      color: context.componentColors.textBase,
                    ),
                  );
                },
              ),
              _buildActionButton(
                context.strings.addTag,
                _onAddTagPressed,
                semanticsIdentifier: 'auth_selection_add_tag',
                iconWidget: HugeIcon(
                  icon: HugeIcons.strokeRoundedTags,
                  size: 21,
                  color: context.componentColors.textBase,
                ),
              ),
              _buildActionButton(
                context.strings.trash,
                _onTrashSelectedPressed,
                iconWidget: HugeIcon(
                  icon: HugeIcons.strokeRoundedDelete02,
                  size: 21,
                  color: context.componentColors.textBase,
                ),
                isDestructive: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMultiSelectActions(Set<String> selectedIds) {
    final colors = context.componentColors;
    return Container(
      key: const ValueKey('multi_select_actions'),
      decoration: BoxDecoration(
        color: colors.fillLight,
        borderRadius: BorderRadius.circular(Radii.sheet),
      ),
      child: ValueListenableBuilder<Set<String>>(
        valueListenable: _codeDisplayStore.selectedCodeIds,
        builder: (context, selectedIds, child) {
          if (selectedIds.isEmpty) return const SizedBox.shrink();

          final selectedCodes =
              _allCodes
                  ?.where((c) => selectedIds.contains(c.selectionKey))
                  .toList() ??
              [];
          if (selectedCodes.isEmpty) return const SizedBox.shrink();

          final bool allArePinned = selectedCodes.every(
            (code) => code.isPinned,
          );
          final bool isMixed =
              !allArePinned && !selectedCodes.every((code) => !code.isPinned);

          if (isMixed) {
            return Row(
              children: [
                _buildActionButton(
                  context.strings.pinText,
                  _onPinSelectedPressed,
                  iconWidget: HugeIcon(
                    icon: HugeIcons.strokeRoundedPin,
                    size: 21,
                    color: context.componentColors.textBase,
                  ),
                ),
                _buildActionButton(
                  context.strings.unpinText,
                  _onUnpinSelectedPressed,
                  iconWidget: HugeIcon(
                    icon: HugeIcons.strokeRoundedPinOff,
                    size: 21,
                    color: context.componentColors.textBase,
                  ),
                ),
                _buildActionButton(
                  context.strings.addTag,
                  _onAddTagPressed,
                  semanticsIdentifier: 'auth_selection_add_tag',
                  iconWidget: HugeIcon(
                    icon: HugeIcons.strokeRoundedTags,
                    size: 21,
                    color: context.componentColors.textBase,
                  ),
                ),
                _buildActionButton(
                  context.strings.trash,
                  _onTrashSelectedPressed,
                  iconWidget: HugeIcon(
                    icon: HugeIcons.strokeRoundedDelete02,
                    size: 21,
                    color: context.componentColors.textBase,
                  ),
                  isDestructive: true,
                ),
              ],
            );
          } else {
            return Row(
              children: [
                _buildActionButton(
                  allArePinned
                      ? context.strings.unpinText
                      : context.strings.pinText,
                  _onPinSelectedPressed,
                  iconWidget: HugeIcon(
                    icon: allArePinned
                        ? HugeIcons.strokeRoundedPinOff
                        : HugeIcons.strokeRoundedPin,
                    size: 21,
                    color: context.componentColors.textBase,
                  ),
                ),
                _buildActionButton(
                  context.strings.addTag,
                  _onAddTagPressed,
                  semanticsIdentifier: 'auth_selection_add_tag',
                  iconWidget: HugeIcon(
                    icon: HugeIcons.strokeRoundedTags,
                    size: 21,
                    color: context.componentColors.textBase,
                  ),
                ),
                _buildActionButton(
                  context.strings.trash,
                  _onTrashSelectedPressed,
                  iconWidget: HugeIcon(
                    icon: HugeIcons.strokeRoundedDelete02,
                    size: 21,
                    color: context.componentColors.textBase,
                  ),
                  isDestructive: true,
                ),
              ],
            );
          }
        },
      ),
    );
  }

  Widget _buildActionButtons() {
    if (_isTrashOpen) {
      return _buildTrashSelectActions();
    }
    return ValueListenableBuilder<Set<String>>(
      valueListenable: _codeDisplayStore.selectedCodeIds,
      builder: (context, selectedIds, child) {
        if (selectedIds.isEmpty) {
          return const SizedBox.shrink();
        }

        final Widget actionWidget;
        if (selectedIds.length == 1) {
          final selectedCode = _allCodes?.firstWhereOrNull(
            (c) => c.selectionKey == selectedIds.first,
          );
          if (selectedCode == null) return const SizedBox.shrink();
          actionWidget = _buildSingleSelectActions(selectedCode);
        } else {
          actionWidget = _buildMultiSelectActions(selectedIds);
        }
        return AnimatedSize(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
          child: actionWidget,
        );
      },
    );
  }

  Widget _buildSelectionActionBar() {
    final bottomPadding = MediaQuery.of(context).padding.bottom;
    final colors = context.componentColors;

    return Semantics(
      identifier: 'auth_selection_action_bar',
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.4 + bottomPadding,
        ),
        child: Card(
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(Radii.bottomSheet),
              topRight: Radius.circular(Radii.bottomSheet),
            ),
            side: BorderSide(color: colors.strokeFaint),
          ),
          shadowColor: colors.specialScrim.withValues(alpha: 0.35),
          elevation: 4,
          color: colors.backgroundBase,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              Spacing.lg,
              Spacing.lg,
              Spacing.lg,
              Spacing.xl + bottomPadding,
            ),
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      FilterChipComponent(
                        label: context.strings.selectAll,
                        trailing: const HugeIcon(
                          icon: HugeIcons.strokeRoundedTickDouble02,
                          size: IconSizes.small,
                        ),
                        onChanged: (_) {
                          final allVisibleCodeIds = _filteredCodes
                              .map((code) => code.selectionKey)
                              .toSet();
                          _codeDisplayStore.selectedCodeIds.value =
                              allVisibleCodeIds;
                        },
                      ),
                      Expanded(
                        child: ValueListenableBuilder<Set<String>>(
                          valueListenable: _codeDisplayStore.selectedCodeIds,
                          builder: (context, selectedIds, child) {
                            if (selectedIds.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            final selectedCodes =
                                _allCodes
                                    ?.where(
                                      (code) => selectedIds.contains(
                                        code.selectionKey,
                                      ),
                                    )
                                    .toList() ??
                                [];
                            final codesToShow = selectedCodes.take(3).toList();
                            return Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                ...codesToShow.map((code) {
                                  final iconData = code.display.isCustomIcon
                                      ? code.display.iconID
                                      : code.issuer;
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: Spacing.xs,
                                    ),
                                    child: IconUtils.instance.getIcon(
                                      context,
                                      iconData.trim(),
                                      width: IconSizes.small,
                                      iconSrc: code.display.isCustomIcon
                                          ? code.display.iconSrc
                                          : null,
                                    ),
                                  );
                                }),
                                if (selectedIds.length > 3)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      left: Spacing.xs,
                                    ),
                                    child: Text(
                                      '+${selectedIds.length - 3}',
                                      style: TextStyles.mini.copyWith(
                                        color: colors.textLight,
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                      Semantics(
                        identifier: 'auth_selection_count',
                        child: ValueListenableBuilder<Set<String>>(
                          valueListenable: _codeDisplayStore.selectedCodeIds,
                          builder: (context, selectedIds, child) {
                            return FilterChipComponent(
                              label: context.strings.selectedCount(
                                count: selectedIds.length,
                              ),
                              trailing: const Icon(
                                Icons.close,
                                size: IconSizes.small,
                              ),
                              onChanged: (_) =>
                                  _codeDisplayStore.clearSelection(),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                  ValueListenableBuilder<Set<String>>(
                    valueListenable: _codeDisplayStore.selectedCodeIds,
                    builder: (context, selectedIds, _) {
                      final Code? code = _getSingleSelectedCodeWithNote(
                        selectedIds,
                      );
                      if (code == null) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: Spacing.md),
                        child: _buildMultiSelectNotePreview(
                          note: code.note.trim(),
                          isDesktop: false,
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: Spacing.lg),
                  _buildActionButtons(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (!mounted || !FocusScope.of(context).hasFocus) return false;

    if (event is KeyDownEvent) {
      _pressedKeys.add(event.logicalKey);
    } else if (event is KeyUpEvent) {
      _pressedKeys.remove(event.logicalKey);
    }

    // This handler is registered globally via ServicesBinding, so make sure we
    // only act on shortcuts when HomePage is actually the active surface.
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return false;
    }

    // Avoid hijacking keystrokes while the settings drawer (or any other
    // non-home surface within HomePage) is active.
    if (_isSettingsOpen) {
      return false;
    }

    // If the user is typing into a text field (e.g. password fields in settings),
    // don't treat typed characters as global shortcuts.
    final primaryFocus = FocusManager.instance.primaryFocus;
    final bool isEditableTextFocused =
        primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() !=
        null;
    final bool isHomeSearchFocused = searchBoxFocusNode.hasFocus;
    if (isEditableTextFocused && !isHomeSearchFocused) {
      return false;
    }

    if (event is KeyDownEvent) {
      final pressed = HardwareKeyboard.instance.logicalKeysPressed;

      final bool isMetaKeyPressed = Platform.isMacOS || Platform.isIOS
          ? (pressed.contains(LogicalKeyboardKey.metaLeft) ||
                pressed.contains(LogicalKeyboardKey.meta) ||
                pressed.contains(LogicalKeyboardKey.metaRight))
          : (pressed.contains(LogicalKeyboardKey.controlLeft) ||
                pressed.contains(LogicalKeyboardKey.control) ||
                pressed.contains(LogicalKeyboardKey.controlRight));

      final bool isShiftPressed =
          pressed.contains(LogicalKeyboardKey.shiftLeft) ||
          pressed.contains(LogicalKeyboardKey.shiftRight) ||
          pressed.contains(LogicalKeyboardKey.shift);

      final focusContext = primaryFocus?.context;
      final bool isFocusedCopyShortcut =
          focusContext != null &&
          ((event.logicalKey == LogicalKeyboardKey.keyC &&
                  widgets.Actions.maybeFind<CopyIntent>(focusContext) !=
                      null) ||
              (event.logicalKey == LogicalKeyboardKey.keyN &&
                  widgets.Actions.maybeFind<CopyNextIntent>(focusContext) !=
                      null));

      if (isMetaKeyPressed && event.logicalKey == LogicalKeyboardKey.keyW) {
        if (PlatformDetector.isDesktop()) {
          windowManager.close();
          return true;
        }
      }

      // '/' opens search. Don't trigger this on '?' (Shift + '/').
      if ((isMetaKeyPressed && event.logicalKey == LogicalKeyboardKey.keyF) ||
          (!isHomeSearchFocused &&
              event.logicalKey == LogicalKeyboardKey.slash &&
              !isShiftPressed)) {
        setState(() {
          _showSearchBox = true;
          searchBoxFocusNode.requestFocus();
        });
        return true;
      }

      // On desktop, typing a printable character opens search. Keep the key
      // unhandled so the text input system can preserve IME composition.
      if (PlatformDetector.isDesktop() &&
          !isHomeSearchFocused &&
          !isMetaKeyPressed &&
          !pressed.contains(LogicalKeyboardKey.altLeft) &&
          !pressed.contains(LogicalKeyboardKey.alt) &&
          !pressed.contains(LogicalKeyboardKey.altRight) &&
          !isFocusedCopyShortcut &&
          event.character != null &&
          event.character!.trim().isNotEmpty) {
        return activateHomeSearchFromKeyEvent(
          showSearch: () {
            setState(() {
              _showSearchBox = true;
            });
          },
          focusNode: searchBoxFocusNode,
        );
      }

      // Only use Escape for the HomePage search UI.
      if (event.logicalKey == LogicalKeyboardKey.escape &&
          (_showSearchBox || isHomeSearchFocused || _searchText.isNotEmpty)) {
        _closeSearch();
        return true;
      }
    }
    return false;
  }

  void _loadCodes() {
    CodeStore.instance
        .getAllCodes()
        .then((codes) {
          _allCodes = codes;
          CodeDisplayStore.instance.reconcileSelections(codes);
          hasTrashedCodes = false;
          hasNonTrashedCodes = false;

          for (final c in _allCodes ?? []) {
            if (c.isTrashed) {
              hasTrashedCodes = true;
            } else {
              hasNonTrashedCodes = true;
            }

            if (hasTrashedCodes && hasNonTrashedCodes) {
              break;
            }
          }

          if (!hasNonTrashedCodes && hasTrashedCodes) {
            _filter = CodeFilter.trash;
          }

          CodeDisplayStore.instance.getAllTags(allCodes: _allCodes).then((
            value,
          ) {
            tags = value.where((tag) => tag.isNotEmpty).toList();
            if (mounted) {
              if (!_filters.contains(_filter)) {
                _filter = CodeFilter.all;
              }
              _hasLoaded = true;
              _applyFilteringAndRefresh();
            }
          });
        })
        .onError((error, stackTrace) {
          _logger.severe('Error while loading codes', error, stackTrace);
        });
  }

  void _applyFilteringAndRefresh() {
    PreferenceService.instance.lastSelectedTag = _filter.tagName ?? "";
    final visible = (_allCodes ?? const <Code>[]).where(_filter.includes);
    final query = _searchText.toLowerCase();
    if (query.isEmpty) {
      _filteredCodes = visible.toList();
    } else {
      final issuerMatches = <Code>[];
      final accountMatches = <Code>[];
      final noteMatches = <Code>[];
      for (final code in visible) {
        if (code.issuer.toLowerCase().contains(query)) {
          issuerMatches.add(code);
        } else if (code.account.toLowerCase().contains(query)) {
          accountMatches.add(code);
        } else if (code.note.toLowerCase().contains(query)) {
          noteMatches.add(code);
        }
      }
      _filteredCodes = [...issuerMatches, ...accountMatches, ...noteMatches];
    }

    sortAuthCodes(_filteredCodes, _codeSortKey);

    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    if (WatchService.isSupported) {
      homeRouteObserver.unsubscribe(this);
      WatchService.instance.removeListener(_onWatchChanged);
    }
    _streamSubscription?.cancel();
    _deepLinkSubscription?.cancel();
    _triggerLogoutEvent?.cancel();
    _iconsChangedEvent?.cancel();
    _multiSelectActionSubscription?.cancel();
    _textController.removeListener(_applyFilteringAndRefresh);
    _textController.dispose();
    ServicesBinding.instance.keyboard.removeHandler(_handleKeyEvent);
    searchBoxFocusNode.dispose();
    _firstItemFocusNode.dispose();

    super.dispose();
  }

  bool get _shouldFocusAddedCode {
    if (_searchText.isNotEmpty || _filter != CodeFilter.all) {
      return true;
    }
    return (_allCodes?.where((e) => !e.hasError).length ?? 0) > 2;
  }

  Future<void> _importFromGalleryNative() async {
    if (_isImportingFromGallery) {
      return;
    }

    _isImportingFromGallery = true;

    try {
      if (!mounted) return;
      final GalleryImportResult? importResult = await pickCodeFromImage(
        context,
        logger: _logger,
      );
      if (importResult == null || !mounted) {
        return;
      }
      final firstMigration = importResult.googleAuthMigration;
      if (firstMigration != null) {
        final googleAuthCodes = await collectGoogleAuthImageBatches(
          context,
          firstMigration,
          logger: _logger,
        );
        if (!mounted || googleAuthCodes == null) return;
        final shouldImport = await confirmGoogleAuthImport(
          context,
          googleAuthCodes.length,
        );
        if (!shouldImport) return;
        await _completeGoogleAuthImport(googleAuthCodes);
        return;
      }
      final newCode = importResult.code;
      if (newCode == null) {
        return;
      }
      await CodeStore.instance.addCode(newCode, shouldSync: false);
      if (_shouldFocusAddedCode) {
        _focusNewCode(newCode);
      }
      LocalBackupService.instance.triggerDailyBackupIfNeeded().ignore();
    } finally {
      _isImportingFromGallery = false;
    }
  }

  Future<void> _completeGoogleAuthImport(List<Code> codes) async {
    final importedCodeCount = await importGoogleAuthCodes(codes);
    if (importedCodeCount > 0) {
      LocalBackupService.instance.triggerDailyBackupIfNeeded().ignore();
    }
    if (!mounted) return;
    await importSuccessDialog(context, importedCodeCount);
  }

  Future<void> _redirectToScannerPage() async {
    final ScannerPageResult? result = await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (BuildContext context) {
          return const ScannerPage();
        },
      ),
    );
    if (result != null) {
      final googleAuthCodes = result.googleAuthCodes;
      if (googleAuthCodes != null) {
        await _completeGoogleAuthImport(googleAuthCodes);
        return;
      }
      final code = result.code;
      if (code == null) {
        return;
      }
      await CodeStore.instance.addCode(
        code,
        shouldSync: result.fromGallery ? false : true,
      );
      if (_shouldFocusAddedCode) {
        _focusNewCode(code);
      }
      LocalBackupService.instance.triggerDailyBackupIfNeeded().ignore();
    }
  }

  Future<void> _redirectToManualEntryPage() async {
    final Code? code = await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (BuildContext context) {
          return SetupEnterSecretKeyPage();
        },
      ),
    );
    if (code != null) {
      await CodeStore.instance.addCode(code);
      if (_shouldFocusAddedCode) {
        _focusNewCode(code);
      }
      LocalBackupService.instance.triggerDailyBackupIfNeeded().ignore();
    }
  }

  Future<void> navigateToLockScreen() async {
    final bool shouldShowLockScreen = await LockScreenSettings.instance
        .shouldShowLockScreen();
    if (shouldShowLockScreen) {
      if (!mounted) return;
      // Manual lock: do not auto-prompt Touch ID; wait for user tap
      await AppLock.of(context)!.showLockScreen(manual: true);
    } else {
      if (!mounted) return;
      await showDialogWidget(
        context: context,
        title: context.strings.appLockNotEnabled,
        body: context.strings.appLockNotEnabledDescription,
        isDismissible: true,
        buttons: const [
          ButtonWidget(
            buttonType: ButtonType.secondary,
            labelText: "OK",
            isInAlert: true,
          ),
        ],
      );
    }
  }

  GlobalKey _tagChipKey(CodeFilter filter) =>
      _tagChipKeys.putIfAbsent(filter, GlobalKey.new);

  void _swipeTag(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final motion = velocity.abs() >= 300
        ? velocity
        : _swipeDistance.abs() >= MediaQuery.sizeOf(context).width / 4
        ? _swipeDistance
        : 0.0;
    if (motion == 0 || _codeDisplayStore.isSelectionModeActive.value) return;
    final filters = _filters;
    final current = filters.indexOf(_filter);
    final forward =
        (motion < 0) != (Directionality.of(context) == TextDirection.rtl);
    final next = current + (forward ? 1 : -1);
    if (next < 0 || next >= filters.length) return;
    final filter = filters[next];
    _selectFilter(filter);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _tagChipKeys[filter]?.currentContext;
      if (chip != null) {
        Scrollable.ensureVisible(
          chip,
          alignment: 0.5,
          duration: Motion.standard,
        );
      }
    });
  }

  void _selectFilter(CodeFilter filter) {
    _codeDisplayStore.clearSelection();
    _filter = filter;
    _applyFilteringAndRefresh();
  }

  Future<void> _openEditTags() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (context) => const EditTagsPage()));
    _loadCodes();
  }

  Future<void> navigateToReorderPage(List<Code> allCodes) async {
    List<Code> sortCandidate = allCodes
        .where((element) => !element.hasError && !element.isTrashed)
        .toList();
    sortCandidate.sort(
      (a, b) => a.display.position.compareTo(b.display.position),
    );
    await Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return ReorderCodesPage(codes: sortCandidate);
            },
          ),
        )
        .then((value) {
          setState(() {});
        });
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    LockScreenSettings.instance.setLightMode(!dark);
    isCompactMode = PreferenceService.instance.isCompactMode();
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 720;
    final columns = wide
        ? ((width - 143 + 12) / (isCompactMode ? 300 : 410)).round()
        : 1;
    final colors = context.componentColors;
    final surface = dark ? colors.backgroundBase : colors.fillLight;
    final chrome = dark ? colors.fillDark : colors.backgroundBase;

    return ValueListenableBuilder<bool>(
      valueListenable: _codeDisplayStore.isSelectionModeActive,
      builder: (context, isSelecting, child) {
        final bool isDesktop = PlatformDetector.isDesktop();

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (_, result) async {
            if (isSelecting) {
              _codeDisplayStore.clearSelection();
              return;
            }

            if (_isSettingsOpen) {
              scaffoldKey.currentState!.closeDrawer();
              return;
            }

            if (_showSearchBox || _searchText.isNotEmpty) {
              FocusScope.of(context).unfocus();
              _closeSearch();
              return;
            } else if (!Platform.isAndroid) {
              Navigator.of(context).pop();
              return;
            }
            await MoveToBackground.moveTaskToBack();
          },
          child: Scaffold(
            key: scaffoldKey,
            backgroundColor: wide ? chrome : surface,
            drawerEnableOpenDragGesture: !Platform.isAndroid,
            drawer: Drawer(
              width: width.clamp(0, 428).toDouble(),
              child: _settingsPage,
            ),
            onDrawerChanged: (isOpened) => _isSettingsOpen = isOpened,
            body: SafeArea(
              bottom: false,
              child: Shortcuts(
                shortcuts: <LogicalKeySet, Intent>{
                  LogicalKeySet(LogicalKeyboardKey.keyC): const CopyIntent(),
                  LogicalKeySet(LogicalKeyboardKey.keyN):
                      const CopyNextIntent(),
                },
                child: wide
                    ? Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: 20,
                          bottom: 20,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: 75,
                              child: Align(
                                alignment: Alignment.topCenter,
                                child: _menuButton(),
                              ),
                            ),
                            Expanded(
                              child: Material(
                                color: surface,
                                borderRadius: BorderRadius.circular(34),
                                clipBehavior: Clip.antiAlias,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 24,
                                  ),
                                  child: _getBody(wide, columns),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : _getBody(wide, columns),
              ),
            ),
            bottomNavigationBar: isSelecting
                ? (isDesktop && columns > 1
                      ? _buildDesktopSelectionBottomBar()
                      : _buildSelectionActionBar())
                : null,
            resizeToAvoidBottomInset: false,
            appBar: _buildAppBar(wide, isDesktop, wide ? chrome : surface),
            floatingActionButton:
                isSelecting ||
                    !_hasLoaded ||
                    (_allCodes?.isEmpty ?? true) ||
                    !PreferenceService.instance.hasShownCoachMark()
                ? null
                : _getFab(wide),
          ),
        );
      },
    );
  }

  Widget _menuButton() => IconButton(
    tooltip: context.strings.settings,
    icon: const HugeIcon(icon: HugeIcons.strokeRoundedMenu01, size: 20),
    onPressed: () => scaffoldKey.currentState?.openDrawer(),
  );

  Widget _sortButton({bool inToolbar = false}) => SortCodeMenuWidget(
    inToolbar: inToolbar,
    currentKey: _codeSortKey,
    onEditTags: tags.isEmpty ? null : _openEditTags,
    onSelected: (order) async {
      await PreferenceService.instance.setCodeSortKey(order);
      if (!mounted) return;
      if (order == CodeSortKey.manual) {
        await navigateToReorderPage(_allCodes ?? []);
      }
      if (!mounted) return;
      _codeSortKey = order;
      _applyFilteringAndRefresh();
    },
  );

  void _closeSearch() {
    searchBoxFocusNode.unfocus();
    _textController.clear();
    setState(() => _showSearchBox = false);
  }

  PreferredSizeWidget _buildAppBar(bool wide, bool desktop, Color background) {
    final colors = context.componentColors;
    final l10n = context.strings;
    final searchStyle = TextStyles.body.copyWith(
      color: colors.textBase,
      leadingDistribution: TextLeadingDistribution.even,
    );
    final searchField = AndroidTextInputAutofocus(
      enabled: _autoFocusSearch && _showSearchBox,
      focusNode: searchBoxFocusNode,
      child: TextField(
        controller: _textController,
        focusNode: searchBoxFocusNode,
        autocorrect: false,
        autofocus:
            _autoFocusSearch && (_showSearchBox || wide) && !Platform.isAndroid,
        textAlignVertical: TextAlignVertical.center,
        style: searchStyle,
        onSubmitted: (_) {
          if (_filteredCodes.isNotEmpty) _firstItemFocusNode.requestFocus();
        },
        decoration: InputDecoration(
          hintText: l10n.searchAuthCodes,
          hintStyle: searchStyle.copyWith(color: colors.textLight),
          isCollapsed: wide,
          contentPadding: wide
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(vertical: 12),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
        ),
      ),
    );
    final separateSearchRow = desktop && MediaQuery.sizeOf(context).width < 320;
    final Widget? title;
    if (separateSearchRow) {
      title = null;
    } else if (wide) {
      title = Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 462),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.fillLight,
              borderRadius: BorderRadius.circular(Radii.lg),
            ),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: searchBoxFocusNode.requestFocus,
              child: SizedBox(
                height: 52,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 22, end: 8),
                  child: Row(
                    children: [
                      HugeIcon(
                        icon: HugeIcons.strokeRoundedSearch01,
                        size: 20,
                        color: colors.textLighter,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: searchField,
                        ),
                      ),
                      if (_searchText.isNotEmpty)
                        IconButton(
                          tooltip: l10n.clearSearch,
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: _textController.clear,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } else if (desktop) {
      title = Stack(
        alignment: Alignment.center,
        children: [
          if (!_showSearchBox) const AuthLogoWidget(height: 22),
          PersistentSearchField(visible: _showSearchBox, child: searchField),
        ],
      );
    } else {
      title = _showSearchBox ? searchField : const AuthLogoWidget();
    }
    return AppBar(
      backgroundColor: background,
      surfaceTintColor: Colors.transparent,
      foregroundColor: colors.textBase,
      titleSpacing: wide ? 0 : 4,
      toolbarHeight: wide ? 92 : 56,
      leadingWidth: wide ? 75 : 52,
      leading: wide
          ? Center(
              child: SvgPicture.asset(
                'assets/svg/auth-mark.svg',
                width: 40,
                height: 36,
                semanticsLabel: 'Ente Auth',
              ),
            )
          : _menuButton(),
      title: title,
      bottom: separateSearchRow
          ? PreferredSize(
              preferredSize: Size.fromHeight(_showSearchBox ? 52 : 0),
              child: SizedBox(
                height: _showSearchBox ? 52 : 0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: PersistentSearchField(
                    visible: _showSearchBox,
                    child: searchField,
                  ),
                ),
              ),
            )
          : null,
      centerTitle: !wide,
      actions: [
        if (desktop)
          IconButton(
            tooltip: l10n.appLock,
            style: wide
                ? IconButton.styleFrom(
                    backgroundColor: colors.fillLight,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(Radii.md),
                    ),
                  )
                : null,
            icon: const HugeIcon(
              icon: HugeIcons.strokeRoundedSquareLock02,
              size: 20,
            ),
            onPressed: navigateToLockScreen,
          ),
        if (wide || !_showFilterRow)
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: wide ? 12 : 0,
              end: wide ? 20 : 0,
            ),
            child: _sortButton(inToolbar: wide),
          ),
        if (!wide)
          IconButton(
            tooltip: _showSearchBox ? l10n.close : l10n.search,
            icon: HugeIcon(
              icon: _showSearchBox
                  ? HugeIcons.strokeRoundedCancel01
                  : HugeIcons.strokeRoundedSearch01,
              size: 21,
            ),
            onPressed: _showSearchBox
                ? _closeSearch
                : () {
                    setState(() => _showSearchBox = true);
                    searchBoxFocusNode.requestFocus();
                  },
          ),
      ],
    );
  }

  Widget _buildDesktopSelectionBottomBar() {
    final l10n = context.strings;
    final visibleIds = _filteredCodes.map((c) => c.selectionKey).toSet();
    final colorScheme = context.componentColors;
    final bottomPadding = MediaQuery.of(context).padding.bottom;

    return ValueListenableBuilder<Set<String>>(
      valueListenable: _codeDisplayStore.selectedCodeIds,
      builder: (context, selectedIds, _) {
        final bool allVisibleSelected =
            visibleIds.isNotEmpty && selectedIds.containsAll(visibleIds);
        final Code? singleCode = _getSingleSelectedCodeWithNote(selectedIds);
        return AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeInOut,
          decoration: BoxDecoration(
            color: colorScheme.fillLight,
            border: Border(top: BorderSide(color: colorScheme.strokeFaint)),
          ),
          padding: EdgeInsets.fromLTRB(24, 20, 24, 20 + bottomPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (singleCode != null) ...[
                      Align(
                        alignment: Alignment.center,
                        child: _buildMultiSelectNotePreview(
                          note: singleCode.note.trim(),
                          isDesktop: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: l10n.cancel,
                    onPressed: () => _codeDisplayStore.clearSelection(),
                    padding: const EdgeInsets.all(12),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${selectedIds.length} ${l10n.selected}',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    switchInCurve: Curves.easeInOut,
                    switchOutCurve: Curves.easeInOut,
                    transitionBuilder: (child, animation) {
                      return FadeTransition(opacity: animation, child: child);
                    },
                    child: KeyedSubtree(
                      key: ValueKey<int>(selectedIds.length),
                      child: _buildDesktopActionRow(context),
                    ),
                  ),
                  const Spacer(),
                  _buildSelectAllChip(
                    context: context,
                    enabled: !allVisibleSelected,
                    onPressed: allVisibleSelected
                        ? null
                        : () {
                            final newSelection = Set<String>.from(visibleIds);
                            _codeDisplayStore.selectedCodeIds.value =
                                newSelection;
                            _codeDisplayStore.isSelectionModeActive.value =
                                newSelection.isNotEmpty;
                          },
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  bool get _showFilterRow => tags.isNotEmpty || hasTrashedCodes;

  Widget _filterRow(bool wide) {
    final l10n = context.strings;
    final chips = [
      for (final filter in _filters)
        Semantics(
          key: _tagChipKey(filter),
          identifier: filter.semanticsIdentifier,
          label: filter == CodeFilter.untagged
              ? l10n.accountsWithoutTags
              : null,
          child: TagChip(
            label: filter.label(l10n),
            leading: filter == CodeFilter.trash
                ? const Icon(Icons.delete_outline)
                : filter == CodeFilter.untagged
                ? const Icon(Icons.label_off_outlined)
                : null,
            selected: _filter == filter,
            onTap: () =>
                _selectFilter(_filter == filter ? CodeFilter.all : filter),
            onLongPress: filter.tagName == null
                ? null
                : () => showTagActions(context, filter.tagName!),
          ),
        ),
    ];
    return Row(
      children: [
        Expanded(
          child: HorizontalScrollArea(
            builder: (context, controller) => SingleChildScrollView(
              controller: controller,
              scrollDirection: Axis.horizontal,
              padding: EdgeInsetsDirectional.only(
                start: 16,
                end: wide ? 16 : 8,
              ),
              child: Row(spacing: wide ? 16 : 8, children: chips),
            ),
          ),
        ),
        if (!wide)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12, start: 4),
            child: _sortButton(),
          ),
      ],
    );
  }

  Widget _getBody(bool wide, int columns) {
    if (!_hasLoaded) return const EnteLoadingWidget();
    final l10n = context.strings;
    if (!hasNonTrashedCodes && !hasTrashedCodes && _searchText.isEmpty) {
      return HomeEmptyStateWidget(
        onScanTap: _redirectToScannerPage,
        onImportImageTap: _importFromGalleryNative,
        onManuallySetupTap: _redirectToManualEntryPage,
      );
    }
    final errors = _searchText.isEmpty
        ? _allCodes!.where((code) => code.hasError).toList()
        : const <Code>[];
    final hasErrors = errors.isNotEmpty;
    final gap = isCompactMode ? 8.0 : 12.0;
    final insets = MediaQuery.of(context);
    final bottom = 84 + insets.padding.bottom + insets.viewInsets.bottom;
    Widget grid;
    if (_filteredCodes.isEmpty && !hasErrors) {
      final message = _searchText.isNotEmpty
          ? l10n.noResult
          : _filter == CodeFilter.untagged
          ? l10n.noUntaggedCodes
          : l10n.allTabEmptyHint;
      grid = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(message, textAlign: TextAlign.center),
        ),
      );
    } else {
      grid = AlignedGridView.count(
        crossAxisCount: columns,
        mainAxisSpacing: gap,
        crossAxisSpacing: gap,
        padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _filteredCodes.length + (hasErrors ? 1 : 0),
        itemBuilder: (context, index) {
          if (hasErrors && index == 0) return CodeErrorWidget(errors: errors);
          final i = index - (hasErrors ? 1 : 0);
          final code = _filteredCodes[i];
          return CodeWidget(
            key: ValueKey((code.selectionKey, code.hashCode)),
            code,
            isCompactMode: isCompactMode,
            sortKey: _codeSortKey,
            enableDesktopContextActions: PlatformDetector.isDesktop(),
            selectedCodesBuilder: _selectedCodesForContextMenu,
            focusNode: i == 0 ? _firstItemFocusNode : null,
          );
        },
      );
      if (PlatformDetector.isMobile()) {
        grid = Scrollbar(interactive: true, child: grid);
      }
    }
    if (PlatformDetector.isDesktop() && columns > 1) {
      grid = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _codeDisplayStore.clearSelection,
        child: grid,
      );
    }
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!wide) const SizedBox(height: 8),
        if (_showFilterRow) _filterRow(wide),
        if (_showFilterRow || !wide) const SizedBox(height: 24),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            supportedDevices: const {PointerDeviceKind.touch},
            onHorizontalDragStart: _showFilterRow
                ? (_) => _swipeDistance = 0
                : null,
            onHorizontalDragUpdate: _showFilterRow
                ? (details) => _swipeDistance += details.primaryDelta ?? 0
                : null,
            onHorizontalDragEnd: _showFilterRow ? _swipeTag : null,
            child: grid,
          ),
        ),
      ],
    );
    if (PreferenceService.instance.hasShownCoachMark()) return content;
    return Stack(
      fit: StackFit.expand,
      children: [content, const CoachMarkWidget()],
    );
  }

  late final AppLinks _appLinks = AppLinks();

  Future<bool> _initDeepLinks() async {
    bool hadInitialLink = false;
    try {
      if (!mounted) return false;
      final initialLink = await _appLinks.getInitialLinkString();
      if (initialLink != null) {
        if (!mounted) return false;
        _handleDeeplink(context, initialLink);
        hadInitialLink = true;
      } else {
        _logger.info("No initial link received.");
      }
    } on PlatformException {
      _logger.severe("PlatformException thrown while getting initial link");
    }

    if (!kIsWeb && !Platform.isLinux) {
      _deepLinkSubscription = _appLinks.stringLinkStream.listen(
        (link) {
          if (!mounted) return;
          _handleDeeplink(context, link);
        },
        onError: (err) {
          _logger.severe(err);
        },
      );
    }
    return hadInitialLink;
  }

  int lastScanTime = DateTime.now().millisecondsSinceEpoch - 1000;
  void _handleDeeplink(BuildContext context, String? link) {
    bool isAccountConfigured = Configuration.instance.hasConfiguredAccount();
    bool isOfflineModeEnabled =
        Configuration.instance.hasOptedForOfflineMode() &&
        Configuration.instance.getOfflineSecretKey() != null;
    if (!(isAccountConfigured || isOfflineModeEnabled) || link == null) {
      return;
    }
    final lowerLink = link.toLowerCase();
    final debugCodeLink = parseDebugCodeDeepLink(link);
    if (mounted && debugCodeLink != null) {
      _handleDebugCodeLink(debugCodeLink);
    } else if (mounted && lowerLink.startsWith("enteauth://search")) {
      try {
        final uri = Uri.parse(link);
        final searchQuery = uri.queryParameters['query'];
        if (searchQuery != null && searchQuery.isNotEmpty) {
          _showSearchBox = true;
          _textController.text = searchQuery;
          _applyFilteringAndRefresh();
        }
      } catch (e) {
        _logger.warning("Malformed enteauth deep link: $link", e);
      }
    } else if (mounted && lowerLink.startsWith("otpauth://")) {
      if (DateTime.now().millisecondsSinceEpoch - lastScanTime < 1000) {
        _logger.info("Ignoring potential event for same deeplink");
        return;
      }
      lastScanTime = DateTime.now().millisecondsSinceEpoch;
      _addCodeFromDeepLink(link);
    }
  }

  void _addCodeFromDeepLink(String link) {
    try {
      final newCode = Code.fromOTPAuthUrl(link);
      getNextTotp(newCode);
      CodeStore.instance.addCode(newCode, shouldSync: false);
      _focusNewCode(newCode);
    } catch (e, s) {
      showGenericErrorDialog(context: context, error: e);
      _logger.severe("error while handling deeplink", e, s);
    }
  }

  void _handleDebugCodeLink(DebugCodeDeepLink link) {
    switch (link.action) {
      case DebugCodeDeepLinkAction.addCode:
        _addCodeFromDeepLink(link.codeUri);
        return;
      case DebugCodeDeepLinkAction.showQr:
        unawaited(_showQrSheet(Code.fromOTPAuthUrl(link.codeUri)));
        return;
      case DebugCodeDeepLinkAction.shareCode:
        showShareDialog(context, Code.fromOTPAuthUrl(link.codeUri));
        return;
      case DebugCodeDeepLinkAction.showIcons:
        final code = Code.fromOTPAuthUrl(link.codeUri);
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => CustomIconPage(currentIcon: code.issuer),
            ),
          ),
        );
        return;
    }
  }

  void _focusNewCode(Code newCode) {
    _showSearchBox = true;
    _filter = CodeFilter.all;
    final searchQuery = addedCodeFocusSearchQuery(newCode);
    _textController.text = searchQuery;
    _applyFilteringAndRefresh();
  }

  Widget _buildDesktopActionRow(BuildContext context) {
    final selectedCodes = _selectedCodesForContextMenu();
    if (selectedCodes.isEmpty) {
      return const SizedBox.shrink();
    }

    final bool allTrashed = selectedCodes.every((code) => code.isTrashed);
    final bool allPinned = selectedCodes.every((code) => code.isPinned);
    final bool anyPinned = selectedCodes.any((code) => code.isPinned);
    final bool isMixedPinned = anyPinned && !allPinned;
    final bool singleSelection = selectedCodes.length == 1;
    final Code? singleCode = singleSelection ? selectedCodes.first : null;

    final List<Widget> actionButtons = <Widget>[];

    void addButton(
      String tooltip,
      IconData icon,
      VoidCallback? onPressed, {
      Widget? iconWidget,
    }) {
      if (actionButtons.isNotEmpty) {
        actionButtons.add(const SizedBox(width: 16));
      }
      actionButtons.add(
        _buildSelectionIconButton(
          context: context,
          tooltip: tooltip,
          icon: icon,
          iconWidget: iconWidget,
          onPressed: onPressed,
        ),
      );
    }

    if (!allTrashed) {
      if (isMixedPinned) {
        addButton(
          context.strings.pinText,
          Icons.push_pin,
          () => _onPinSelectedPressed(),
        );
        addButton(
          context.strings.unpinText,
          Icons.push_pin,
          () => _onUnpinSelectedPressed(),
          iconWidget: _buildUnpinIcon(context),
        );
      } else if (allPinned) {
        addButton(
          context.strings.unpinText,
          Icons.push_pin,
          () => _onUnpinSelectedPressed(),
          iconWidget: _buildUnpinIcon(context),
        );
      } else {
        addButton(
          context.strings.pinText,
          Icons.push_pin,
          () => _onPinSelectedPressed(),
        );
      }

      addButton(
        context.strings.addTag,
        Icons.local_offer_outlined,
        _onAddTagPressed,
      );
      addButton(
        context.strings.trash,
        Icons.delete_outline,
        () => _onTrashSelectedPressed(),
      );

      if (singleCode != null) {
        if (singleCode.type.canShareCodes) {
          addButton(
            context.strings.share,
            Icons.adaptive.share_outlined,
            () => _onSharePressed(singleCode),
          );
        }
        addButton(
          context.strings.qr,
          Icons.qr_code_2_outlined,
          () => _onShowQrPressed(singleCode),
        );
        addButton(
          context.strings.edit,
          Icons.edit_outlined,
          () => _onEditPressed(singleCode),
        );
      }
    } else {
      addButton(
        context.strings.restore,
        Icons.restore_outlined,
        () => _onRestoreSelectedPressed(),
      );
      addButton(
        context.strings.delete,
        Icons.delete_forever_outlined,
        () => _onDeleteForeverPressed(),
      );
    }

    return Row(mainAxisSize: MainAxisSize.min, children: actionButtons);
  }

  Widget _buildSelectionIconButton({
    required BuildContext context,
    required String tooltip,
    required IconData icon,
    Widget? iconWidget,
    required VoidCallback? onPressed,
  }) {
    final colorScheme = context.componentColors;
    final bool enabled = onPressed != null;
    final Color iconColor = enabled
        ? colorScheme.textBase
        : colorScheme.textLighter;
    final Color backgroundColor = enabled
        ? colorScheme.fillDark
        : colorScheme.fillDark.withValues(alpha: 0.6);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 300),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          onTap: onPressed,
          child: Container(
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(10),
            ),
            padding: const EdgeInsets.all(12),
            child: iconWidget ?? Icon(icon, size: 24, color: iconColor),
          ),
        ),
      ),
    );
  }

  Widget _buildUnpinIcon(BuildContext context) {
    final colorScheme = context.componentColors;
    return Stack(
      alignment: Alignment.center,
      children: [
        Icon(Icons.push_pin_outlined, size: 24, color: colorScheme.textBase),
        Transform.rotate(
          angle: 0.785398, // 45 degrees in radians
          child: Container(width: 18, height: 2, color: colorScheme.textBase),
        ),
      ],
    );
  }

  Widget _buildSelectAllChip({
    required BuildContext context,
    required bool enabled,
    required VoidCallback? onPressed,
  }) {
    final colorScheme = context.componentColors;
    final textColor = enabled ? colorScheme.textBase : colorScheme.textLighter;
    return Material(
      shape: StadiumBorder(side: BorderSide(color: colorScheme.strokeFaint)),
      clipBehavior: Clip.antiAlias,
      color: colorScheme.fillLight,
      child: InkWell(
        onTap: enabled ? onPressed : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                context.strings.selectAll,
                style: TextStyle(fontSize: 12, color: textColor),
              ),
              const SizedBox(width: 6),
              Icon(Icons.done_all, size: 18, color: textColor),
            ],
          ),
        ),
      ),
    );
  }

  Code? _getSingleSelectedCodeWithNote(Set<String> selectedIds) {
    if (selectedIds.length != 1) {
      return null;
    }
    final String key = selectedIds.first;
    final Code? code = _allCodes?.firstWhereOrNull(
      (element) => element.selectionKey == key,
    );
    if (code == null || code.note.trim().isEmpty) {
      return null;
    }
    return code;
  }

  Widget _buildMultiSelectNotePreview({
    required String note,
    required bool isDesktop,
  }) {
    final trimmedNote = note.trim();
    if (trimmedNote.isEmpty) {
      return const SizedBox.shrink();
    }
    final colorScheme = context.componentColors;
    final Color backgroundColor = colorScheme.primaryLight;
    final Color textColor = colorScheme.textBase;
    final double maxWidth = isDesktop ? 420 : 360;
    final Widget chip = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(100),
        onTap: () => _onSelectedNoteTapped(trimmedNote),
        child: Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: ShapeDecoration(
            color: backgroundColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(100),
            ),
          ),
          child: Text(
            trimmedNote,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: textColor,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 1.25,
            ),
          ),
        ),
      ),
    );

    return Align(alignment: Alignment.center, heightFactor: 1, child: chip);
  }

  void _onSelectedNoteTapped(String note) {
    if (note.isEmpty) {
      return;
    }
    _codeDisplayStore.clearSelection();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      showNotesDialog(context, note);
    });
  }

  Widget _getFab(bool wide) {
    final colors = context.componentColors;
    final label = context.strings.addCode;
    final padding = EdgeInsetsDirectional.only(
      end: wide ? 24 : 0,
      bottom: wide ? 28 : 0,
    );
    final button = wide
        ? FloatingActionButton.extended(
            tooltip: label,
            backgroundColor: colors.fillBase,
            foregroundColor: colors.textReverse,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Radii.button),
            ),
            icon: const Icon(Icons.add, size: 20),
            label: Text(label, style: TextStyles.body),
            onPressed: _showAddOptions,
          )
        : SizedBox.square(
            dimension: 60,
            child: FloatingActionButton(
              tooltip: label,
              backgroundColor: colors.fillBase,
              foregroundColor: colors.textReverse,
              shape: const CircleBorder(),
              onPressed: _showAddOptions,
              child: const Icon(Icons.add, size: 28),
            ),
          );
    return Padding(padding: padding, child: button);
  }

  Future<void> _showAddOptions() async {
    final l10n = context.strings;
    final action = await showBottomSheetComponent<Future<void> Function()>(
      context: context,
      builder: (sheetContext) => BottomSheetComponent(
        title: l10n.addCode,
        closeTooltip: l10n.close,
        content: MenuGroupComponent(
          items: [
            if (!PlatformDetector.isDesktop())
              MenuComponent(
                title: l10n.scanAQrCode,
                leading: const HugeIcon(icon: HugeIcons.strokeRoundedQrCode),
                onTap: () =>
                    Navigator.pop(sheetContext, _redirectToScannerPage),
              ),
            MenuComponent(
              title: l10n.enterDetailsManually,
              leading: const Icon(Icons.keyboard_alt_outlined),
              onTap: () =>
                  Navigator.pop(sheetContext, _redirectToManualEntryPage),
            ),
            if (PlatformDetector.isDesktop() || PlatformDetector.isMobile())
              MenuComponent(
                title: l10n.importFromGallery,
                leading: const HugeIcon(icon: HugeIcons.strokeRoundedAlbum02),
                onTap: () =>
                    Navigator.pop(sheetContext, _importFromGalleryNative),
              ),
          ],
        ),
      ),
    );
    if (mounted && action != null) await action();
  }

  void _handleMultiSelectAction(MultiSelectActionRequestedEvent event) {
    switch (event.action) {
      case MultiSelectAction.pinToggle:
        unawaited(_onPinSelectedPressed());
        break;
      case MultiSelectAction.unpin:
        unawaited(_onUnpinSelectedPressed());
        break;
      case MultiSelectAction.addTag:
        _onAddTagPressed();
        break;
      case MultiSelectAction.trash:
        unawaited(_onTrashSelectedPressed());
        break;
      case MultiSelectAction.restore:
        unawaited(_onRestoreSelectedPressed());
        break;
      case MultiSelectAction.deleteForever:
        unawaited(_onDeleteForeverPressed());
        break;
    }
  }
}
