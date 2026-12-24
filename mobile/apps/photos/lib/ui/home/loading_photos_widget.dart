import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/local_import_progress.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/dialog_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/home/first_import_view.dart";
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
  static const _minimumDuckyDuration = Duration(seconds: 3);
  static const _slowImportDuration = Duration(seconds: 60);
  static const _homeRefreshDelay = Duration(milliseconds: 250);

  final _answerController = TextEditingController();
  final _answerFocusNode = FocusNode();
  final _answerTapGroup = Object();
  final _isImportSlow = ValueNotifier(false);
  late final StreamSubscription<SyncStatusUpdate> _firstImportEvent;
  late final StreamSubscription<LocalImportProgressEvent> _importProgressEvent;
  late final Timer _slowImportTimer;
  late final bool _asksReferralSource;
  Timer? _minimumTimer;
  String? _folderName;
  bool _hasImportCompleted = false;
  bool _hasLeft = false;

  bool get _isReady =>
      _hasImportCompleted && !(_minimumTimer?.isActive ?? false);

  @override
  void initState() {
    super.initState();
    _asksReferralSource = UserService.instance.shouldAskReferralSource;
    if (_asksReferralSource) {
      if (!widget.isOnboardingFlow) {
        unawaited(UserService.instance.setShouldAskReferralSource(false));
      }
      _minimumTimer = Timer(_minimumDuckyDuration, () {
        if (mounted) setState(() {});
      });
    }
    _hasImportCompleted = widget.isOnboardingFlow
        ? LocalSyncService.instance.hasCompletedFirstImportOrBypassed()
        : LocalSyncService.instance.hasCompletedFirstImport();
    if (_hasImportCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leaveIfNotAsking());
    }
    _slowImportTimer = Timer(
      _slowImportDuration,
      () => _isImportSlow.value = !_hasImportCompleted,
    );
    _firstImportEvent = Bus.instance.on<SyncStatusUpdate>().listen((event) {
      if (event.status == SyncStatus.completedFirstGalleryImport) {
        _isImportSlow.value = false;
        if (mounted) {
          setState(() => _hasImportCompleted = true);
        } else {
          _hasImportCompleted = true;
        }
        _leaveIfNotAsking();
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
  void dispose() {
    _firstImportEvent.cancel();
    _importProgressEvent.cancel();
    _slowImportTimer.cancel();
    _minimumTimer?.cancel();
    _isImportSlow.dispose();
    _answerFocusNode.dispose();
    _answerController.dispose();
    super.dispose();
  }

  void _continue() {
    if (!_isReady || _hasLeft) return;
    unawaited(UserService.instance.setShouldAskReferralSource(false));
    final answer = _answerController.text.trim();
    if (answer.isNotEmpty) {
      unawaited(UserService.instance.sendReferralSource(answer));
    }
    _answerFocusNode.unfocus();
    _startLeaving();
  }

  void _leaveIfNotAsking() {
    if (!mounted || _hasLeft || !_hasImportCompleted || _asksReferralSource) {
      return;
    }
    _startLeaving();
  }

  void _startLeaving() {
    _hasLeft = true;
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
    return FirstImportView(
      asksQuestion: _asksReferralSource,
      isReady: _isReady,
      folderName: _folderName,
      answerController: _answerController,
      answerFocusNode: _answerFocusNode,
      answerTapGroup: _answerTapGroup,
      onContinue: _continue,
      help: _buildHelp(),
      back: widget.isOnboardingFlow ? null : _buildBack(),
    );
  }

  Widget _buildBack() {
    return IconButtonComponent(
      variant: IconButtonComponentVariant.unfilled,
      size: kMinInteractiveDimension,
      iconSize: IconSizes.medium,
      shouldSurfaceExecutionStates: false,
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      icon: Transform.flip(
        flipX: Directionality.of(context) == TextDirection.rtl,
        child: const HugeIcon(icon: HugeIcons.strokeRoundedArrowLeft02),
      ),
      onTap: () => Navigator.of(context).maybePop(),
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
