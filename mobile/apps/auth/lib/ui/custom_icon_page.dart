import 'dart:async';
import 'dart:io';

import 'package:ente_auth/models/all_icon_data.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:ente_auth/utils/dialog_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class CustomIconPage extends StatefulWidget {
  const CustomIconPage({
    super.key,
    required this.allIcons,
    required this.currentIcon,
  });

  final Map<String, AllIconData> allIcons;
  final String currentIcon;

  @override
  State<CustomIconPage> createState() => _CustomIconPageState();
}

class _CustomIconPageState extends State<CustomIconPage> {
  final bool _autoFocusSearch = PreferenceService.instance
      .shouldAutoFocusOnSearchBar();
  bool _remoteIconsEnabled = PreferenceService.instance
      .shouldFetchRemoteIcons();
  final Set<LogicalKeyboardKey> _pressedKeys = <LogicalKeyboardKey>{};
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _textController = TextEditingController();
  late final FocusNode searchBoxFocusNode;
  late Map<String, AllIconData> _filteredIcons;
  bool _showSearchBox = false;
  String _searchText = '';
  String? _remoteHost;
  Uint8List? _remoteBytes;
  bool _remoteLoading = false;
  bool _remoteMissing = false;
  bool _remoteFailed = false;

  @override
  void initState() {
    super.initState();
    _filteredIcons = widget.allIcons;
    _showSearchBox = _autoFocusSearch;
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
                        hintText: _remoteIconsEnabled
                            ? pendingTranslation(
                                'Search or enter a domain (e.g. example.com)',
                              )
                            : context.strings.searchHint,
                        autofocus: _autoFocusSearch,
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
              if (_filteredIcons.isEmpty)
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
                                if (_remoteIconsEnabled) ...[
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
                    itemCount: _filteredIcons.length,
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
    final title = _filteredIcons.keys.elementAt(index);
    final iconData = _filteredIcons[title]!;
    final selected = title.toLowerCase() == widget.currentIcon.toLowerCase();
    final iconWidget = _buildIcon(context, title, iconData);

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
          onTap: () => Navigator.of(context).pop(iconData),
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
                  '${title[0].toUpperCase()}${title.substring(1)}',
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

  Widget _buildIcon(BuildContext context, String title, AllIconData iconData) {
    final iconPath = iconData.type == IconType.simpleIcon
        ? 'assets/simple-icons/icons/${simpleIconAssetStem(title, iconData.slug)}.svg'
        : 'assets/custom-icons/icons/${iconData.slug ?? title}.svg';
    return IconUtils.instance.getSVGIcon(
      iconPath,
      title,
      iconData.color,
      40,
      context,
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
      _filteredIcons = widget.allIcons;
      return;
    }
    final query = _searchText.toLowerCase();
    _filteredIcons = {
      for (final entry in widget.allIcons.entries)
        if (entry.key.toLowerCase().contains(query)) entry.key: entry.value,
    };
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

    final cached = RemoteIconService.instance.getCachedSync(host);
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
  }) async {
    setState(() {
      _remoteHost = host;
      _remoteLoading = true;
      _remoteMissing = false;
      _remoteFailed = false;
    });
    final result = await RemoteIconService.instance.fetchIcon(
      host,
      bypassBackoff: bypassBackoff,
    );
    if (!mounted || _remoteHost != host) return;
    setState(() {
      _remoteLoading = false;
      switch (result) {
        case icons_api.IconFetchResult_Found(:final bytes):
          _remoteBytes = bytes;
          _remoteMissing = false;
          _remoteFailed = false;
        case icons_api.IconFetchResult_Missing():
          _remoteBytes = null;
          _remoteMissing = true;
          _remoteFailed = false;
        case icons_api.IconFetchResult_Unavailable():
          _remoteBytes = null;
          _remoteMissing = false;
          _remoteFailed = true;
      }
    });
  }

  Future<void> _enableRemoteIcons() async {
    if (!await confirmEnableRemoteIcons(context)) return;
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
      leading: Icon(Icons.public, size: 28, color: colors.textLight),
      title: pendingTranslation('Fetch website icons'),
      subtitle: pendingTranslation('Enable to fetch icons by website domain'),
      onTap: () => unawaited(_enableRemoteIcons()),
      trailing: Text(
        pendingTranslation('Enable'),
        style: TextStyles.body.copyWith(
          color: colors.primary,
          fontWeight: FontWeight.w600,
        ),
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
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                bytes,
                width: 36,
                height: 36,
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),
            ),
            pendingTranslation('Use website icon'),
            () => Navigator.of(context).pop(
              AllIconData(title: host, type: IconType.websiteIcon, color: null),
            ),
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
