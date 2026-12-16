import "dart:async";
import "dart:io";

import "package:ente_components/theme/motion.dart";
import "package:flutter_cache_manager/flutter_cache_manager.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/cache/video_cache_manager.dart";
import "package:photos/core/configuration.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";
import "package:photos/src/rust/api/motion_photo_api.dart";
import "package:synchronized/synchronized.dart";
import "package:video_player/video_player.dart";

class MapLivePhotoPreview extends StatefulWidget {
  const MapLivePhotoPreview(this.file, {super.key});
  final EnteFile file;

  @override
  State<MapLivePhotoPreview> createState() => _MapLivePhotoPreviewState();
}

class _MapLivePhotoPreviewState extends State<MapLivePhotoPreview>
    with WidgetsBindingObserver {
  static final _logger = Logger("MapLivePhotoPreview");
  static final _motionLoad = Lock();
  static final _liveLoad = Lock();
  static int _clips = 0;
  Timer? _dwell;
  VideoPlayerController? _player;
  File? _clip;
  int _generation = 0;
  bool _showVideo = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) {
      final generation = _generation;
      _dwell = Timer(Motion.slow, () => _load(generation));
    }
  }

  Future<void> _load(int generation) async {
    try {
      final file = widget.file;
      final motion = !file.isLivePhoto && file.isMotionPhoto;
      File? video;
      if (motion || !file.isRemoteOnlyFile) {
        final lock = motion ? _motionLoad : _liveLoad;
        video = await lock.synchronized<File?>(() async {
          if (generation != _generation) return null;
          if (!motion) {
            final asset = await file.getAsset;
            if (asset == null || !asset.isLivePhoto) return null;
            try {
              final available = await asset.isLocallyAvailable(
                isOrigin: true,
                withSubtype: true,
              );
              if (!available || generation != _generation) return null;
              return await asset.originFileWithSubtype;
            } catch (error, stack) {
              _logger.fine("Local preview unavailable", error, stack);
              return null;
            }
          }
          File? image;
          if (Platform.isAndroid && !file.isRemoteOnlyFile) {
            image = await getFile(file);
          }
          if (file.isUploaded && (image == null || !await image.exists())) {
            image = (await DefaultCacheManager().getFileFromCache(
              file.downloadUrl,
            ))?.file;
          }
          if (image == null || generation != _generation) return null;
          final path = await extractMotionVideoFile(
            filePath: image.path,
            destinationDirectory: Configuration.instance.getTempDirectory(),
            fileName: "map_motion_photo_${_clips++}.mp4",
          );
          if (path == null) return null;
          final clip = File(path);
          if (generation != _generation) {
            await _release(null, clip);
            return null;
          }
          return _clip = clip;
        });
      }
      if (!motion &&
          generation == _generation &&
          file.isUploaded &&
          (video == null || !await video.exists())) {
        video = (await VideoCacheManager.instance.getFileFromCache(
          file.downloadUrl,
        ))?.file;
      }
      if (video == null || generation != _generation) return;
      final player = VideoPlayerController.file(
        video,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      _player = player;
      await player.initialize();
      if (generation != _generation) return;
      await player.setVolume(0);
      if (generation != _generation) return;
      await player.setLooping(!Platform.isIOS);
      if (generation != _generation) return;
      player.addListener(_onPlayback);
      await player.play();
      if (generation == _generation) setState(() => _showVideo = true);
    } catch (error, stack) {
      if (generation != _generation) return;
      _logger.fine("Motion preview unavailable", error, stack);
      _stop();
    }
  }

  void _onPlayback() {
    final value = _player?.value;
    if (value != null &&
        (value.hasError || (!value.isLooping && value.isCompleted))) {
      _stop();
      if (mounted) setState(() {});
    }
  }

  void _stop() {
    _generation++;
    _dwell?.cancel();
    final player = _player;
    final clip = _clip;
    _player = null;
    _clip = null;
    _showVideo = false;
    player?.removeListener(_onPlayback);
    unawaited(_release(player, clip));
  }

  static Future<void> _release(
    VideoPlayerController? player,
    File? clip,
  ) async {
    try {
      try {
        await player?.dispose();
      } finally {
        await clip?.delete();
      }
    } catch (error, stack) {
      _logger.fine("Could not release motion preview", error, stack);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _stop();
    setState(() {});
    if (state == AppLifecycleState.resumed) _schedule();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (!_showVideo || player == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: player.value.size.width,
          height: player.value.size.height,
          child: VideoPlayer(player),
        ),
      ),
    );
  }
}
