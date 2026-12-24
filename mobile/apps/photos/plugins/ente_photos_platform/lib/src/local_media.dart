import 'dart:io';

import 'package:flutter/services.dart';

enum LocalMediaMutationStatus { completed, cancelled }

class LocalMediaMutationResult {
  LocalMediaMutationResult({
    required this.status,
    required List<String> affectedIDs,
    required List<String> missingIDs,
  }) : affectedIDs = List.unmodifiable(affectedIDs),
       missingIDs = List.unmodifiable(missingIDs);

  const LocalMediaMutationResult._empty()
    : status = LocalMediaMutationStatus.completed,
      affectedIDs = const [],
      missingIDs = const [];

  factory LocalMediaMutationResult.fromMap(Map<dynamic, dynamic> map) {
    final status = _parseStatus(map['status']);
    final affectedIDs = _parseStringList(map['affectedIDs'], 'affectedIDs');
    final missingIDs = _parseStringList(map['missingIDs'], 'missingIDs');
    return LocalMediaMutationResult(
      status: status,
      affectedIDs: affectedIDs,
      missingIDs: missingIDs,
    );
  }

  final LocalMediaMutationStatus status;
  final List<String> affectedIDs;
  final List<String> missingIDs;

  bool get isCompleted => status == LocalMediaMutationStatus.completed;
  bool get isCancelled => status == LocalMediaMutationStatus.cancelled;
}

class LocalMediaClient {
  LocalMediaClient({MethodChannel? methodChannel, bool? isAndroidOverride})
    : _methodChannel = methodChannel ?? const MethodChannel(_methodChannelName),
      _isAndroidOverride = isAndroidOverride;

  static final instance = LocalMediaClient();
  static const _methodChannelName = 'io.ente.photos.platform/local_media';

  final MethodChannel _methodChannel;
  final bool? _isAndroidOverride;

  bool get _isAndroid => _isAndroidOverride ?? Platform.isAndroid;

  Future<bool?> assetExists(String localID) {
    return _methodChannel.invokeMethod<bool>('localMedia.assetExists', {
      'localID': localID,
    });
  }

  Future<String?> stageOriginFile({
    required String localID,
    required String targetPath,
  }) async {
    if (!_isAndroid || localID.isEmpty || targetPath.isEmpty) {
      return null;
    }
    return _methodChannel.invokeMethod<String>('localMedia.stageOriginFile', {
      'localID': localID,
      'targetPath': targetPath,
    });
  }

  Future<LocalMediaMutationResult> deleteAssets(List<String> localIDs) {
    return _mutate('localMedia.deleteAssets', localIDs);
  }

  Future<LocalMediaMutationResult> moveToTrash(List<String> localIDs) {
    return _mutate('localMedia.moveToTrash', localIDs);
  }

  Future<LocalMediaMutationResult> restoreFromTrash(List<String> localIDs) {
    return _mutate('localMedia.restoreFromTrash', localIDs);
  }

  Future<LocalMediaMutationResult> _mutate(
    String method,
    List<String> localIDs,
  ) async {
    if (!_isAndroid) {
      throw UnsupportedError(
        'Local media mutations are only supported on Android',
      );
    }
    if (localIDs.isEmpty) {
      return const LocalMediaMutationResult._empty();
    }
    try {
      final result = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        method,
        {'localIDs': localIDs},
      );
      if (result == null) {
        throw const FormatException('Local media mutation returned no result');
      }
      return LocalMediaMutationResult.fromMap(result);
    } on PlatformException catch (error) {
      if (error.code == 'local_media_unsupported') {
        throw UnsupportedError(
          'Local media mutations require Android 11 or newer',
        );
      }
      rethrow;
    }
  }
}

LocalMediaMutationStatus _parseStatus(Object? value) {
  if (value is! String) {
    throw const FormatException('status must be a string');
  }
  for (final candidate in LocalMediaMutationStatus.values) {
    if (candidate.name == value) {
      return candidate;
    }
  }
  throw FormatException('status has unsupported value: $value');
}

List<String> _parseStringList(Object? value, String name) {
  if (value is! List<dynamic>) {
    throw FormatException('$name must be a list');
  }
  final parsed = <String>[];
  for (final entry in value) {
    if (entry is! String) {
      throw FormatException('$name entries must be strings');
    }
    parsed.add(entry);
  }
  return parsed;
}
