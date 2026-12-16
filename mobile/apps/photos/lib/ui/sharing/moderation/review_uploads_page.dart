import 'dart:async';

import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/services/pending_uploads_service.dart';
import 'package:photos/services/sync/remote_sync_service.dart';
import 'package:photos/ui/components/bottom_action_bar/action_bar_widget.dart';
import 'package:photos/ui/components/bottom_action_bar/selection_action_sheet.dart';
import 'package:photos/ui/tools/photo_review/widgets/review_swipe_stack.dart';
import 'package:photos/ui/viewer/actions/select_all_status_icon.dart';
import 'package:photos/ui/viewer/file/thumbnail_widget.dart';
import 'package:photos/utils/dialog_util.dart';

class ReviewUploadsPage extends StatefulWidget {
  const ReviewUploadsPage(this.collection, {super.key});

  final Collection collection;

  @override
  State<ReviewUploadsPage> createState() => _ReviewUploadsPageState();
}

enum _View { grid, cards, choices, done }

class _ReviewUploadsPageState extends State<ReviewUploadsPage> {
  static const _actionButtonSize = 60.0;
  static const _undoButtonSize = 46.0;
  static const _actionButtonSpacing = 40.0;
  static const _bottomActionInset = 25.0;

  final _logger = Logger('ReviewUploadsPage');
  final _service = PendingUploadsService.instance;
  final _stack = ReviewSwipeStackController();
  final _selected = <int>{};
  final _queue = ReviewQueue();
  List<PendingUpload> _files = [];
  _View _view = _View.grid;
  (int, int) _result = (0, 0);
  bool _loading = false;
  bool _hasLoaded = false;
  bool _submitting = false;
  String? _error;
  int? _cardStartID;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_loading || _submitting) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final files = await _service.load(widget.collection.id);
      if (!mounted) return;
      _queue.retain(files.map((upload) => upload.file.uploadedFileID!));
      setState(() {
        _files = files;
        _selected.clear();
        _hasLoaded = true;
        _loading = false;
      });
    } catch (error, stack) {
      _logger.warning('Failed to load pending uploads', error, stack);
      if (!mounted) return;
      setState(() {
        _error = context.strings.couldNotLoadUploads;
        _loading = false;
      });
    }
  }

  void _choose(int id, ReviewChoice choice) {
    if (_submitting) return;
    setState(() => _queue.choose(id, choice));
    if (_queue.choices.length != _files.length) return;
    if (_queue.rejectCount > 0) {
      setState(() => _view = _View.choices);
    } else {
      unawaited(_approveQueued());
    }
  }

  void _openSwipeView(int id) {
    if (_loading || _submitting) return;
    setState(() {
      _cardStartID = id;
      _view = _undecided.isNotEmpty ? _View.cards : _View.choices;
    });
  }

  void _undo() {
    if (_submitting || _stack.isSwipingOut) return;
    setState(_queue.undo);
  }

  List<int> _queued(ReviewChoice choice) => _queue.choices.entries
      .where((entry) => entry.value == choice)
      .map((entry) => entry.key)
      .toList();

  void _backFromCards() {
    if (_submitting || _stack.isSwipingOut || _stack.isDragging) {
      return;
    }
    if (_queue.choices.isEmpty) {
      setState(() {
        _result = (0, 0);
        _view = _View.grid;
      });
    } else {
      unawaited(_finish());
    }
  }

  void _backFromChoices() {
    if (_submitting) return;
    if (_undecided.isNotEmpty) {
      setState(() => _view = _View.cards);
    } else {
      _backFromCards();
    }
  }

  Future<void> _finish() async {
    final l10n = context.strings;
    final hasRejections = _queue.rejectCount > 0;
    final review = await showBottomSheetComponent<bool>(
      context: context,
      builder: (sheetContext) => BottomSheetComponent(
        title: l10n.finishThisReview,
        closeTooltip: l10n.close,
        content: Text(
          hasRejections
              ? l10n.reviewQueuedRejections(count: _queue.rejectCount)
              : l10n.reviewChoiceCounts(
                  approveCount: _queue.approveCount,
                  rejectCount: 0,
                ),
          textAlign: TextAlign.center,
          style: TextStyles.body.copyWith(
            color: sheetContext.componentColors.textLight,
          ),
        ),
        actions: [
          if (_view != _View.choices)
            ButtonComponent(
              label: hasRejections
                  ? l10n.reviewRejections
                  : l10n.approvePhotos(count: _queue.approveCount),
              onTap: () => Navigator.of(sheetContext).pop(true),
            ),
          ButtonComponent(
            label: l10n.discardChanges,
            variant: ButtonComponentVariant.secondary,
            onTap: () => Navigator.of(sheetContext).pop(false),
          ),
        ],
      ),
    );
    if (!mounted || review == null) return;
    if (!review) {
      setState(() {
        _queue.retain(const []);
        _result = (0, 0);
        _view = _View.grid;
      });
    } else if (hasRejections) {
      setState(() => _view = _View.choices);
    } else {
      await _confirmChoices();
    }
  }

  Future<void> _approveQueued() => _send({
    ReviewChoice.approve: _queued(ReviewChoice.approve),
  }, automatic: true);

  Future<void> _send(
    Map<ReviewChoice, List<int>> choices, {
    bool automatic = false,
  }) async {
    if (_submitting || choices.values.every((ids) => ids.isEmpty)) return;
    final showSummary = !automatic && _view != _View.grid;
    setState(() => _submitting = true);
    final previousResult = _result;
    final dialog = automatic
        ? null
        : createProgressDialog(context, context.strings.pleaseWait);
    Object? failure;
    try {
      await dialog?.show();
      for (final MapEntry(key: choice, value: ids) in choices.entries) {
        if (ids.isEmpty) continue;
        await for (final batch in _service.submit(
          widget.collection.id,
          choice.name,
          ids,
        )) {
          final sent = batch.toSet();
          _queue.remove(sent);
          _selected.removeAll(sent);
          _files.removeWhere(
            (upload) => sent.contains(upload.file.uploadedFileID),
          );
          _result = (
            _result.$1 + (choice == ReviewChoice.approve ? sent.length : 0),
            _result.$2 + (choice == ReviewChoice.reject ? sent.length : 0),
          );
        }
      }
    } catch (error, stack) {
      _logger.warning('Failed to submit review', error, stack);
      failure = error;
    }
    await dialog?.hide();
    if (mounted) {
      setState(() {
        _submitting = false;
        if (failure == null) _view = showSummary ? _View.done : _View.grid;
      });
      if (failure != null && !automatic) {
        unawaited(showGenericErrorDialog(context: context, error: failure));
      }
    }
    if (_result == previousResult) return;
    if (failure == null && !showSummary) _result = (0, 0);
    try {
      await RemoteSyncService.instance.syncCollection(widget.collection.id);
    } catch (error, stack) {
      _logger.warning('Failed to sync collection after review', error, stack);
    }
  }

  Future<void> _confirmSelected(ReviewChoice choice) async {
    if (_loading || _submitting || _selected.isEmpty) return;
    final ids = _selected.toList();
    final approve = choice == ReviewChoice.approve;
    final ok = await _confirm(
      approveCount: approve ? ids.length : 0,
      rejectCount: approve ? 0 : ids.length,
    );
    if (ok != true || !mounted) return;
    await _send({choice: ids});
  }

  Future<void> _confirmChoices() async {
    if (_submitting || _queue.choices.isEmpty) return;
    final approved = _queued(ReviewChoice.approve);
    final rejected = _queued(ReviewChoice.reject);
    final ok = await _confirm(
      approveCount: approved.length,
      rejectCount: rejected.length,
    );
    if (ok != true || !mounted) return;
    await _send({
      ReviewChoice.approve: approved,
      ReviewChoice.reject: rejected,
    });
  }

  Future<bool?> _confirm({
    required int approveCount,
    required int rejectCount,
  }) {
    final l10n = context.strings;
    final hasRejections = rejectCount > 0;
    final message = hasRejections
        ? [
            if (widget.collection.isOwner(Configuration.instance.getUserID()!))
              l10n.reviewOwnerRejectionRecovery(count: rejectCount)
            else
              l10n.reviewAdminRejectionRecovery(count: rejectCount),
            if (approveCount > 0)
              l10n.reviewApprovedPhotosPublishNotice(count: approveCount),
          ].join('\n\n')
        : l10n.reviewApprovalVisibility(
            count: approveCount,
            albumName: widget.collection.displayName,
          );
    return showBottomSheetComponent<bool>(
      context: context,
      builder: (sheetContext) => BottomSheetComponent(
        title: hasRejections
            ? l10n.rejectPhotos(count: rejectCount)
            : l10n.approvePhotosQuestion(count: approveCount),
        illustration: hasRejections
            ? Image.asset('assets/warning-red.png')
            : null,
        closeTooltip: l10n.close,
        content: Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyles.body.copyWith(
            color: sheetContext.componentColors.textLight,
          ),
        ),
        actions: [
          ButtonComponent(
            label: hasRejections
                ? approveCount > 0
                      ? l10n.confirm
                      : l10n.reject
                : l10n.approvePhotos(count: approveCount),
            variant: hasRejections
                ? ButtonComponentVariant.critical
                : ButtonComponentVariant.primary,
            onTap: () => Navigator.of(sheetContext).pop(true),
          ),
        ],
      ),
    );
  }

  List<EnteFile> get _undecided {
    final undecided = _files
        .where(
          (upload) => !_queue.choices.containsKey(upload.file.uploadedFileID),
        )
        .map((upload) => upload.file)
        .toList();
    final start = undecided.indexWhere(
      (file) => file.uploadedFileID == _cardStartID,
    );
    if (start > 0) undecided.insert(0, undecided.removeAt(start));
    return undecided;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return PopScope(
      canPop:
          !_submitting &&
          _queue.choices.isEmpty &&
          (_view == _View.done || _view == _View.grid),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_view == _View.choices) {
          _backFromChoices();
        } else {
          _backFromCards();
        }
      },
      child: Scaffold(
        backgroundColor: colors.backgroundBase,
        body: switch (_view) {
          _View.grid => _buildGridView(context),
          _View.cards => _buildSwipeView(context),
          _View.choices => _buildChoicesView(context),
          _View.done => _buildDoneView(context),
        },
      ),
    );
  }

  List<List<PendingUpload>> get _sessions {
    final result = <List<PendingUpload>>[];
    for (final upload in _files) {
      if (result.isEmpty ||
          result.last.last.createdAt - upload.createdAt >
              const Duration(minutes: 30).inMicroseconds) {
        result.add([upload]);
      } else {
        result.last.add(upload);
      }
    }
    return result;
  }

  Widget _buildGridView(BuildContext context) {
    final colors = context.componentColors;
    final l10n = context.strings;
    final selectionMode = _selected.isNotEmpty;
    final allSelected = _selected.length == _files.length;
    final locale = Localizations.localeOf(context).toString();
    return Stack(
      children: [
        AppBarComponent(
          title: l10n.reviewUploads,
          subtitle: _hasLoaded
              ? '${widget.collection.displayName} · ${l10n.photosCount(count: _files.length)}'
              : widget.collection.displayName,
          actions: [
            IconButtonComponent(
              variant: IconButtonComponentVariant.primary,
              shouldSurfaceExecutionStates: false,
              tooltip: l10n.refreshUploads,
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedRefresh),
              onTap: _loading ? null : _refresh,
            ),
          ],
          slivers: [
            if (_files.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _loading
                    ? const Center(child: LoadingComponent())
                    : _error != null
                    ? _buildMessage(
                        context,
                        message: _error!,
                        button: l10n.retry,
                        onTap: _refresh,
                      )
                    : _buildMessage(
                        context,
                        title: l10n.noPhotosToReview,
                        message: l10n.newUploadsAppearHere,
                        button: l10n.backToAlbum,
                        onTap: () => Navigator.of(context).pop(),
                      ),
              )
            else ...[
              if (_error != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(Spacing.lg),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _error!,
                            style: TextStyles.body.copyWith(
                              color: colors.textLight,
                            ),
                          ),
                        ),
                        const SizedBox(width: Spacing.sm),
                        ButtonComponent(
                          label: l10n.retry,
                          size: ButtonComponentSize.small,
                          variant: ButtonComponentVariant.secondary,
                          shouldSurfaceExecutionStates: false,
                          onTap: _refresh,
                        ),
                      ],
                    ),
                  ),
                ),
              for (final session in _sessions) ...[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
                  sliver: SliverToBoxAdapter(
                    child: _SessionHeader(
                      label: DateFormat.MMMd(locale).add_jm().format(
                        DateTime.fromMicrosecondsSinceEpoch(
                          session.first.createdAt,
                        ),
                      ),
                      selected: _selected.containsAll(
                        session.map((upload) => upload.file.uploadedFileID!),
                      ),
                      onTap: () => setState(() {
                        final ids = session.map(
                          (upload) => upload.file.uploadedFileID!,
                        );
                        if (_selected.containsAll(ids)) {
                          _selected.removeAll(ids);
                        } else {
                          _selected.addAll(ids);
                        }
                      }),
                    ),
                  ),
                ),
                SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 2,
                    crossAxisSpacing: 2,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final file = session[index].file;
                    final id = file.uploadedFileID!;
                    return _UploadTile(
                      file: file,
                      selected: _selected.contains(id),
                      onLongPress: () => setState(() => _selected.add(id)),
                      onTap: selectionMode
                          ? () => setState(() {
                              if (!_selected.add(id)) _selected.remove(id);
                            })
                          : () => _openSwipeView(id),
                    );
                  }, childCount: session.length),
                ),
              ],
            ],
            SliverToBoxAdapter(
              child: SizedBox(
                height: selectionMode
                    ? 200
                    : MediaQuery.paddingOf(context).bottom,
              ),
            ),
          ],
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: AnimatedSlide(
            offset: selectionMode ? Offset.zero : const Offset(0, 1),
            duration: Motion.slow,
            curve: Curves.easeOutCubic,
            child: IgnorePointer(
              ignoring: !selectionMode,
              child: SelectionActionSheet(
                actions: [
                  SelectionSheetAction(
                    labelText: l10n.reject,
                    iconWidget: HugeIcon(
                      icon: HugeIcons.strokeRoundedDelete01,
                      size: 22,
                      color: colors.warning,
                    ),
                    onTap: () =>
                        unawaited(_confirmSelected(ReviewChoice.reject)),
                  ),
                  SelectionSheetAction(
                    labelText: l10n.approve,
                    iconWidget: HugeIcon(
                      icon: HugeIcons.strokeRoundedCheckmarkCircle02,
                      size: 22,
                      color: colors.primary,
                    ),
                    onTap: () =>
                        unawaited(_confirmSelected(ReviewChoice.approve)),
                  ),
                ],
                selectionControls: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: SelectionControlChip(
                          label: l10n.selectAllShort,
                          semanticLabel: l10n.selectAll,
                          isSelected: allSelected,
                          icon: SelectAllStatusIcon(
                            isSelected: allSelected,
                            size: IconSizes.small,
                            unselectedColor: colors.textLighter,
                          ),
                          onTap: () => setState(() {
                            if (allSelected) {
                              _selected.clear();
                            } else {
                              _selected.addAll(
                                _files.map(
                                  (upload) => upload.file.uploadedFileID!,
                                ),
                              );
                            }
                          }),
                        ),
                      ),
                      const SizedBox(width: Spacing.sm),
                      Flexible(
                        child: SelectionControlChip(
                          label: _selected.length.toString(),
                          semanticLabel:
                              '${l10n.cancel}, ${l10n.selectedPhotos(count: _selected.length)}',
                          icon: const HugeIcon(
                            icon: HugeIcons.strokeRoundedCancel01,
                          ),
                          onTap: () => setState(_selected.clear),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSwipeView(BuildContext context) {
    final colors = context.componentColors;
    final l10n = context.strings;
    final undecided = _undecided;
    final padding = MediaQuery.paddingOf(context);
    final rejectedCount = _queue.rejectCount;
    final actions = [
      _RoundActionButton(
        size: _actionButtonSize,
        background: colors.warning,
        tooltip: l10n.reject,
        enabled: !_submitting && undecided.isNotEmpty,
        icon: HugeIcon(
          icon: HugeIcons.strokeRoundedDelete01,
          size: 28,
          strokeWidth: 2,
          color: colors.specialWhite,
        ),
        onTap: () => unawaited(_stack.swipe(ReviewSwipeDirection.left)),
      ),
      _RoundActionButton(
        size: _undoButtonSize,
        background: colors.fillLight,
        tooltip: l10n.undo,
        enabled: !_submitting && _queue.choices.isNotEmpty,
        icon: HugeIcon(
          icon: HugeIcons.strokeRoundedUndo03,
          size: 20,
          color: colors.textBase,
        ),
        onTap: _undo,
      ),
      _RoundActionButton(
        size: _actionButtonSize,
        background: colors.primary,
        tooltip: l10n.approve,
        enabled: !_submitting && undecided.isNotEmpty,
        icon: HugeIcon(
          icon: HugeIcons.strokeRoundedTick02,
          size: 28,
          strokeWidth: 2,
          color: colors.specialWhite,
        ),
        onTap: () => unawaited(_stack.swipe(ReviewSwipeDirection.right)),
      ),
    ];
    return AppBarComponent(
      title: l10n.reviewUploads,
      physics: const NeverScrollableScrollPhysics(),
      onBack: _backFromCards,
      actions: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            IconButtonComponent(
              variant: IconButtonComponentVariant.primary,
              tooltip: l10n.reviewRejections,
              shouldSurfaceExecutionStates: false,
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedDelete01),
              onTap: rejectedCount == 0 || _submitting
                  ? null
                  : () {
                      if (_stack.isSwipingOut || _stack.isDragging) return;
                      setState(() => _view = _View.choices);
                    },
            ),
            if (rejectedCount > 0)
              Positioned(
                top: -5,
                right: -5,
                child: _QueueBadge(count: rejectedCount),
              ),
          ],
        ),
      ],
      slivers: [
        SliverFillRemaining(
          child: Column(
            children: [
              const SizedBox(height: Spacing.sm),
              Expanded(
                child: undecided.isEmpty
                    ? !_submitting
                          ? _buildMessage(
                              context,
                              message: l10n.somethingWentWrongPleaseTryAgain,
                              button: l10n.retry,
                              onTap: () => unawaited(_approveQueued()),
                            )
                          : Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const LoadingComponent(),
                                const SizedBox(height: Spacing.lg),
                                Text(
                                  l10n.approvingPhotos(
                                    count: _queue.approveCount,
                                  ),
                                  style: TextStyles.body.copyWith(
                                    color: colors.textLight,
                                  ),
                                ),
                              ],
                            )
                    : ReviewSwipeStack(
                        files: undecided,
                        controller: _stack,
                        isFavorite: (_) => false,
                        onCardTap: (_) {},
                        onSwiped: (file, direction) async => _choose(
                          file.uploadedFileID!,
                          direction == ReviewSwipeDirection.right
                              ? ReviewChoice.approve
                              : ReviewChoice.reject,
                        ),
                      ),
              ),
              const SizedBox(height: Spacing.xl),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final action in actions) ...[
                    if (action != actions.first)
                      const SizedBox(width: _actionButtonSpacing),
                    action,
                  ],
                ],
              ),
              SizedBox(height: padding.bottom + _bottomActionInset),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildChoicesView(BuildContext context) {
    final colors = context.componentColors;
    final l10n = context.strings;
    final rejected = _files
        .map((upload) => upload.file)
        .where(
          (file) => _queue.choices[file.uploadedFileID] == ReviewChoice.reject,
        )
        .toList();
    return Column(
      children: [
        Expanded(
          child: AppBarComponent(
            title: l10n.reviewRejections,
            subtitle: l10n.photosCount(count: rejected.length),
            onBack: _backFromChoices,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  Spacing.xl,
                  0,
                  Spacing.xl,
                  Spacing.xl,
                ),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: Spacing.sm,
                    crossAxisSpacing: Spacing.lg,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final file = rejected[index];
                    final id = file.uploadedFileID!;
                    return _QueuedTile(
                      file: file,
                      onRemove: () {
                        if (_submitting) return;
                        _queue.remove([id]);
                        if (_queue.rejectCount == 0) {
                          _backFromChoices();
                        } else {
                          setState(() {});
                        }
                      },
                    );
                  }, childCount: rejected.length),
                ),
              ),
            ],
          ),
        ),
        ColoredBox(
          color: colors.backgroundBase,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Spacing.xl,
                Spacing.lg,
                Spacing.xl,
                Spacing.lg,
              ),
              child: ButtonComponent(
                label: l10n.confirm,
                shouldSurfaceExecutionStates: false,
                isDisabled: _submitting || rejected.isEmpty,
                onTap: _confirmChoices,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDoneView(BuildContext context) {
    final l10n = context.strings;
    final (approved, rejected) = _result;
    final owner = widget.collection.isOwner(
      Configuration.instance.getUserID()!,
    );
    final remaining = _files.isNotEmpty;
    return AppBarComponent(
      title: l10n.reviewUploads,
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _buildMessage(
            context,
            title: rejected == 0
                ? l10n.photosApproved
                : approved == 0
                ? l10n.photosRejected
                : l10n.photosReviewed,
            message: [
              l10n.reviewCompletedCounts(
                approveCount: approved,
                rejectCount: rejected,
              ),
              if (rejected > 0)
                owner
                    ? l10n.reviewOwnerTrashRecovery
                    : l10n.reviewAdminTrashRecovery,
            ].join('. '),
            button: remaining ? l10n.continueReview : l10n.backToAlbum,
            onTap: remaining
                ? () => setState(() {
                    _result = (0, 0);
                    _view = _View.grid;
                  })
                : () => Navigator.of(context).pop(),
          ),
        ),
      ],
    );
  }

  Widget _buildMessage(
    BuildContext context, {
    String? title,
    String? message,
    required String button,
    required VoidCallback onTap,
  }) {
    final colors = context.componentColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.xl),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          HugeIcon(
            icon: HugeIcons.strokeRoundedShield01,
            size: 40,
            color: colors.primary,
          ),
          const SizedBox(height: Spacing.lg),
          if (title != null)
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyles.h2.copyWith(color: colors.textBase),
            ),
          if (message != null) ...[
            const SizedBox(height: Spacing.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyles.body.copyWith(color: colors.textLight),
            ),
          ],
          const SizedBox(height: Spacing.xl),
          ButtonComponent(
            label: button,
            variant: ButtonComponentVariant.secondary,
            onTap: onTap,
          ),
        ],
      ),
    );
  }
}

class _SessionHeader extends StatelessWidget {
  const _SessionHeader({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyles.mini.copyWith(color: colors.textLight),
          ),
        ),
        Semantics(
          button: true,
          label: context.strings.selectAll,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: SizedBox.square(
              dimension: kMinInteractiveDimension,
              child: Center(
                child: SelectAllStatusIcon(
                  isSelected: selected,
                  size: IconSizes.small,
                  selectedFillColor: colors.primary,
                  unselectedColor: colors.textLighter,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _UploadTile extends StatelessWidget {
  const _UploadTile({
    required this.file,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final EnteFile file;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ThumbnailWidget(
            file,
            key: Key('review_uploads_${file.tag}'),
            shouldShowSyncStatus: false,
            shouldShowFavoriteIcon: false,
            placeholderColor: colors.fillDark,
          ),
          if (selected)
            Positioned(
              top: Spacing.sm,
              right: Spacing.sm,
              child: SelectAllStatusIcon(
                isSelected: true,
                size: IconSizes.small,
                selectedFillColor: colors.primary,
              ),
            ),
        ],
      ),
    );
  }
}

class _QueueBadge extends StatelessWidget {
  const _QueueBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return IgnorePointer(
      child: Container(
        constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: colors.warning,
          borderRadius: BorderRadius.circular(19),
        ),
        alignment: Alignment.center,
        child: Text(
          count.toString(),
          style: TextStyles.tiny.copyWith(
            fontWeight: FontWeight.w700,
            height: null,
            color: colors.specialWhite,
          ),
        ),
      ),
    );
  }
}

class _RoundActionButton extends StatefulWidget {
  const _RoundActionButton({
    required this.size,
    required this.background,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.enabled = true,
  });

  final double size;
  final Color background;
  final Widget icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool enabled;

  @override
  State<_RoundActionButton> createState() => _RoundActionButtonState();
}

class _RoundActionButtonState extends State<_RoundActionButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: widget.tooltip,
      child: Tooltip(
        message: widget.tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.enabled
              ? (_) => setState(() => _pressed = true)
              : null,
          onTapUp: widget.enabled
              ? (_) => setState(() => _pressed = false)
              : null,
          onTapCancel: widget.enabled
              ? () => setState(() => _pressed = false)
              : null,
          onTap: widget.enabled ? widget.onTap : null,
          child: AnimatedScale(
            scale: _pressed ? 0.95 : 1,
            duration: Motion.quick,
            curve: Curves.easeOutCubic,
            child: AnimatedOpacity(
              opacity: widget.enabled ? 1 : 0.5,
              duration: Motion.quick,
              child: Container(
                width: widget.size,
                height: widget.size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: widget.background,
                  shape: BoxShape.circle,
                ),
                child: widget.icon,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QueuedTile extends StatelessWidget {
  const _QueuedTile({required this.file, required this.onRemove});

  final EnteFile file;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsets.only(top: Spacing.sm, right: Spacing.sm),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.button),
              child: ThumbnailWidget(
                file,
                key: Key('review_choice_${file.tag}'),
                shouldShowSyncStatus: false,
                placeholderColor: colors.fillDark,
              ),
            ),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: Semantics(
            button: true,
            label: context.strings.remove,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onRemove,
              child: SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: Align(
                  alignment: Alignment.topRight,
                  child: Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colors.warning,
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.specialWhite, width: 2),
                    ),
                    child: HugeIcon(
                      icon: HugeIcons.strokeRoundedCancel01,
                      size: 12,
                      strokeWidth: 3,
                      color: colors.specialWhite,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
