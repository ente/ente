import "dart:async";
import "dart:io";

import "package:ente_components/theme/motion.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:path_provider/path_provider.dart";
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
  static final _mediaLoad = Lock();
  Timer? _dwell;
  VideoPlayerController? _player;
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
      final video = await _mediaLoad.synchronized<File?>(() async {
        if (generation != _generation) return null;
        final file = widget.file;
        if (file.isMotionPhoto) {
          if (file.isRemoteOnlyFile
              ? !await isFileCached(file)
              : !Platform.isAndroid) {
            return null;
          }
          final image = await getFile(file);
          if (image == null || generation != _generation) return null;
          final path = await extractMotionVideoFile(
            filePath: image.path,
            destinationDirectory: (await getTemporaryDirectory()).path,
            fileName: "map_motion_photo.mp4",
          );
          return path == null ? null : File(path);
        }
        if (!file.isRemoteOnlyFile) {
          final asset = await file.getAsset;
          if (generation != _generation) return null;
          if (asset != null) {
            final local = await getFile(file, liveVideo: true);
            if (local != null || generation != _generation) return local;
          }
        }
        if (!file.isUploaded) return null;
        return getFileFromServer(file, liveVideo: true);
      });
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
      await player.setLooping(true);
      if (generation != _generation) return;
      player.addListener(_onPlayback);
      await player.play();
      if (generation == _generation) setState(() => _showVideo = true);
    } catch (error, stack) {
      if (generation != _generation) return;
      Logger(
        "MapLivePhotoPreview",
      ).fine("Motion preview unavailable", error, stack);
      _stop();
    }
  }

  void _onPlayback() {
    final value = _player?.value;
    if (value != null && value.hasError) {
      _stop();
      if (mounted) setState(() {});
    }
  }

  void _stop() {
    _generation++;
    _dwell?.cancel();
    final player = _player;
    _player = null;
    _showVideo = false;
    player?.removeListener(_onPlayback);
    if (player != null) unawaited(player.dispose());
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
