import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show min;

import 'package:ente_crypto/ente_crypto.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:photos/core/cache/video_cache_manager.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/network/network.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/download/decrypt.dart';
import 'package:photos/module/download/file_url.dart';
import 'package:photos/module/download/manager.dart';
import 'package:photos/module/download/progressive_video_server.dart';
import 'package:photos/services/collections_service.dart';
import 'package:photos/services/files_service.dart';
import 'package:photos/utils/file_key.dart';

/// Tracks which plaintext video chunks have been decrypted so the timeline
/// can render how much video ahead of the current playhead is loaded.
class ProgressiveVideoBufferTracker extends ChangeNotifier {
  ProgressiveVideoBufferTracker({this.chunkSizeBytes = encryptionChunkSize});

  final int chunkSizeBytes;
  List<bool>? _loadedChunks;
  int _totalPlainBytes = 0;
  bool _isComplete = false;

  /// Marks [chunkIndex] of [totalChunks] as decrypted and ready to serve.
  void markChunkLoaded({
    required int chunkIndex,
    required int totalChunks,
    required int encryptedSize,
  }) {
    if (_isComplete ||
        totalChunks <= 0 ||
        chunkIndex < 0 ||
        chunkIndex >= totalChunks) {
      return;
    }
    final totalPlainBytes =
        encryptedSize - totalChunks * SecretStreamChunkDecryptor.abytes;
    if (totalPlainBytes <= 0) {
      return;
    }
    var loaded = _loadedChunks;
    if (loaded == null || loaded.length != totalChunks) {
      loaded = List<bool>.filled(totalChunks, false);
      _loadedChunks = loaded;
    }
    _totalPlainBytes = totalPlainBytes;
    if (loaded[chunkIndex]) {
      return;
    }
    loaded[chunkIndex] = true;
    notifyListeners();
  }

  /// Marks the entire video as downloaded and available.
  void markComplete() {
    if (_isComplete) {
      return;
    }
    _isComplete = true;
    final loaded = _loadedChunks;
    if (loaded != null) {
      loaded.fillRange(0, loaded.length, true);
    }
    notifyListeners();
  }

  /// Returns the contiguous loaded fraction `[playFraction .. 1.0]` starting
  /// at [playFraction], or `null` if chunk state is not initialized yet.
  double? bufferedFractionFor(double playFraction) {
    final clampedPlay = playFraction.clamp(0.0, 1.0);
    if (_isComplete) {
      return 1.0;
    }
    final loaded = _loadedChunks;
    if (loaded == null || loaded.isEmpty || _totalPlainBytes <= 0) {
      return null;
    }
    final plainByte = (clampedPlay * _totalPlainBytes).floor().clamp(
      0,
      _totalPlainBytes - 1,
    );
    final startChunk = (plainByte ~/ chunkSizeBytes).clamp(
      0,
      loaded.length - 1,
    );
    if (!loaded[startChunk]) {
      return clampedPlay;
    }
    var endChunk = startChunk;
    while (endChunk < loaded.length && loaded[endChunk]) {
      endChunk++;
    }
    if (endChunk >= loaded.length) {
      return 1.0;
    }
    final endPlainBytes = min(_totalPlainBytes, endChunk * chunkSizeBytes);
    return (endPlainBytes / _totalPlainBytes).clamp(clampedPlay, 1.0);
  }
}

class ProgressiveVideoStream {
  static final _logger = Logger('ProgressiveVideo');

  ProgressiveVideoStream(
    this.file, {
    required this.onProgress,
    this.allowTailMoov = false,
  }) {
    _source.future.ignore();
    _failure.future.ignore();
    _commands.future.ignore();
  }

  final EnteFile file;
  final void Function(int, int) onProgress;
  final bool allowTailMoov;
  final bufferTracker = ProgressiveVideoBufferTracker();
  final _source = Completer<String?>();
  final _failure = Completer<void>();
  final _commands = Completer<SendPort>();
  final _exited = Completer<void>();
  final _events = ReceivePort();
  Isolate? _worker;
  Directory? _directory;
  Future<void>? _opening, _closing, _caching;
  String? url;
  double? aspectRatio;
  int? durationMs;

  Future<void> get failure => _failure.future;

  Future<String?> open() async {
    _opening = _start();
    await _opening;
    return _source.future;
  }

  Future<({String url, Map<String, String> headers})> _resolveRemoteSource(
    int uploadedFileID,
  ) async {
    final tokenHeader = <String, String>{
      'X-Auth-Token': Configuration.instance.getToken() ?? '',
    };
    final signedUrl = await FileUrl.tryGetV3Url(
      NetworkClient.instance.enteDio,
      uploadedFileID,
      FileUrlType.directDownload,
      headers: tokenHeader,
    );
    if (signedUrl != null) {
      return (url: signedUrl, headers: const <String, String>{});
    }
    return (
      url: FileUrl.getLegacyUrl(uploadedFileID, FileUrlType.directDownload),
      headers: tokenHeader,
    );
  }

  Future<void> _start() async {
    final title = file.displayName.isNotEmpty
        ? file.displayName
        : (file.title ?? '');
    final extension = p.extension(title).toLowerCase();
    var size = file.fileSize;
    if ((size == null || size <= 0) && file.uploadedFileID != null) {
      try {
        size = await FilesService.instance.getFileSize(file.uploadedFileID!);
        file.fileSize = size;
      } catch (e) {
        _logger.info('Failed to fetch missing fileSize: $e');
      }
    }
    if (file.fileType != FileType.video ||
        !{'.mp4', '.mov', '.m4v'}.contains(extension) ||
        size == null ||
        size <= SecretStreamChunkDecryptor.abytes ||
        file.uploadedFileID == null ||
        file.collectionID == null ||
        file.fileDecryptionHeader == null ||
        CollectionsService.instance.isSharedPublicLink(file.collectionID!)) {
      _source.complete(null);
      return;
    }
    if (await VideoCacheManager.instance.getFileFromCache(file.downloadUrl) !=
        null) {
      if (!_source.isCompleted) {
        _source.complete(null);
      }
      return;
    }
    if (_closing != null) {
      return;
    }
    final ({String url, Map<String, String> headers}) remote;
    try {
      remote = await _resolveRemoteSource(file.uploadedFileID!);
    } catch (e) {
      _logger.info('Failed to resolve download URL: $e');
      if (!_source.isCompleted) {
        _source.complete(null);
      }
      return;
    }
    if (_closing != null) {
      return;
    }
    _directory = await Directory(
      Configuration.instance.getTempDirectory(),
    ).createTemp('video-');
    if (_closing != null) {
      return;
    }
    final output = '${_directory!.path}/original$extension';
    _events.listen((dynamic event) {
      switch (event) {
        case final SendPort port:
          _commands.complete(port);
        case (
          source: final String source,
          aspectRatio: final double? moovAspect,
          durationMs: final int? moovDurationMs,
        ):
          if (_closing == null && !_source.isCompleted) {
            url = source;
            aspectRatio = moovAspect;
            durationMs = moovDurationMs;
            _source.complete(source);
          }
        case (
          progress: final int count,
          chunkIndex: final int chunkIndex,
          totalChunks: final int totalChunks,
        ):
          if (_closing == null) {
            onProgress(count, size!);
            bufferTracker.markChunkLoaded(
              chunkIndex: chunkIndex,
              totalChunks: totalChunks,
              encryptedSize: size,
            );
          }
        case (refreshUrl: true):
          unawaited(_sendRefreshedUrl());
        case (complete: true):
          if (_closing == null) {
            onProgress(size!, size);
            bufferTracker.markComplete();
            _caching ??= _cacheCompletedVideo(output, extension);
          }
        case (unsupported: true):
          if (!_source.isCompleted) {
            _source.complete(null);
          }
        case (error: final String kind):
          _fail(StateError('Progressive video failed ($kind)'));
        case null:
          _exited.complete();
          if (!_commands.isCompleted) {
            _commands.completeError(StateError('Video worker did not start'));
          }
          if (_closing == null) {
            _fail(StateError('Video worker exited'));
          }
      }
    });
    _worker = await Isolate.spawn(runProgressiveVideoServer, (
      events: _events.sendPort,
      encryptedPath: getEncryptedFilePath(file),
      resumablePath: DownloadManager.encryptedFilePath(file.uploadedFileID!),
      resumableChunkSize: DownloadManager.downloadChunkSize,
      output: output,
      size: size,
      header: CryptoUtil.base642bin(file.fileDecryptionHeader!),
      key: getFileKey(file),
      remoteUrl: remote.url,
      remoteHeaders: remote.headers,
      allowTailMoov: allowTailMoov,
    ), onExit: _events.sendPort);
    await _commands.future;
  }

  Future<void> _sendRefreshedUrl() async {
    if (_closing != null || file.uploadedFileID == null) {
      return;
    }
    try {
      final remote = await _resolveRemoteSource(file.uploadedFileID!);
      if (_closing == null && _commands.isCompleted) {
        (await _commands.future).send((
          url: remote.url,
          headers: remote.headers,
        ));
      }
    } catch (e) {
      _logger.warning('Failed to refresh progressive URL: $e');
      if (_closing == null && _commands.isCompleted) {
        (await _commands.future).send((refreshFailed: true));
      }
    }
  }

  Future<void> _cacheCompletedVideo(String outputPath, String extension) async {
    try {
      final outFile = File(outputPath);
      if (!await outFile.exists()) {
        return;
      }
      if (await VideoCacheManager.instance.getFileFromCache(file.downloadUrl) !=
          null) {
        return;
      }
      final ext = extension.startsWith('.')
          ? extension.substring(1)
          : extension;
      await VideoCacheManager.instance.putFileStream(
        file.downloadUrl,
        outFile.openRead(),
        eTag: file.downloadUrl,
        maxAge: const Duration(days: 365),
        fileExtension: ext.isEmpty ? 'mp4' : ext,
      );
    } catch (e) {
      _logger.warning('Caching progressive video failed: $e');
    }
  }

  void playbackFailed() => _fail(StateError('Progressive player failed'));

  void _fail(Object error) {
    if (!_source.isCompleted) {
      _source.completeError(error);
    }
    if (!_failure.isCompleted) {
      _failure.completeError(error);
    }
  }

  Future<void> dispose() => _closing ??= _dispose();

  Future<void> _dispose() async {
    if (!_source.isCompleted) {
      _source.complete(null);
    }
    if (!_failure.isCompleted) {
      _failure.complete();
    }
    await _opening?.catchError((Object _) {});
    await _caching?.catchError((Object _) {});
    if (_worker != null) {
      if (_commands.isCompleted && !_exited.isCompleted) {
        (await _commands.future).send(null);
      }
      try {
        await _exited.future.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        _worker!.kill(priority: Isolate.immediate);
        await _exited.future;
      }
    }
    _events.close();
    try {
      await _directory?.delete(recursive: true);
    } on FileSystemException catch (error) {
      _logger.warning('Cleanup failed (${error.runtimeType})');
    }
  }
}
