import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ente_auth/models/code_display.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_auth/ui/components/website_icon.dart';
import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class SelectedIcon {
  const SelectedIcon({required this.title, required this.source});

  final String title;
  final IconSource source;
}

class CustomIconPage extends StatefulWidget {
  const CustomIconPage({super.key, this.catalog, required this.currentIcon});

  final icons_api.IconCatalog? catalog;
  final String currentIcon;

  @override
  State<CustomIconPage> createState() => _CustomIconPageState();
}

class _CustomIconPageState extends State<CustomIconPage> {
  bool _remoteIconsEnabled = PreferenceService.instance
      .shouldFetchRemoteIcons();
  final Set<LogicalKeyboardKey> _pressedKeys = <LogicalKeyboardKey>{};
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _textController = TextEditingController();
  late final FocusNode searchBoxFocusNode;
  Uint32List? _filteredIndices;
  bool _showSearchBox = true;
  String _searchText = '';
  String? _remoteHost;
  Uint8List? _remoteBytes;
  bool _remoteLoading = false;
  bool _remoteMissing = false;
  bool _remoteFailed = false;

  icons_api.IconCatalog? get _catalog =>
      widget.catalog ?? IconUtils.instance.catalog;

  int get _filteredCount => _filteredIndices?.length ?? (_catalog?.len() ?? 0);

  @override
  void initState() {
    super.initState();
    searchBoxFocusNode = FocusNode();
    ServicesBinding.instance.keyboard.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    _textController.dispose();
    searchBoxFocusNode.dispose();
    _scrollController.dispose();
    ServicesBinding.instance.keyboard.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Semantics(
      container: true,
      identifier: 'auth_custom_icon_page',
      child: Scaffold(
        backgroundColor: colors.backgroundBase,
        body: Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          interactive: true,
          child: AppBarComponent(
            title: context.strings.chooseIcon,
            controller: _scrollController,
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: Spacing.sm),
                child: Semantics(
                  identifier: 'auth_icon_search_toggle',
                  child: IconButtonComponent(
                    variant: IconButtonComponentVariant.unfilled,
                    tooltip: context.strings.search,
                    icon: Icon(
                      _showSearchBox ? Icons.close : Icons.search,
                      size: IconSizes.medium,
                    ),
                    onTap: _toggleSearch,
                  ),
                ),
              ),
            ],
            slivers: [
              if (_showSearchBox)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      Spacing.lg,
                      0,
                      Spacing.lg,
                      Spacing.xl,
                    ),
                    child: Semantics(
                      textField: true,
                      identifier: 'auth_icon_search',
                      child: TextInputComponent(
                        controller: _textController,
                        focusNode: searchBoxFocusNode,
                        hintText: pendingTranslation(
                          'Search or enter a domain (e.g. example.com)',
                        ),
                        autofocus: true,
                        isClearable: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        textInputAction: TextInputAction.search,
                        prefix: Icon(
                          Icons.search,
                          size: IconSizes.small,
                          color: colors.textLight,
                        ),
                        onChanged: (value) {
                          _searchText = value;
                          _applyFilteringAndRefresh();
                        },
                        onSubmit: (_) => _submitRemoteLookup(),
                      ),
                    ),
                  ),
                ),
              if (_remoteBanner(context) case final banner?)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      Spacing.lg,
                      0,
                      Spacing.lg,
                      Spacing.md,
                    ),
                    child: banner,
                  ),
                ),
              if (_filteredCount == 0)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _remoteIconsEnabled && _remoteHost != null
                      ? const SizedBox.shrink()
                      : Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Spacing.lg,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  context.strings.noResult,
                                  style: TextStyles.body.copyWith(
                                    color: colors.textLight,
                                  ),
                                ),
                                const SizedBox(height: Spacing.xs),
                                Text(
                                  pendingTranslation(
                                    'Enter a website domain (e.g. example.com) to fetch its icon',
                                  ),
                                  textAlign: TextAlign.center,
                                  style: TextStyles.mini.copyWith(
                                    color: colors.textLight,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(
                    Spacing.lg,
                    0,
                    Spacing.lg,
                    Spacing.xl,
                  ),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: (MediaQuery.sizeOf(context).width ~/ 104)
                          .clamp(2, 8),
                      crossAxisSpacing: Spacing.sm,
                      mainAxisSpacing: Spacing.sm,
                      mainAxisExtent: 104,
                    ),
                    itemCount: _filteredCount,
                    itemBuilder: _buildIconChoice,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildIconChoice(BuildContext context, int index) {
    final colors = context.componentColors;
    final catalogIndex = _filteredIndices != null
        ? _filteredIndices![index]
        : index;
    final icon = _catalog?.entryAt(index: catalogIndex);
    if (icon == null) {
      return const SizedBox.shrink();
    }
    final title = icon.title;
    final selected = title.toLowerCase() == widget.currentIcon.toLowerCase();
    final iconWidget = IconUtils.instance.buildBundledIcon(
      context,
      icon,
      width: 40,
    );

    return Semantics(
      button: true,
      selected: selected,
      label: title,
      identifier: 'auth_icon_choice',
      child: Material(
        color: selected ? colors.primaryLight : colors.fillLight,
        borderRadius: BorderRadius.circular(Radii.button),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).pop(
            SelectedIcon(
              title: title,
              source: icon.source == icons_api.BundledIconSource.simple
                  ? IconSource.simpleIcon
                  : IconSource.customIcon,
            ),
          ),
          child: Container(
            padding: const EdgeInsets.all(Spacing.sm),
            decoration: BoxDecoration(
              border: Border.all(
                color: selected ? colors.primary : Colors.transparent,
              ),
              borderRadius: BorderRadius.circular(Radii.button),
            ),
            child: Column(
              children: [
                Expanded(child: Center(child: iconWidget)),
                const SizedBox(height: Spacing.sm),
                Text(
                  title.isEmpty
                      ? ''
                      : '${title[0].toUpperCase()}${title.substring(1)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyles.mini.copyWith(color: colors.textBase),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _toggleSearch() {
    setState(() {
      _showSearchBox = !_showSearchBox;
      if (_showSearchBox) {
        searchBoxFocusNode.requestFocus();
      } else {
        _textController.clear();
        _searchText = '';
        _applyFiltering();
        _remoteHost = null;
        _remoteBytes = null;
        _remoteLoading = false;
        _remoteMissing = false;
        _remoteFailed = false;
      }
    });
  }

  void _applyFilteringAndRefresh() {
    setState(_applyFiltering);
    _updateRemoteCandidate();
  }

  void _applyFiltering() {
    if (_searchText.isEmpty) {
      _filteredIndices = null;
      return;
    }
    _filteredIndices = _catalog?.search(query: _searchText);
  }

  void _updateRemoteCandidate() {
    if (!_remoteIconsEnabled) return;

    final host = extractRemoteIconHost(_searchText);
    if (host == null) {
      if (_remoteHost != null ||
          _remoteBytes != null ||
          _remoteLoading ||
          _remoteMissing ||
          _remoteFailed) {
        setState(() {
          _remoteHost = null;
          _remoteBytes = null;
          _remoteLoading = false;
          _remoteMissing = false;
          _remoteFailed = false;
        });
      }
      return;
    }

    if (host == _remoteHost &&
        (_remoteLoading ||
            _remoteBytes != null ||
            _remoteMissing ||
            _remoteFailed)) {
      return;
    }

    final service = RemoteIconService.instance;
    final cached = service.getCachedSync(host);
    if (cached != null && service.getCachedFit(host, cached) == null) {
      unawaited(_fetchRemoteCandidate(host, cached: cached));
      return;
    }
    setState(() {
      _remoteHost = host;
      _remoteBytes = cached;
      _remoteLoading = false;
      _remoteMissing = false;
      _remoteFailed = false;
    });
  }

  void _submitRemoteLookup() {
    if (!_remoteIconsEnabled) return;
    final host = _remoteHost;
    if (host == null ||
        _remoteLoading ||
        _remoteBytes != null ||
        _remoteMissing) {
      return;
    }
    unawaited(_fetchRemoteCandidate(host, bypassBackoff: _remoteFailed));
  }

  Future<void> _fetchRemoteCandidate(
    String host, {
    bool bypassBackoff = false,
    Uint8List? cached,
  }) async {
    setState(() {
      _remoteHost = host;
      _remoteBytes = null;
      _remoteLoading = true;
      _remoteMissing = false;
      _remoteFailed = false;
    });
    final service = RemoteIconService.instance;
    final result = cached == null
        ? await service.fetchIcon(host, bypassBackoff: bypassBackoff)
        : icons_api.IconFetchResult.found(bytes: cached);
    Uint8List? decoded;
    if (result case icons_api.IconFetchResult_Found(:final bytes)) {
      if (await service.measureFit(host, bytes) != null) {
        decoded = bytes;
      } else {
        await service.discardInvalid(host, bytes);
      }
    }
    if (!mounted || _remoteHost != host) return;
    setState(() {
      _remoteLoading = false;
      _remoteBytes = decoded;
      _remoteMissing = result is icons_api.IconFetchResult_Missing;
      _remoteFailed = decoded == null && !_remoteMissing;
    });
  }

  Future<void> _enableRemoteIcons() async {
    if (_remoteIconsEnabled) return;
    await PreferenceService.instance.setShouldFetchRemoteIcons(true);
    if (!mounted) return;
    setState(() {
      _remoteIconsEnabled = true;
    });
    _updateRemoteCandidate();
  }

  Widget? _remoteBanner(BuildContext context) {
    if (_remoteIconsEnabled && _remoteHost != null) {
      return _buildWebsiteIconCard(context);
    }
    if (!_remoteIconsEnabled && _searchText.trim().isNotEmpty) {
      return _buildEnableRemoteIconsCard(context);
    }
    return null;
  }

  Widget _buildRemoteBannerCard(
    BuildContext context, {
    required String identifier,
    required Widget leading,
    required String title,
    required String subtitle,
    String? semanticLabel,
    bool isButton = true,
    VoidCallback? onTap,
    Widget? trailing,
  }) {
    final colors = context.componentColors;
    return Semantics(
      button: isButton,
      label: semanticLabel,
      identifier: identifier,
      child: Material(
        color: colors.fillLight,
        borderRadius: BorderRadius.circular(Radii.button),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Spacing.md,
              vertical: Spacing.sm,
            ),
            child: Row(
              children: [
                SizedBox(width: 40, height: 40, child: Center(child: leading)),
                const SizedBox(width: Spacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.body.copyWith(color: colors.textBase),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyles.mini.copyWith(
                          color: colors.textLight,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: Spacing.sm),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEnableRemoteIconsCard(BuildContext context) {
    final colors = context.componentColors;
    return _buildRemoteBannerCard(
      context,
      identifier: 'auth_enable_remote_icons',
      isButton: false,
      leading: Icon(Icons.public, size: 28, color: colors.textLight),
      title: pendingTranslation('Use website icons'),
      subtitle: pendingTranslation("Fetched privately through Ente's server."),
      trailing: ToggleSwitchComponent.async(
        value: () => _remoteIconsEnabled,
        showStateIcon: false,
        onChanged: _enableRemoteIcons,
      ),
    );
  }

  Widget _buildWebsiteIconCard(BuildContext context) {
    final colors = context.componentColors;
    final host = _remoteHost!;
    final bytes = _remoteBytes;
    final canSelect = !_remoteLoading && bytes != null;
    final canFetch = !_remoteLoading && bytes == null && !_remoteMissing;

    final (leading, subtitle, onTap, trailing) = _remoteLoading
        ? (
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            pendingTranslation('Fetching website icon...'),
            null,
            null,
          )
        : bytes != null
        ? (
            WebsiteIcon(
              host: host,
              bytes: bytes,
              width: 40,
              fallback: Icon(Icons.public, size: 28, color: colors.textLight),
            ),
            pendingTranslation('Use website icon'),
            () => Navigator.of(
              context,
            ).pop(SelectedIcon(title: host, source: IconSource.website)),
            Icon(
              Icons.chevron_right,
              size: IconSizes.medium,
              color: colors.textLight,
            ),
          )
        : _remoteMissing
        ? (
            Icon(Icons.public, size: 28, color: colors.textLight),
            pendingTranslation('No website icon found'),
            null,
            null,
          )
        : _remoteFailed
        ? (
            Icon(Icons.public, size: 28, color: colors.textLight),
            pendingTranslation("Couldn't fetch website icon"),
            () => unawaited(_fetchRemoteCandidate(host, bypassBackoff: true)),
            Text(
              pendingTranslation('Retry'),
              style: TextStyles.body.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          )
        : (
            Icon(Icons.public, size: 28, color: colors.textLight),
            pendingTranslation('Tap to fetch website icon'),
            () => unawaited(_fetchRemoteCandidate(host)),
            Text(
              pendingTranslation('Fetch'),
              style: TextStyles.body.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          );

    return _buildRemoteBannerCard(
      context,
      identifier: 'auth_website_icon_choice',
      semanticLabel: host,
      isButton: canSelect || canFetch,
      leading: leading,
      title: host,
      subtitle: subtitle,
      onTap: onTap,
      trailing: trailing,
    );
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (!mounted) return false;
    if (event is KeyDownEvent) {
      _pressedKeys.add(event.logicalKey);
    } else if (event is KeyUpEvent) {
      _pressedKeys.remove(event.logicalKey);
    }

    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;

    final primaryFocus = FocusManager.instance.primaryFocus;
    final isEditableTextFocused = primaryFocus?.context?.widget is EditableText;
    if (isEditableTextFocused && !searchBoxFocusNode.hasFocus) return false;

    if (event is! KeyDownEvent) return false;
    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final isModifierPressed = Platform.isMacOS || Platform.isIOS
        ? pressed.any(
            {
              LogicalKeyboardKey.metaLeft,
              LogicalKeyboardKey.meta,
              LogicalKeyboardKey.metaRight,
            }.contains,
          )
        : pressed.any(
            {
              LogicalKeyboardKey.controlLeft,
              LogicalKeyboardKey.control,
              LogicalKeyboardKey.controlRight,
            }.contains,
          );

    if (isModifierPressed && event.logicalKey == LogicalKeyboardKey.keyF) {
      if (!_showSearchBox) _toggleSearch();
      _textController.clear();
      _searchText = '';
      _applyFilteringAndRefresh();
      searchBoxFocusNode.requestFocus();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _showSearchBox) {
      _toggleSearch();
      return true;
    }
    return false;
  }
}
