import "dart:async";
import "dart:io";

import "package:flutter/services.dart";
import "package:flutter/widgets.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart" show MaterialPageRoute;
import "package:photo_manager/photo_manager.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/account/email_entry_page.dart";
import "package:photos/ui/explore/explore_analysing.dart";
import "package:photos/ui/explore/explore_closing.dart";
import "package:photos/ui/explore/explore_common.dart";
import "package:photos/ui/explore/explore_data.dart";
import "package:photos/ui/explore/explore_doodles.dart";
import "package:photos/ui/explore/explore_memory.dart";
import "package:photos/ui/explore/explore_welcome.dart";
import "package:photos/ui/home/landing_page_widget.dart";
import "package:wakelock_plus/wakelock_plus.dart";

enum _Stage { welcome, access, analysing, memory, closing }

/// The Explore first-launch flow: welcome, photo access, analysing, the
/// memory made from the person's own photos, and the closing card. It only
/// goes forward.
class ExploreFlow extends StatefulWidget {
  const ExploreFlow({super.key});

  @override
  State<ExploreFlow> createState() => _ExploreFlowState();
}

class _ExploreFlowState extends State<ExploreFlow> with WidgetsBindingObserver {
  static final _logger = Logger("ExploreFlow");

  _Stage _stage = _Stage.welcome;
  final ExploreLibrary _library = ExploreLibrary();
  bool _asking = false;
  bool _askedBefore = false;
  int? _cacheBefore;

  /// How many times the memory has been watched again from the closing card.
  int _replays = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The memory holds a good many full-screen photos at once.
    final cache = PaintingBinding.instance.imageCache;
    _cacheBefore = cache.maximumSizeBytes;
    cache.maximumSizeBytes = 320 << 20;
  }

  /// The screen stays on while the flow plays by itself, so the memory is
  /// not missed behind a sleeping phone.
  void _keepAwake(bool on) {
    (on ? WakelockPlus.enable() : WakelockPlus.disable()).catchError((_) {});
  }

  void _go(_Stage stage) {
    _keepAwake(stage == _Stage.analysing || stage == _Stage.memory);
    // Nothing else is worked on while the memory and the closing card play.
    _library.hold(stage == _Stage.memory || stage == _Stage.closing);
    setState(() => _stage = stage);
  }

  /// Plays the same memory once more. The memory is made once, from what
  /// was found in the wait; watching again does not change it.
  void _watchAgain() {
    _replays++;
    _go(_Stage.memory);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keepAwake(false);
    _library.stop();
    final before = _cacheBefore;
    if (before != null) {
      PaintingBinding.instance.imageCache.maximumSizeBytes = before;
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the phone's settings, where access may have been given.
    if (state == AppLifecycleState.resumed &&
        _stage == _Stage.access &&
        _askedBefore &&
        !_asking) {
      unawaited(_enterIfAllowed());
    }
  }

  Future<void> _enterIfAllowed() async {
    try {
      final state = await permissionService.getPermissionState();
      if (_enough(state) && mounted && _stage == _Stage.access) {
        _begin(state);
      }
    } catch (e) {
      _logger.warning("Could not read the photo access state", e);
    }
  }

  /// On Android the app only reads the library with access to all photos,
  /// not to a chosen few.
  bool _enough(PermissionState state) => Platform.isAndroid
      ? state == PermissionState.authorized
      : state.hasAccess;

  Future<void> _grant() async {
    if (_asking) return;
    setState(() => _asking = true);
    try {
      final state = await permissionService.requestPhotoManagerPermissions();
      if (!mounted) return;
      if (_enough(state)) {
        _begin(state);
      } else if (_askedBefore) {
        await PhotoManager.openSetting();
      } else {
        _askedBefore = true;
        await permissionService.setHasAttemptedPermission();
      }
    } catch (e, s) {
      _logger.severe("Could not ask for photo access", e, s);
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  void _begin(PermissionState state) {
    unawaited(_library.start(state));
    // Have the crayon marks ready before the memory starts.
    for (final asset in kExploreDoodleAssets) {
      precacheImage(AssetImage(asset), context).ignore();
    }
    _go(_Stage.analysing);
  }

  void _signIn() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => LandingPageWidget(
          onStartWithoutAccount: () => Navigator.of(context).maybePop(),
        ),
      ),
    );
  }

  void _createAccount() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const EmailEntryPage()));
  }

  @override
  Widget build(BuildContext context) {
    final dark = _stage == _Stage.welcome || _stage == _Stage.memory;
    final Widget screen;
    switch (_stage) {
      case _Stage.welcome:
        screen = ExploreWelcome(
          key: const ValueKey("welcome"),
          onExplore: () => setState(() => _stage = _Stage.access),
          onSignIn: _signIn,
        );
      case _Stage.access:
        screen = ExploreAccess(
          key: const ValueKey("access"),
          onGrant: _grant,
          busy: _asking,
        );
      case _Stage.analysing:
        screen = ExploreAnalysing(
          key: const ValueKey("analysing"),
          pool: () => _library.pool,
          first: () {
            final data = _library.data;
            if (data == null || !_library.ready) return null;
            if (data.place.isEmpty && data.person.isEmpty) {
              // No photos on the phone at all: there is no memory to show.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _stage == _Stage.analysing) {
                  _go(_Stage.closing);
                }
              });
              return null;
            }
            return data.place.isNotEmpty ? data.place.first : data.person.first;
          },
          onDone: () => _go(_Stage.memory),
        );
      case _Stage.memory:
        screen = ExploreMemory(
          key: ValueKey("memory-$_replays"),
          data: _library.data!,
          onDone: () => _go(_Stage.closing),
        );
      case _Stage.closing:
        final data = _library.data!;
        final seen = <ExplorePhoto>{};
        final photos = [
          for (final p in [...data.person, ...data.place, ...data.pool])
            if (seen.add(p)) p,
        ];
        screen = ExploreClosing(
          key: const ValueKey("closing"),
          photos: photos.take(44).toList(),
          onCreateAccount: _createAccount,
          onWatchAgain: data.place.isEmpty && data.person.isEmpty
              ? null
              : _watchAgain,
        );
    }
    // The story only goes forward: the back button does nothing in the flow.
    return PopScope(
      canPop: false,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: const Color(0x00000000),
              systemNavigationBarColor: const Color(0x00000000),
              systemStatusBarContrastEnforced: false,
              systemNavigationBarContrastEnforced: false,
            ),
        child: ColoredBox(
          color: const Color(0xFFFFFFFF),
          child: AnimatedSwitcher(
            // Analysing hands its last picture straight to the memory, so
            // that change is a cut; the others cross-fade.
            duration: _stage == _Stage.memory && _replays == 0
                ? Duration.zero
                : const Duration(milliseconds: 320),
            child: screen,
          ),
        ),
      ),
    );
  }
}
