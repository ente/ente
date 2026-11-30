import "package:flutter_test/flutter_test.dart";
import "package:photos/models/ffmpeg/ffprobe_keys.dart";
import "package:photos/utils/ffprobe_util.dart";

Map<String, dynamic> _cleanRawProbe() => {
  "chapters": <dynamic>[],
  "format": {
    "filename": "/tmp/Video 1.mp4",
    "nb_streams": 2,
    "nb_programs": 0,
    "nb_stream_groups": 0,
    "format_name": "mov,mp4,m4a,3gp,3g2,mj2",
    "format_long_name": "QuickTime / MOV",
    "start_time": "0.000000",
    "duration": "4.200000",
    "size": "1048576",
    "bit_rate": "2000000",
    "probe_score": 100,
    "tags": {
      "major_brand": "isom",
      "minor_version": "512",
      "compatible_brands": "isomiso2avc1mp41",
    },
  },
  "streams": [
    {
      "index": 0,
      "codec_name": "h264",
      "codec_long_name": "H.264 / AVC",
      "profile": "High",
      "codec_type": "video",
      "codec_tag_string": "avc1",
      "codec_tag": "0x31637661",
      "mime_codec_string": "avc1.64001f",
      "width": 1280,
      "height": 720,
      "coded_width": 1280,
      "coded_height": 720,
      "pix_fmt": "yuv420p",
      "level": 31,
      "r_frame_rate": "30/1",
      "avg_frame_rate": "30/1",
      "time_base": "1/15360",
      "duration": "4.200000",
      "bit_rate": "1872000",
      "nb_frames": "126",
      "disposition": {"default": 1, "attached_pic": 0},
      "side_data_list": [
        {"side_data_type": "Display Matrix", "rotation": -90},
      ],
      "tags": {
        "language": "und",
        "handler_name": "VideoHandler",
        "vendor_id": "[0][0][0][0]",
      },
    },
    {
      "index": 1,
      "codec_name": "aac",
      "codec_type": "audio",
      "sample_fmt": "fltp",
      "sample_rate": "48000",
      "channels": 2,
      "channel_layout": "stereo",
      "r_frame_rate": "0/0",
      "avg_frame_rate": "0/0",
      "time_base": "1/48000",
      "duration": "4.200000",
      "bit_rate": "128000",
      "disposition": {"default": 1},
      "tags": {
        "language": "und",
        "handler_name": "SoundHandler",
        "vendor_id": "[0][0][0][0]",
      },
    },
  ],
};

void main() {
  test("isMetadataClean accepts clean remuxed video info", () {
    final normalized = FFProbeUtil.getMetadata(_cleanRawProbe());
    expect(FFProbeUtil.isMetadataClean(normalized), isTrue);
  });

  test("isMetadataClean rejects empty probe output", () {
    expect(FFProbeUtil.isMetadataClean(<dynamic, dynamic>{}), isFalse);
  });

  test(
    "isMetadataClean rejects leftover location, date, device, or encoder tags",
    () {
      for (final entry in <String, String>{
        FFProbeKeys.location: "+37.7749-122.4194/",
        FFProbeKeys.quickTimeLocation: "+37.7749-122.4194+010.000/",
        FFProbeKeys.creationTime: "2025-05-10T12:34:56.000000Z",
        FFProbeKeys.androidModel: "Pixel 9",
        FFProbeKeys.androidManufacturer: "Google",
        "com.apple.quicktime.make": "Apple",
        "com.apple.quicktime.model": "iPhone 16 Pro",
        FFProbeKeys.encoder: "Lavf60.16.100",
        FFProbeKeys.title: "Vacation",
      }.entries) {
        final raw = _cleanRawProbe();
        final tags =
            (raw["format"] as Map<String, dynamic>)["tags"]
                as Map<String, dynamic>;
        tags[entry.key] = entry.value;
        final normalized = FFProbeUtil.getMetadata(raw);
        expect(
          FFProbeUtil.isMetadataClean(normalized),
          isFalse,
          reason: "expected ${entry.key} to fail verification",
        );
      }
    },
  );

  test("isMetadataClean rejects leftover chapters", () {
    final raw = _cleanRawProbe();
    raw["chapters"] = [
      {"id": 0, "start": 0, "end": 1000},
    ];
    final normalized = FFProbeUtil.getMetadata(raw);
    expect(FFProbeUtil.isMetadataClean(normalized), isFalse);
  });

  test("isMetadataClean rejects data or metadata streams", () {
    final raw = _cleanRawProbe();
    (raw["streams"] as List<dynamic>).add({
      "index": 2,
      "codec_type": "data",
      "codec_tag_string": "mebx",
    });
    final normalized = FFProbeUtil.getMetadata(raw);
    expect(FFProbeUtil.isMetadataClean(normalized), isFalse);
  });

  test(
    "isMetadataClean rejects stream creation_time and custom handler_name",
    () {
      final rawWithStreamDate = _cleanRawProbe();
      (((rawWithStreamDate["streams"] as List<dynamic>)[0]
                  as Map<String, dynamic>)["tags"]
              as Map<String, dynamic>)[FFProbeKeys.creationTime] =
          "2025-05-10T12:34:56Z";
      expect(
        FFProbeUtil.isMetadataClean(FFProbeUtil.getMetadata(rawWithStreamDate)),
        isFalse,
      );

      final rawWithHandler = _cleanRawProbe();
      (((rawWithHandler["streams"] as List<dynamic>)[0]
                  as Map<String, dynamic>)["tags"]
              as Map<String, dynamic>)[FFProbeKeys.handlerName] =
          "Core Media Video";
      expect(
        FFProbeUtil.isMetadataClean(FFProbeUtil.getMetadata(rawWithHandler)),
        isFalse,
      );
    },
  );

  test("isMetadataClean rejects attached cover art streams", () {
    final raw = _cleanRawProbe();
    (((raw["streams"] as List<dynamic>)[0]
                as Map<String, dynamic>)["disposition"]
            as Map<String, dynamic>)["attached_pic"] =
        1;
    final normalized = FFProbeUtil.getMetadata(raw);
    expect(FFProbeUtil.isMetadataClean(normalized), isFalse);
  });

  test(
    "isMetadataClean allows default vendor_id and FFMP and rejects custom vendor_id",
    () {
      for (final allowedVendor in ["[0][0][0][0]", "FFMP"]) {
        final withAllowedVendor = FFProbeUtil.getMetadata(_cleanRawProbe());
        ((withAllowedVendor["streams"] as List<dynamic>)[0]
                as Map<dynamic, dynamic>)[FFProbeKeys.vendorId] =
            allowedVendor;
        expect(FFProbeUtil.isMetadataClean(withAllowedVendor), isTrue);
      }

      final withCustomVendor = FFProbeUtil.getMetadata(_cleanRawProbe());
      ((withCustomVendor["streams"] as List<dynamic>)[0]
              as Map<dynamic, dynamic>)[FFProbeKeys.vendorId] =
          "appl";
      expect(FFProbeUtil.isMetadataClean(withCustomVendor), isFalse);
      expect(FFProbeUtil.metadataViolations(withCustomVendor), [
        "stream[0] key: vendor_id",
      ]);
    },
  );

  test(
    "isMetadataClean accepts stream rotation and Display Matrix side data",
    () {
      final normalized = FFProbeUtil.getMetadata(_cleanRawProbe());
      ((normalized["streams"] as List<dynamic>)[0]
              as Map<dynamic, dynamic>)[FFProbeKeys.rotation] =
          -90;
      expect(FFProbeUtil.isMetadataClean(normalized), isTrue);
    },
  );

  test(
    "metadataViolations reports all failing key names without leaking values",
    () {
      final raw = _cleanRawProbe();
      final tags =
          (raw["format"] as Map<String, dynamic>)["tags"]
              as Map<String, dynamic>;
      tags[FFProbeKeys.location] = "+37.7749-122.4194/";
      (((raw["streams"] as List<dynamic>)[0] as Map<String, dynamic>)["tags"]
              as Map<String, dynamic>)[FFProbeKeys.creationTime] =
          "2025-05-10T12:34:56Z";
      (((raw["streams"] as List<dynamic>)[1] as Map<String, dynamic>)["tags"]
              as Map<String, dynamic>)[FFProbeKeys.handlerName] =
          "CustomAudio";
      final violations = FFProbeUtil.metadataViolations(
        FFProbeUtil.getMetadata(raw),
      );
      expect(violations, [
        "top-level key: location",
        "stream[0] key: creation_time",
        "stream[1] key: handler_name",
      ]);
      expect(violations.join(", "), isNot(contains("37.7749")));
      expect(violations.join(", "), isNot(contains("CustomAudio")));
    },
  );
}
