// Adapted from: https://github.com/deckerst/aves

import "package:photos/models/ffmpeg/ffprobe_keys.dart";

class FFProbeUtil {
  static const chaptersKey = 'chapters';
  static const formatKey = 'format';
  static const streamsKey = 'streams';

  static const Set<String> _allowedTopLevelKeys = {
    FFProbeKeys.bitrate,
    FFProbeKeys.compatibleBrands,
    FFProbeKeys.duration,
    FFProbeKeys.durationMicros,
    FFProbeKeys.majorBrand,
    FFProbeKeys.mediaFormat,
    FFProbeKeys.minorVersion,
    FFProbeKeys.startMicros,
    FFProbeKeys.startTime,
    'format_long_name',
    'nb_programs',
    'nb_stream_groups',
    'nb_streams',
    'probe_score',
    'programs',
    'stream_groups',
    streamsKey,
  };

  static const Set<String> _allowedStreamKeys = {
    FFProbeKeys.avgFrameRate,
    FFProbeKeys.bitrate,
    FFProbeKeys.bitsPerRawSample,
    FFProbeKeys.channelLayout,
    FFProbeKeys.chromaLocation,
    FFProbeKeys.codecLevel,
    FFProbeKeys.codecName,
    FFProbeKeys.codecPixelFormat,
    FFProbeKeys.codecProfileId,
    FFProbeKeys.codedHeight,
    FFProbeKeys.codedWidth,
    FFProbeKeys.colorPrimaries,
    FFProbeKeys.colorRange,
    FFProbeKeys.colorSpace,
    FFProbeKeys.colorTransfer,
    FFProbeKeys.dar,
    FFProbeKeys.disposition,
    FFProbeKeys.duration,
    FFProbeKeys.extraDataSize,
    FFProbeKeys.fieldOrder,
    FFProbeKeys.fpsDen,
    FFProbeKeys.fpsNum,
    FFProbeKeys.frameCount,
    FFProbeKeys.handlerName,
    FFProbeKeys.hasBFrames,
    FFProbeKeys.height,
    FFProbeKeys.index,
    FFProbeKeys.language,
    FFProbeKeys.nalLengthSize,
    FFProbeKeys.rFrameRate,
    FFProbeKeys.rotation,
    FFProbeKeys.sampleFormat,
    FFProbeKeys.sampleRate,
    FFProbeKeys.sar,
    FFProbeKeys.sideDataList,
    FFProbeKeys.startPts,
    FFProbeKeys.startTime,
    FFProbeKeys.streamType,
    FFProbeKeys.timeBase,
    FFProbeKeys.vendorId,
    FFProbeKeys.width,
    'bits_per_sample',
    'channels',
    'closed_captions',
    'codec_long_name',
    'codec_tag',
    'codec_tag_string',
    'codec_time_base',
    'duration_ts',
    'extradata',
    'film_grain',
    'id',
    'initial_padding',
    'is_avc',
    'max_bit_rate',
    'mime_codec_string',
    'nb_read_frames',
    'nb_read_packets',
    'refs',
    'trailing_padding',
    'view_ids_available',
    'view_pos_available',
  };

  static const Set<String> _allowedDefaultHandlerNames = {
    'VideoHandler',
    'SoundHandler',
  };

  static const Set<String> _allowedVendorIds = {'[0][0][0][0]', 'FFMP'};

  static bool isMetadataClean(Map<dynamic, dynamic> info) =>
      metadataViolations(info).isEmpty;

  // Returns descriptions naming only failing keys, never their values.
  static List<String> metadataViolations(Map<dynamic, dynamic> info) {
    if (info.isEmpty) {
      return const ['empty probe'];
    }
    final violations = <String>[];
    for (final entry in info.entries) {
      final key = entry.key;
      if (key is! String) {
        violations.add('non-string top-level key');
        continue;
      }
      if (!_allowedTopLevelKeys.contains(key)) {
        violations.add('top-level key: $key');
        continue;
      }
      if ((key == 'programs' || key == 'stream_groups') &&
          (entry.value is! List || (entry.value as List).isNotEmpty)) {
        violations.add('top-level key: $key');
      }
    }
    final streams = info[streamsKey];
    if (streams is! List || streams.isEmpty) {
      violations.add('missing streams');
      return violations;
    }
    var hasVideoStream = false;
    for (var i = 0; i < streams.length; i++) {
      final stream = streams[i];
      if (stream is! Map) {
        violations.add('stream[$i] invalid');
        continue;
      }
      final type = stream[FFProbeKeys.streamType];
      if (type == MediaStreamTypes.video) {
        hasVideoStream = true;
      } else if (type != MediaStreamTypes.audio) {
        violations.add('stream[$i] key: ${FFProbeKeys.streamType}');
      }
      final disposition = stream[FFProbeKeys.disposition]?.toString() ?? '';
      if (disposition.contains('attached_pic')) {
        violations.add('stream[$i] key: ${FFProbeKeys.disposition}');
      }
      for (final entry in stream.entries) {
        final key = entry.key;
        if (key is! String) {
          violations.add('stream[$i] non-string key');
          continue;
        }
        if (!_allowedStreamKeys.contains(key)) {
          violations.add('stream[$i] key: $key');
          continue;
        }
        if (key == FFProbeKeys.language) {
          final value = entry.value?.toString().trim().toLowerCase() ?? '';
          if (value.isNotEmpty && value != 'und') {
            violations.add('stream[$i] key: ${FFProbeKeys.language}');
          }
        } else if (key == FFProbeKeys.handlerName) {
          final value = entry.value?.toString().trim() ?? '';
          if (value.isNotEmpty &&
              !_allowedDefaultHandlerNames.contains(value)) {
            violations.add('stream[$i] key: ${FFProbeKeys.handlerName}');
          }
        } else if (key == FFProbeKeys.vendorId) {
          final raw = entry.value;
          final value = raw?.toString().trim() ?? '';
          if (raw != 0 &&
              value.isNotEmpty &&
              !_allowedVendorIds.contains(value)) {
            violations.add('stream[$i] key: ${FFProbeKeys.vendorId}');
          }
        } else if (key == FFProbeKeys.rotation) {
          final raw = entry.value;
          if (raw != null &&
              raw is! num &&
              num.tryParse(raw.toString().trim()) == null) {
            violations.add('stream[$i] key: ${FFProbeKeys.rotation}');
          }
        }
      }
    }
    if (!hasVideoStream) {
      violations.add('missing video stream');
    }
    return violations;
  }

  static Map getMetadata(Map props) {
    final chapters = props[chaptersKey];
    if (chapters is List) {
      if (chapters.isEmpty) {
        props.remove(chaptersKey);
      }
    }

    final format = props.remove(formatKey);
    if (format is Map) {
      format.remove(FFProbeKeys.filename);
      format.remove('size');
      _normalizeGroup(format);
      props.addAll(format);
    }

    final streams = props[streamsKey];
    if (streams is List) {
      for (var stream in streams) {
        if (stream is Map) {
          _normalizeGroup(stream);

          final fps = stream[FFProbeKeys.avgFrameRate];
          if (fps is String) {
            final parts = fps.split('/');
            if (parts.length == 2) {
              final num = int.tryParse(parts[0]);
              final den = int.tryParse(parts[1]);
              if (num != null && den != null) {
                if (den > 0) {
                  stream[FFProbeKeys.fpsNum] = num;
                  stream[FFProbeKeys.fpsDen] = den;
                }
                stream.remove(FFProbeKeys.avgFrameRate);
              }
            }
          }

          final disposition = stream[FFProbeKeys.disposition];
          if (disposition is Map) {
            disposition.removeWhere((key, value) => value == 0);
            stream[FFProbeKeys.disposition] = disposition.keys.join(', ');
          }

          final idValue = stream['id'];
          if (idValue is String) {
            final id = int.tryParse(idValue);
            if (id != null) {
              stream[FFProbeKeys.index] = id - 1;
              stream.remove('id');
            }
          }

          if (stream[FFProbeKeys.streamType] == 'data') {
            stream[FFProbeKeys.streamType] = MediaStreamTypes.metadata;
          }
        }
      }
    }
    return props;
  }

  static void _normalizeGroup(Map<dynamic, dynamic> stream) {
    void replaceKey(k1, k2) {
      final v = stream.remove(k1);
      if (v != null) {
        stream[k2] = v;
      }
    }

    replaceKey('bit_rate', FFProbeKeys.bitrate);
    replaceKey('codec_type', FFProbeKeys.streamType);
    replaceKey('format_name', FFProbeKeys.mediaFormat);
    replaceKey('level', FFProbeKeys.codecLevel);
    replaceKey('nb_frames', FFProbeKeys.frameCount);
    replaceKey('pix_fmt', FFProbeKeys.codecPixelFormat);
    replaceKey('profile', FFProbeKeys.codecProfileId);

    final tags = stream.remove('tags');
    if (tags is Map) {
      stream.addAll(tags);
    }

    for (var key in <String>{
      FFProbeKeys.bitrate,
      FFProbeKeys.codecProfileId,
      FFProbeKeys.colorPrimaries,
      FFProbeKeys.colorRange,
      FFProbeKeys.colorSpace,
      FFProbeKeys.colorTransfer,
      FFProbeKeys.frameCount,
      FFProbeKeys.rFrameRate,
      'bits_per_sample',
      'closed_captions',
      'codec_long_name',
      'film_grain',
      'has_b_frames',
      'start_pts',
      'start_time',
      'vendor_id',
    }) {
      final value = stream[key];
      switch (value) {
        case final num v:
          if (v == 0) {
            stream.remove(key);
          }
        case final String v:
          if (double.tryParse(v) == 0 ||
              v == '0/0' ||
              v == 'unknown' ||
              v == '[0][0][0][0]') {
            stream.remove(key);
          }
      }
    }
  }
}
