import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/multi_select_action_requested_event.dart';
import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/onboarding/view/setup_enter_secret_key_page.dart';
import 'package:ente_auth/services/local_backup_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/store/code_display_store.dart';
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/ui/code_timer_progress.dart';
import 'package:ente_auth/ui/code_widget_layout_utils.dart';
import 'package:ente_auth/ui/components/auth_qr_dialog.dart';
import 'package:ente_auth/ui/components/note_dialog.dart';
import 'package:ente_auth/ui/home/shortcuts.dart';
import 'package:ente_auth/ui/share/code_share.dart';
import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:ente_auth/utils/dialog_util.dart';
import 'package:ente_auth/utils/toast_util.dart';
import 'package:ente_auth/utils/totp_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_lock_screen/local_authentication_service.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_context_menu/flutter_context_menu.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:move_to_background/move_to_background.dart';

class CodeWidget extends StatefulWidget {
  final Code code;
  final bool isCompactMode;
  final CodeSortKey? sortKey;
  final bool isReordering;
  final bool enableDesktopContextActions;
  final List<Code> Function()? selectedCodesBuilder;
  final FocusNode? focusNode;
  final Color? backgroundColor;

  const CodeWidget(
    this.code, {
    super.key,
    required this.isCompactMode,
    this.sortKey,
    this.isReordering = false,
    this.enableDesktopContextActions = false,
    this.selectedCodesBuilder,
    this.focusNode,
    this.backgroundColor,
  });

  @override
  State<CodeWidget> createState() => _CodeWidgetState();
}

class _CodeWidgetState extends State<CodeWidget> {
  Timer? _everySecondTimer;
  final ValueNotifier<String> _currentCode = ValueNotifier<String>("");
  final ValueNotifier<String> _nextCode = ValueNotifier<String>("");
  final Logger logger = Logger("_CodeWidgetState");
  bool _isInitialized = false;
  late bool hasConfiguredAccount;
  late bool _shouldShowLargeIcon;
  late bool _hideCode;
  bool isMaskingEnabled = false;
  int _codeTimeStep = -1;
  int lastRefreshTime = 0;
  bool ignorePin = false;
  // Cached localization string to avoid BuildContext access in async callbacks
  String _errorText = 'Error';
  bool _isFocused = false;
  bool _isHovered = false;

  @override
  void initState() {
    super.initState();
    isMaskingEnabled = PreferenceService.instance.shouldHideCodes();

    _hideCode = isMaskingEnabled;
    _everySecondTimer = Timer.periodic(const Duration(milliseconds: 500), (
      Timer t,
    ) {
      if (!mounted) return;
      int newStep = 0;
      int epochSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (widget.code.type != Type.hotp) {
        newStep = ((epochSeconds.round()) ~/ widget.code.period).floor();
      } else {
        newStep = widget.code.counter;
      }
      if (_codeTimeStep != newStep ||
          epochSeconds - lastRefreshTime > widget.code.period) {
        String newCode = _getCurrentOTP();
        if (newCode != _currentCode.value && mounted) {
          _currentCode.value = newCode;
          if (widget.code.type.isTOTPCompatible) {
            _nextCode.value = _getNextTotp();
          }
          _codeTimeStep = newStep;
          lastRefreshTime = epochSeconds;
        }
      }
    });
    hasConfiguredAccount = Configuration.instance.hasConfiguredAccount();
  }

  @override
  void didUpdateWidget(covariant CodeWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code) {
      _currentCode.value = _getCurrentOTP();
      if (widget.code.type.isTOTPCompatible) {
        _nextCode.value = _getNextTotp();
      } else {
        _nextCode.value = "";
      }
    }
  }

  @override
  void dispose() {
    _everySecondTimer?.cancel();
    _currentCode.dispose();
    _nextCode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ignorePin = widget.sortKey != null && widget.sortKey == CodeSortKey.manual;
    if (isMaskingEnabled != PreferenceService.instance.shouldHideCodes()) {
      isMaskingEnabled = PreferenceService.instance.shouldHideCodes();
      _hideCode = isMaskingEnabled;
    }
    _shouldShowLargeIcon = PreferenceService.instance.shouldShowLargeIcons();
    if (!_isInitialized) {
      _currentCode.value = _getCurrentOTP();
      if (widget.code.type.isTOTPCompatible) {
        _nextCode.value = _getNextTotp();
      }
      _isInitialized = true;
    }
    final l10n = context.strings;
    _errorText = l10n.error;

    Widget getCardContents(
      StringsLocalizations l10n, {
      required CodeCardMetrics metrics,
      required bool isDesktop,
      required bool isSelected,
      required bool isSelectionActive,
    }) {
      return Stack(
        children: [
          Padding(
            padding: metrics.contentPadding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Padding(
                  padding: EdgeInsets.only(bottom: metrics.rowGap),
                  child: _buildHeaderRow(
                    l10n,
                    metrics: metrics,
                    isDesktop: isDesktop,
                    isSelected: isSelected,
                    isSelectionActive: isSelectionActive,
                  ),
                ),
                _buildCodesRow(
                  l10n,
                  metrics: metrics,
                  isSelectionActive: isSelectionActive,
                ),
              ],
            ),
          ),
          if (widget.code.type.isTOTPCompatible)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  switchInCurve: Curves.easeIn,
                  switchOutCurve: Curves.easeOut,
                  transitionBuilder: (child, animation) =>
                      FadeTransition(opacity: animation, child: child),
                  child: isSelectionActive
                      ? const SizedBox.shrink()
                      : CodeTimerProgress(
                          key: ValueKey('period_${widget.code.period}'),
                          period: widget.code.period,
                          isCompactMode: widget.isCompactMode,
                          timeOffsetInMilliseconds: PreferenceService.instance
                              .timeOffsetInMilliSeconds(),
                        ),
                ),
              ),
            ),
        ],
      );
    }

    Widget clippedCard(
      StringsLocalizations l10n,
      CodeCardMetrics metrics,
      bool isDesktop,
    ) {
      final colors = context.componentColors;
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final borderRadius = BorderRadius.circular(Radii.lg);

      return ValueListenableBuilder<Set<String>>(
        valueListenable: CodeDisplayStore.instance.selectedCodeIds,
        builder: (context, selectedIds, child) {
          final isSelected = selectedIds.contains(widget.code.selectionKey);
          final isSelectionActive = selectedIds.isNotEmpty;

          final surface = widget.backgroundColor ?? Theme.of(context).cardColor;
          final Color cardColor;
          if (isSelected) {
            cardColor = _isHovered
                ? colors.primaryLightHover
                : colors.primaryLight;
          } else if (isDark) {
            cardColor = _isHovered ? colors.fillDarkest : surface;
          } else {
            cardColor = _isHovered
                ? Color.lerp(surface, colors.fillDark, 0.8)!
                : surface;
          }

          final Color borderColor;
          final double borderWidth;
          if (isSelected) {
            borderColor = colors.primary;
            borderWidth = 2;
          } else if (_isFocused) {
            borderColor = colors.textBase;
            borderWidth = 1.5;
          } else if (isDark) {
            borderColor = _isHovered ? colors.strokeDark : colors.strokeFaint;
            borderWidth = 1;
          } else {
            borderColor = Colors.transparent;
            borderWidth = 0;
          }

          return Stack(
            children: [
              Actions(
                actions: {
                  CopyIntent: CallbackAction<CopyIntent>(
                    onInvoke: (intent) => _copyCurrentOTPToClipboard(),
                  ),
                  CopyNextIntent: CallbackAction<CopyNextIntent>(
                    onInvoke: (intent) {
                      if (!widget.code.type.isTOTPCompatible) {
                        showToast(context, context.strings.notSupportedForHOTP);
                        return null;
                      }
                      _copyNextToClipboard();
                      return null;
                    },
                  ),
                },
                child: AnimatedContainer(
                  duration: Motion.quick,
                  curve: Curves.easeInOut,
                  decoration: BoxDecoration(
                    borderRadius: borderRadius,
                    color: cardColor,
                  ),
                  child: ClipRRect(
                    borderRadius: borderRadius,
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        focusNode: widget.focusNode,
                        customBorder: RoundedRectangleBorder(
                          borderRadius: borderRadius,
                        ),
                        canRequestFocus: true,
                        onFocusChange: (hasFocus) {
                          if (_isFocused != hasFocus) {
                            setState(() {
                              _isFocused = hasFocus;
                            });
                          }
                        },
                        onHover: (hovered) {
                          if (_isHovered != hovered) {
                            setState(() {
                              _isHovered = hovered;
                            });
                          }
                        },
                        hoverColor: Colors.transparent,
                        focusColor: Colors.transparent,
                        splashColor: colors.textBase.withValues(alpha: 0.04),
                        highlightColor: colors.textBase.withValues(alpha: 0.04),
                        onTap: () {
                          final store = CodeDisplayStore.instance;
                          if (store.isSelectionModeActive.value) {
                            store.toggleSelection(widget.code.selectionKey);
                          } else {
                            _copyCurrentOTPToClipboard();
                          }
                        },
                        onDoubleTap: isMaskingEnabled
                            ? () {
                                setState(() {
                                  _hideCode = !_hideCode;
                                });
                              }
                            : null,
                        onLongPress: widget.isReordering
                            ? null
                            : () {
                                CodeDisplayStore.instance.toggleSelection(
                                  widget.code.selectionKey,
                                );
                              },
                        child: getCardContents(
                          l10n,
                          metrics: metrics,
                          isDesktop: isDesktop,
                          isSelected: isSelected,
                          isSelectionActive: isSelectionActive,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedContainer(
                    duration: Motion.quick,
                    curve: Curves.easeInOut,
                    decoration: BoxDecoration(
                      borderRadius: borderRadius,
                      border: borderWidth > 0
                          ? Border.all(color: borderColor, width: borderWidth)
                          : null,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      );
    }

    final bool isIOS = !kIsWeb && Platform.isIOS;
    final bool isDesktop = PlatformDetector.isDesktop();
    final Widget content = LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final metrics = resolveCodeCardMetrics(
          availableWidth: availableWidth,
          isDesktop: isDesktop,
          isCompactMode: widget.isCompactMode,
          showLargeIcons: _shouldShowLargeIcon,
        );

        final card = clippedCard(l10n, metrics, isDesktop);
        if (!isDesktop) return card;
        return ValueListenableBuilder<Set<String>>(
          valueListenable: CodeDisplayStore.instance.selectedCodeIds,
          child: card,
          builder: (context, selectedIds, child) => ContextMenuRegion(
            contextMenu: ContextMenu(
              entries: _buildContextMenuEntries(context, l10n, selectedIds),
              padding: const EdgeInsets.all(8),
            ),
            child: child!,
          ),
        );
      },
    );

    final Widget scaledContent;
    if (isIOS) {
      final double scale = capCodeWidgetTextScaleForIOS(
        MediaQuery.textScalerOf(context).scale(1.0),
      );
      scaledContent = MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: content,
      );
    } else {
      scaledContent = content;
    }

    return Semantics(
      container: true,
      identifier: 'auth_code_item',
      label: [
        widget.code.issuer,
        widget.code.account,
      ].where((value) => value.isNotEmpty).join(', '),
      child: scaledContent,
    );
  }

  Widget _buildHeaderRow(
    StringsLocalizations l10n, {
    required CodeCardMetrics metrics,
    required bool isDesktop,
    required bool isSelected,
    required bool isSelectionActive,
  }) {
    final colors = context.componentColors;
    final rawIconData = widget.code.display.isCustomIcon
        ? widget.code.display.iconID
        : widget.code.issuer;
    final provider = safeDecode(rawIconData).trim();
    final issuer = safeDecode(widget.code.issuer).trim();
    final account = safeDecode(widget.code.account).trim();
    final double badgeSize = widget.isCompactMode ? 20 : 24;
    final bool isPinned = !ignorePin && widget.code.isPinned;
    final bool isNotSynced =
        hasConfiguredAccount && !(widget.code.hasSynced ?? false);
    final bool hasNote = widget.code.note.trim().isNotEmpty;
    final bool hasBadges = isPinned || isNotSynced || hasNote;

    final Widget trailingContent;
    if (isSelected) {
      trailingContent = Container(
        key: const ValueKey('code_card_selected_badge'),
        width: badgeSize,
        height: badgeSize,
        decoration: BoxDecoration(color: colors.green, shape: BoxShape.circle),
        alignment: Alignment.center,
        child: HugeIcon(
          icon: HugeIcons.strokeRoundedTick02,
          size: widget.isCompactMode ? 12 : 14,
          strokeWidth: 2.4,
          color: colors.specialWhite,
        ),
      );
    } else if (hasBadges) {
      final badgeItems = <Widget>[
        if (hasNote)
          IgnorePointer(
            ignoring: isSelectionActive,
            child: Tooltip(
              message: l10n.notes,
              child: Semantics(
                button: true,
                label: l10n.notes,
                child: InkWell(
                  key: const ValueKey('code_card_note_button'),
                  onTap: () => _onShowNotesPressed(null),
                  customBorder: const CircleBorder(),
                  child: SizedBox.square(
                    dimension: badgeSize,
                    child: Center(
                      child: HugeIcon(
                        icon: HugeIcons.strokeRoundedNote,
                        size: widget.isCompactMode ? 16 : 18,
                        color: colors.textLight,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (isNotSynced)
          SizedBox.square(
            key: const ValueKey('code_card_unsynced_badge'),
            dimension: badgeSize,
            child: Center(
              child: HugeIcon(
                icon: HugeIcons.strokeRoundedCloudOff,
                size: widget.isCompactMode ? 18 : 22,
                color: colors.textLighter,
              ),
            ),
          ),
        if (isPinned)
          SizedBox.square(
            key: const ValueKey('code_card_pin_badge'),
            dimension: badgeSize,
            child: Center(
              child: Transform.rotate(
                angle: math.pi / 4,
                child: Icon(
                  Icons.push_pin,
                  size: widget.isCompactMode ? 16 : 20,
                  color: colors.textLighter,
                ),
              ),
            ),
          ),
      ];
      final double badgeGap = widget.isCompactMode ? 6 : Spacing.sm;
      trailingContent = Row(
        key: ValueKey('badges_${hasNote}_${isNotSynced}_$isPinned'),
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < badgeItems.length; i++) ...[
            if (i > 0) SizedBox(width: badgeGap),
            badgeItems[i],
          ],
        ],
      );
    } else {
      trailingContent = const SizedBox.shrink(key: ValueKey('no_badges'));
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (provider.isNotEmpty) ...[
          IconUtils.instance.getIcon(
            context,
            provider,
            width: metrics.avatarSize,
            iconSrc: widget.code.display.isCustomIcon
                ? widget.code.display.iconSrc
                : null,
          ),
          SizedBox(width: metrics.headerGap),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                issuer,
                style:
                    (widget.isCompactMode
                            ? TextStyles.bodyBold
                            : (isDesktop ? TextStyles.h2 : TextStyles.large))
                        .copyWith(color: colors.textBase),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (account.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  account,
                  style:
                      (widget.isCompactMode ? TextStyles.mini : TextStyles.body)
                          .copyWith(color: colors.textDark),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
        if (isSelected || hasBadges) const SizedBox(width: Spacing.sm),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          switchInCurve: Curves.easeIn,
          switchOutCurve: Curves.easeOut,
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            child: ScaleTransition(scale: anim, child: child),
          ),
          child: trailingContent,
        ),
      ],
    );
  }

  Widget _buildCodesRow(
    StringsLocalizations l10n, {
    required CodeCardMetrics metrics,
    required bool isSelectionActive,
  }) {
    final colors = context.componentColors;
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: ValueListenableBuilder<String>(
              valueListenable: _currentCode,
              builder: (context, value, child) {
                final code = _getFormattedCode(value);
                final style =
                    (widget.isCompactMode
                            ? TextStyles.display2
                            : TextStyles.display1)
                        .copyWith(
                          color: colors.textBase,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        );
                return Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      code,
                      style: style,
                      maxLines: 1,
                      softWrap: false,
                      textDirection: TextDirection.ltr,
                    ),
                  ),
                );
              },
            ),
          ),
          SizedBox(width: metrics.codeRowGap),
          if (widget.code.type.isTOTPCompatible)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    constraints.maxWidth * metrics.nextColumnMaxWidthFraction,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: IgnorePointer(
                  ignoring: isSelectionActive,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(Radii.sm),
                    onTap: _copyNextToClipboard,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          l10n.nextTotpTitle,
                          maxLines: 1,
                          softWrap: false,
                          style:
                              (widget.isCompactMode
                                      ? TextStyles.mini
                                      : TextStyles.body.copyWith(
                                          fontSize: 13,
                                          height: 20 / 13,
                                        ))
                                  .copyWith(color: colors.textLight),
                        ),
                        const SizedBox(height: 2),
                        ValueListenableBuilder<String>(
                          valueListenable: _nextCode,
                          builder: (context, value, _) {
                            return Text(
                              _getFormattedCode(value),
                              maxLines: 1,
                              softWrap: false,
                              textDirection: TextDirection.ltr,
                              style:
                                  (widget.isCompactMode
                                          ? TextStyles.bodyBold
                                          : TextStyles.large)
                                      .copyWith(
                                        color: colors.textLight,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else
            IgnorePointer(
              ignoring: isSelectionActive,
              child: Tooltip(
                message: l10n.nextTotpTitle,
                child: Semantics(
                  button: true,
                  label: l10n.nextTotpTitle,
                  child: InkWell(
                    key: const ValueKey('code_card_hotp_next_button'),
                    onTap: _onNextHotpTapped,
                    customBorder: const CircleBorder(),
                    child: SizedBox.square(
                      dimension: widget.isCompactMode ? 32 : 36,
                      child: Center(
                        child: HugeIcon(
                          icon: HugeIcons.strokeRoundedReload,
                          size: widget.isCompactMode ? 20 : 24,
                          color: colors.textLight,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<ContextMenuEntry> _buildContextMenuEntries(
    BuildContext context,
    StringsLocalizations l10n,
    Set<String> selectedIds,
  ) {
    if (!widget.enableDesktopContextActions) {
      return _buildSingleSelectionMenu(l10n);
    }

    final multiEntries = _buildMultiSelectionContextMenu(l10n, selectedIds);
    if (multiEntries != null) {
      return multiEntries;
    }

    return _buildSingleSelectionMenu(l10n);
  }

  List<ContextMenuEntry> _buildSingleSelectionMenu(StringsLocalizations l10n) {
    final entries = <ContextMenuEntry>[];

    _addNonTrashedMenuItems(entries, l10n);
    _addEditOrRestoreMenuItem(entries, l10n);
    entries.add(const MenuDivider());
    _addDeleteOrTrashMenuItem(entries, l10n);

    return entries;
  }

  void _addNonTrashedMenuItems(
    List<ContextMenuEntry> entries,
    StringsLocalizations l10n,
  ) {
    if (widget.code.isTrashed) return;

    if (widget.code.type.canShareCodes) {
      entries.add(
        MenuItem(
          label: l10n.share,
          icon: Icons.adaptive.share_outlined,
          onSelected: () => _onSharePressed(null),
        ),
      );
    }

    entries.add(
      MenuItem(
        label: l10n.qr,
        icon: Icons.qr_code_2_outlined,
        onSelected: () => _onShowQrPressed(null),
      ),
    );

    entries.add(
      MenuItem(
        label: l10n.addTag,
        icon: Icons.local_offer_outlined,
        onSelected: () {
          CodeDisplayStore.instance.selectedCodeIds.value = {
            widget.code.selectionKey,
          };
          _triggerMultiAction(MultiSelectAction.addTag);
        },
      ),
    );

    if (widget.code.note.isNotEmpty) {
      entries.add(
        MenuItem(
          label: l10n.notes,
          icon: Icons.notes_outlined,
          onSelected: () => _onShowNotesPressed(null),
        ),
      );
    }

    if (!ignorePin) {
      entries.add(
        MenuItem(
          label: widget.code.isPinned ? l10n.unpinText : l10n.pinText,
          icon: widget.code.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
          onSelected: () => _onPinPressed(null),
        ),
      );
    }
  }

  void _addEditOrRestoreMenuItem(
    List<ContextMenuEntry> entries,
    StringsLocalizations l10n,
  ) {
    if (!widget.code.isTrashed) {
      entries.add(
        MenuItem(
          label: l10n.edit,
          icon: Icons.edit,
          onSelected: () => _onEditPressed(null),
        ),
      );
    } else {
      entries.add(
        MenuItem(
          label: l10n.restore,
          icon: Icons.restore_outlined,
          onSelected: () => _onRestoreClicked(null),
        ),
      );
    }
  }

  void _addDeleteOrTrashMenuItem(
    List<ContextMenuEntry> entries,
    StringsLocalizations l10n,
  ) {
    entries.add(
      MenuItem(
        label: widget.code.isTrashed ? l10n.delete : l10n.trash,
        value: l10n.delete,
        icon: widget.code.isTrashed ? Icons.delete_forever : Icons.delete,
        onSelected: () => widget.code.isTrashed
            ? _onDeletePressed(null)
            : _onTrashPressed(null),
      ),
    );
  }

  List<ContextMenuEntry>? _buildMultiSelectionContextMenu(
    StringsLocalizations l10n,
    Set<String> selectedIds,
  ) {
    if (selectedIds.length <= 1 ||
        !selectedIds.contains(widget.code.selectionKey)) {
      return null;
    }

    final selectedCodes = widget.selectedCodesBuilder?.call() ?? const <Code>[];
    if (selectedCodes.isEmpty) {
      return null;
    }

    final entries = <ContextMenuEntry>[];
    final bool allTrashed = selectedCodes.every((code) => code.isTrashed);

    if (allTrashed) {
      _addTrashedMultiSelectMenuItems(entries, l10n);
      return entries.isEmpty ? null : entries;
    }

    _addPinMenuItems(entries, l10n, selectedCodes);
    _addTagAndTrashMenuItems(entries, l10n);

    return entries.isEmpty ? null : entries;
  }

  void _addTrashedMultiSelectMenuItems(
    List<ContextMenuEntry> entries,
    StringsLocalizations l10n,
  ) {
    entries.add(
      MenuItem(
        label: l10n.restore,
        icon: Icons.restore_outlined,
        onSelected: () => _triggerMultiAction(MultiSelectAction.restore),
      ),
    );
    entries.add(
      MenuItem(
        label: l10n.delete,
        icon: Icons.delete_forever,
        onSelected: () => _triggerMultiAction(MultiSelectAction.deleteForever),
      ),
    );
  }

  void _addPinMenuItems(
    List<ContextMenuEntry> entries,
    StringsLocalizations l10n,
    List<Code> selectedCodes,
  ) {
    final bool allPinned = selectedCodes.every((code) => code.isPinned);
    final bool anyPinned = selectedCodes.any((code) => code.isPinned);
    final bool isMixedPinned = anyPinned && !allPinned;

    if (isMixedPinned) {
      entries.add(
        MenuItem(
          label: l10n.pinText,
          icon: Icons.push_pin_outlined,
          onSelected: () => _triggerMultiAction(MultiSelectAction.pinToggle),
        ),
      );
      entries.add(
        MenuItem(
          label: l10n.unpinText,
          icon: Icons.push_pin,
          onSelected: () => _triggerMultiAction(MultiSelectAction.unpin),
        ),
      );
    } else {
      entries.add(
        MenuItem(
          label: allPinned ? l10n.unpinText : l10n.pinText,
          icon: allPinned ? Icons.push_pin : Icons.push_pin_outlined,
          onSelected: () => _triggerMultiAction(MultiSelectAction.pinToggle),
        ),
      );
    }
  }

  void _addTagAndTrashMenuItems(
    List<ContextMenuEntry> entries,
    StringsLocalizations l10n,
  ) {
    entries.add(
      MenuItem(
        label: l10n.addTag,
        icon: Icons.local_offer_outlined,
        onSelected: () => _triggerMultiAction(MultiSelectAction.addTag),
      ),
    );

    entries.add(
      MenuItem(
        label: l10n.trash,
        icon: Icons.delete_outline,
        onSelected: () => _triggerMultiAction(MultiSelectAction.trash),
      ),
    );
  }

  void _triggerMultiAction(MultiSelectAction action) {
    Bus.instance.fire(MultiSelectActionRequestedEvent(action));
  }

  void _copyCurrentOTPToClipboard() {
    _copyToClipboard(
      _getCurrentOTP(),
      confirmationMessage: context.strings.copiedToClipboard,
    );
    _updateCodeMetadata().ignore();
  }

  void _copyNextToClipboard() {
    _copyToClipboard(
      _getNextTotp(),
      confirmationMessage: context.strings.copiedNextToClipboard,
    );
    _updateCodeMetadata().ignore();
  }

  void _onNextHotpTapped() {
    if (widget.code.type == Type.hotp) {
      CodeStore.instance
          .addCode(
            widget.code.copyWith(counter: widget.code.counter + 1),
            shouldSync: true,
          )
          .ignore();
    }
  }

  Future<void> _updateCodeMetadata() async {
    if (widget.sortKey == null) return;
    Future.delayed(const Duration(milliseconds: 100), () {
      if (mounted) {
        if (widget.sortKey == CodeSortKey.mostFrequentlyUsed ||
            widget.sortKey == CodeSortKey.recentlyUsed) {
          final display = widget.code.display;
          final Code code = widget.code.copyWith(
            display: display.copyWith(
              tapCount: display.tapCount + 1,
              lastUsedAt: DateTime.now().microsecondsSinceEpoch,
            ),
          );
          unawaited(CodeStore.instance.addCode(code));
        }
      }
    });
  }

  void _copyToClipboard(
    String content, {
    required String confirmationMessage,
  }) async {
    final shouldMinimizeOnCopy = PreferenceService.instance
        .shouldMinimizeOnCopy();

    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    showToast(context, confirmationMessage);
    if (Platform.isAndroid && shouldMinimizeOnCopy) {
      // ignore: unawaited_futures
      MoveToBackground.moveTaskToBack();
    }
  }

  Future<void> _onShowNotesPressed([bool? pop]) async {
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    await showNotesDialog(context, widget.code.note);
  }

  Future<void> _onEditPressed([bool? pop]) async {
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.editCodeAuthMessage,
        );
    if (!isAuthSuccessful) {
      return;
    }
    if (!mounted) return;
    final Code? code = await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (BuildContext context) {
          return SetupEnterSecretKeyPage(code: widget.code);
        },
      ),
    );
    if (code != null) {
      await CodeStore.instance.addCode(code);
    }
  }

  Future<void> _onShowQrPressed([bool? pop]) async {
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(context, context.strings.showQRAuthMessage);
    if (!isAuthSuccessful) {
      return;
    }
    final qrData = widget.code.rawData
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
          title: widget.code.issuer,
          subtitle: widget.code.account,
          shareFileName: 'ente_auth_qr_${widget.code.account}.png',
          shareText: 'QR code for ${widget.code.account}',
          dialogTitle: dialogContext.strings.qrCode,
          shareButtonText: dialogContext.strings.share,
        );
      },
    );
  }

  Future<void> _onSharePressed([bool? pop]) async {
    if (!widget.code.type.canShareCodes) {
      return;
    }
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.authenticateGeneric,
        );
    if (!isAuthSuccessful) {
      return;
    }
    if (!mounted) return;
    showShareDialog(context, widget.code);
  }

  Future<void> _onPinPressed([bool? pop]) async {
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    bool currentlyPinned = widget.code.isPinned;
    final display = widget.code.display;
    final Code code = widget.code.copyWith(
      display: display.copyWith(pinned: !currentlyPinned),
    );
    if (!mounted) return;
    unawaited(
      CodeStore.instance.addCode(code).then((value) {
        if (!mounted) return;
        showToast(
          context,
          !currentlyPinned
              ? context.strings.pinnedCodeMessage(code: widget.code.issuer)
              : context.strings.unpinnedCodeMessage(code: widget.code.issuer),
        );
      }),
    );
  }

  void _onDeletePressed([bool? pop]) async {
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    if (!widget.code.isTrashed) {
      showToast(context, 'Code can only be deleted from trash');
      return;
    }
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.deleteCodeAuthMessage,
        );
    if (!isAuthSuccessful) {
      return;
    }
    if (!mounted) return;
    FocusScope.of(context).requestFocus();
    final l10n = context.strings;
    if (!mounted) return;
    await showChoiceActionSheet(
      context,
      title: l10n.deleteCodeTitle,
      body: l10n.deleteCodeMessage,
      firstButtonLabel: l10n.delete,
      isCritical: true,
      firstButtonOnTap: () async {
        try {
          await CodeStore.instance.removeCode(widget.code);
          LocalBackupService.instance.triggerDailyBackupIfNeeded().ignore();
        } catch (e, s) {
          logger.severe('Failed to delete code', e, s);
          if (!mounted) return;
          showGenericErrorDialog(context: context, error: e).ignore();
        }
      },
    );
  }

  void _onTrashPressed([bool? pop]) async {
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    if (widget.code.isTrashed) {
      showToast(context, 'Code is already trashed');
      return;
    }
    bool isAuthSuccessful = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.deleteCodeAuthMessage,
        );
    if (!isAuthSuccessful) {
      return;
    }
    if (!mounted) return;
    FocusScope.of(context).requestFocus();
    final l10n = context.strings;
    final String issuerAccount = widget.code.account.isNotEmpty
        ? '${widget.code.issuer} (${widget.code.account})'
        : widget.code.issuer;
    if (!mounted) return;
    await showChoiceActionSheet(
      context,
      title: l10n.trashCode,
      body: l10n.trashCodeMessage(account: issuerAccount),
      firstButtonLabel: l10n.trash,
      isCritical: true,
      firstButtonOnTap: () async {
        try {
          final display = widget.code.display;
          final Code code = widget.code.copyWith(
            display: display.copyWith(trashed: true),
          );
          await CodeStore.instance.addCode(code);
        } catch (e) {
          logger.severe('Failed to trash code: ${e.toString()}');
          if (!mounted) return;
          showGenericErrorDialog(context: context, error: e).ignore();
        }
      },
    );
  }

  void _onRestoreClicked([bool? pop]) async {
    if (mounted && pop == true) {
      Navigator.of(context).pop();
    }
    if (!widget.code.isTrashed) {
      showToast(context, 'Code is already restored');
      return;
    }
    FocusScope.of(context).requestFocus();

    try {
      final display = widget.code.display;
      final Code code = widget.code.copyWith(
        display: display.copyWith(trashed: false),
      );
      await CodeStore.instance.addCode(code);
    } catch (e) {
      logger.severe('Failed to restore code: ${e.toString()}');
      if (mounted) {
        showGenericErrorDialog(context: context, error: e).ignore();
      }
    }
  }

  String _getCurrentOTP() {
    try {
      return getOTP(widget.code);
    } catch (e) {
      return _errorText;
    }
  }

  String _getNextTotp() {
    try {
      assert(widget.code.type.isTOTPCompatible);
      return getNextTotp(widget.code);
    } catch (e) {
      return _errorText;
    }
  }

  String _getFormattedCode(String code) {
    if (_hideCode) {
      code = code.replaceAll(RegExp(r'\S'), '•');
    }
    switch (code.length) {
      case 6:
        return "${code.substring(0, 3)} ${code.substring(3, 6)}";
      case 7:
        return "${code.substring(0, 3)} ${code.substring(3, 4)} ${code.substring(4, 7)}";
      case 8:
        return "${code.substring(0, 3)} ${code.substring(3, 5)} ${code.substring(5, 8)}";
      case 9:
        return "${code.substring(0, 3)} ${code.substring(3, 6)} ${code.substring(6, 9)}";
      default:
        return code;
    }
  }
}
