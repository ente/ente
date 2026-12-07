import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/local_import_progress.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/dialog_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/home/referral_source_bubble.dart";
import "package:photos/ui/home/wizard_ducky_widget.dart";
import "package:photos/ui/settings/backup/backup_folder_selection_page.dart";
import "package:photos/utils/email_util.dart";

class LoadingPhotosWidget extends StatefulWidget {
  final bool isOnboardingFlow;
  final VoidCallback? onDone;
  final Widget Function()? onFolderSelectionComplete;

  const LoadingPhotosWidget({
    super.key,
    this.isOnboardingFlow = true,
    this.onDone,
    this.onFolderSelectionComplete,
  });

  @override
  State<LoadingPhotosWidget> createState() => _LoadingPhotosWidgetState();
}

class _LoadingPhotosWidgetState extends State<LoadingPhotosWidget> {
  static const _minimumQuestionDuration = Duration(seconds: 7);
  static const _unsentAnswerGrace = Duration(seconds: 10);
  static const _slowImportDuration = Duration(seconds: 60);
  static const _homeRefreshDelay = Duration(milliseconds: 250);
  static const double _duckyMinHeight = 64;
  static const double _duckyBottomGap = 40;
  static const double _topGapShare = 118;
  static const double _bottomGapShare = 58;
  static const double _otherFieldHeight = 52;

  final _otherController = TextEditingController();
  final _otherFocusNode = FocusNode();
  final _otherTapGroup = Object();
  final _isImportSlow = ValueNotifier(false);
  late final StreamSubscription<SyncStatusUpdate> _firstImportEvent;
  late final StreamSubscription<LocalImportProgressEvent> _importProgressEvent;
  late final Timer _slowImportTimer;
  late final bool _asksReferralSource;
  Timer? _minimumTimer;
  Timer? _graceTimer;
  ReferralSource? _selectedSource;
  String? _sentOther;
  String? _folderName;
  bool _hasImportCompleted = false;
  bool _hasLeft = false;
  bool _wasKeyboardOpen = false;

  bool get _hasUnsentOther {
    final typed = _otherController.text.trim();
    return _selectedSource == ReferralSource.other &&
        typed.isNotEmpty &&
        typed != _sentOther;
  }

  @override
  void initState() {
    super.initState();
    _asksReferralSource = UserService.instance.shouldAskReferralSource;
    if (_asksReferralSource) {
      unawaited(UserService.instance.setShouldAskReferralSource(false));
      _otherFocusNode.addListener(_onOtherFocusChanged);
      _minimumTimer = Timer(_minimumQuestionDuration, _leaveIfReady);
    }
    _hasImportCompleted = widget.isOnboardingFlow
        ? LocalSyncService.instance.hasCompletedFirstImportOrBypassed()
        : LocalSyncService.instance.hasCompletedFirstImport();
    if (_hasImportCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leaveIfReady());
    }
    _slowImportTimer = Timer(
      _slowImportDuration,
      () => _isImportSlow.value = !_hasImportCompleted,
    );
    _firstImportEvent = Bus.instance.on<SyncStatusUpdate>().listen((event) {
      if (event.status == SyncStatus.completedFirstGalleryImport) {
        _hasImportCompleted = true;
        _isImportSlow.value = false;
        _leaveIfReady();
      }
    });
    _importProgressEvent = Bus.instance.on<LocalImportProgressEvent>().listen((
      event,
    ) {
      if (mounted) {
        setState(() => _folderName = event.folderName);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isKeyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (_wasKeyboardOpen && !isKeyboardOpen) {
      _otherFocusNode.unfocus();
    }
    _wasKeyboardOpen = isKeyboardOpen;
  }

  @override
  void dispose() {
    if (!_hasLeft) {
      _sendAnswer();
    }
    _firstImportEvent.cancel();
    _importProgressEvent.cancel();
    _slowImportTimer.cancel();
    _minimumTimer?.cancel();
    _graceTimer?.cancel();
    _isImportSlow.dispose();
    _otherFocusNode.dispose();
    _otherController.dispose();
    super.dispose();
  }

  void _onOtherFocusChanged() {
    _graceTimer?.cancel();
    if (_otherFocusNode.hasFocus) return;
    if (_hasUnsentOther) {
      _graceTimer = Timer(_unsentAnswerGrace, _leaveIfReady);
    } else {
      _leaveIfReady();
    }
  }

  void _selectSource(ReferralSource source) {
    final selected = _selectedSource == source ? null : source;
    setState(() => _selectedSource = selected);
    unawaited(
      UserService.instance.setPendingReferralSource(
        selected == ReferralSource.other ? _sentOther : selected?.value,
      ),
    );
    if (selected == ReferralSource.other) {
      _otherFocusNode.requestFocus();
    } else if (_otherFocusNode.hasFocus) {
      _otherFocusNode.unfocus();
    } else {
      _graceTimer?.cancel();
      _leaveIfReady();
    }
  }

  void _submitOther() {
    final typed = _otherController.text.trim();
    _sentOther = typed.isEmpty ? null : typed;
    unawaited(UserService.instance.setPendingReferralSource(_sentOther));
    _graceTimer?.cancel();
    if (_otherFocusNode.hasFocus) {
      _otherFocusNode.unfocus();
    } else {
      _leaveIfReady();
    }
  }

  void _sendAnswer() {
    if (_asksReferralSource) {
      unawaited(UserService.instance.syncPendingReferralSource());
    }
  }

  void _leaveIfReady() {
    if (!mounted ||
        _hasLeft ||
        !_hasImportCompleted ||
        (_minimumTimer?.isActive ?? false) ||
        (_graceTimer?.isActive ?? false) ||
        _otherFocusNode.hasFocus) {
      return;
    }
    _hasLeft = true;
    _sendAnswer();
    unawaited(_leave());
  }

  Future<void> _leave() async {
    if (widget.isOnboardingFlow) {
      final onDone = widget.onDone;
      if (permissionService.hasGrantedLimitedPermissions() ||
          backupPreferenceService.isOnlyNewBackupEnabled) {
        onDone?.call();
        return;
      }
      unawaited(
        routeToPage(
          context,
          const BackupFolderSelectionPage(
            isOnboarding: true,
            isFirstBackup: true,
          ),
        ),
      );
      if (onDone != null) {
        Future.delayed(_homeRefreshDelay, onDone);
      }
      return;
    }

    final selectionResult = await routeToPage<bool>(
      context,
      const BackupFolderSelectionPage(
        isOnboarding: false,
        isFirstBackup: false,
      ),
    );

    if (!mounted) {
      return;
    }

    if (widget.onFolderSelectionComplete != null) {
      replacePage(
        context,
        widget.onFolderSelectionComplete!(),
        result: selectionResult,
      );
    } else {
      Navigator.of(context).pop(selectionResult);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Scaffold(
      backgroundColor: colors.backgroundBase,
      body: TextFieldTapRegion(
        groupId: _otherTapGroup,
        child: SafeArea(
          child: Stack(
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final bubbleBottomGap =
                      _selectedSource == ReferralSource.other
                      ? Spacing.xxl
                      : Spacing.xxl + Spacing.xl + _otherFieldHeight;
                  return Column(
                    children: [
                      Expanded(child: _buildStatus(context)),
                      if (_asksReferralSource) ...[
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: math.max(
                              0,
                              constraints.maxHeight - bubbleBottomGap,
                            ),
                          ),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Spacing.xxl,
                            ),
                            child: ReferralSourceBubble(
                              selected: _selectedSource,
                              onSelected: _selectSource,
                              otherController: _otherController,
                              otherFocusNode: _otherFocusNode,
                              otherTapGroup: _otherTapGroup,
                              onOtherSubmitted: _submitOther,
                            ),
                          ),
                        ),
                        SizedBox(height: bubbleBottomGap),
                      ],
                    ],
                  );
                },
              ),
              Positioned(
                top: Spacing.sm,
                right: Spacing.sm,
                child: _buildHelp(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatus(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = TextStyles.display2.copyWith(color: colors.textBase);
    final folderName = _folderName;
    return LayoutBuilder(
      builder: (context, constraints) {
        final textWidth = math.max(0.0, constraints.maxWidth - 2 * Spacing.xxl);
        final titlePainter = TextPainter(
          text: TextSpan(
            text: strings.gettingYourPhotosReady,
            style: titleStyle,
          ),
          textAlign: TextAlign.center,
          textDirection: Directionality.of(context),
          textScaler: scaler,
        )..layout(maxWidth: textWidth);
        final subtitleHeight =
            scaler.scale(TextStyles.body.fontSize!) * TextStyles.body.height!;
        final textHeight = titlePainter.height + Spacing.sm + subtitleHeight;
        titlePainter.dispose();
        if (constraints.maxHeight < textHeight) {
          return const SizedBox.shrink();
        }
        final duckySpace = constraints.maxHeight - textHeight - _duckyBottomGap;
        final duckyHeight = math.min(
          WizardDuckyWidget.height,
          duckySpace *
              WizardDuckyWidget.height /
              (WizardDuckyWidget.height + _topGapShare + _bottomGapShare),
        );
        final showsDucky = duckyHeight >= _duckyMinHeight;
        final freeHeight =
            constraints.maxHeight -
            textHeight -
            (showsDucky ? duckyHeight + _duckyBottomGap : 0);
        final topGap =
            freeHeight *
            (_asksReferralSource
                ? _topGapShare / (_topGapShare + _bottomGapShare)
                : 0.5);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: topGap),
            Visibility(
              visible: showsDucky,
              maintainState: true,
              child: Padding(
                padding: const EdgeInsets.only(bottom: _duckyBottomGap),
                child: SizedBox(
                  height: math.max(0, duckyHeight),
                  child: const WizardDuckyWidget(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.xxl),
              child: Column(
                children: [
                  Text(
                    strings.gettingYourPhotosReady,
                    textAlign: TextAlign.center,
                    style: titleStyle,
                  ),
                  const SizedBox(height: Spacing.sm),
                  SizedBox(
                    height: subtitleHeight,
                    child: folderName == null
                        ? null
                        : Text(
                            strings.processingImport(folderName: folderName),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyles.body.copyWith(
                              color: colors.textLight,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHelp() {
    return ValueListenableBuilder(
      valueListenable: _isImportSlow,
      builder: (context, isImportSlow, _) {
        if (!isImportSlow) {
          return const SizedBox.shrink();
        }
        return IconButtonComponent(
          variant: IconButtonComponentVariant.unfilled,
          shouldSurfaceExecutionStates: false,
          tooltip: context.strings.contactSupport,
          icon: const HugeIcon(icon: HugeIcons.strokeRoundedHelpCircle),
          onTap: () {
            showDialogWidget(
              context: context,
              title: context.strings.oops,
              icon: Icons.error_outline_outlined,
              body: context.strings.localSyncErrorMessage,
              isDismissible: true,
              buttons: [
                ButtonWidget(
                  buttonType: ButtonType.primary,
                  labelText: context.strings.contactSupport,
                  buttonAction: ButtonAction.second,
                  onTap: () async {
                    await sendLogs(
                      context,
                      context.strings.contactSupport,
                      "support@ente.com",
                      postShare: () {},
                    );
                  },
                ),
              ],
            );
          },
        );
      },
    );
  }
}
