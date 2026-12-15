import "dart:convert";
import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:integration_test/integration_test.dart";
import "package:path/path.dart" as p;
import "package:photos/services/ffmpeg_service.dart";
import "package:photos/src/rust/api/share_api.dart" as share_api;
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/utils/share_prepare.dart";

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await EntePhotosRust.init();
  });

  testWidgets(
    "strips video and photo metadata end to end via FFmpeg and Rust",
    (tester) async {
      final tempDir = await Directory.systemTemp.createTemp(
        "share_without_metadata_e2e_",
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      // MP4 with GPS location, creation_time, and title tags.
      final inMp4 = p.join(tempDir.path, "in.mp4");
      final outMp4 = p.join(tempDir.path, "out.mp4");
      final createMp4 = await FfmpegService.instance.start([
        "-y",
        "-f",
        "lavfi",
        "-i",
        "testsrc=duration=1:size=320x240:rate=30",
        "-f",
        "lavfi",
        "-i",
        "sine=frequency=440:duration=1",
        "-c:v",
        "libx264",
        "-pix_fmt",
        "yuv420p",
        "-c:a",
        "aac",
        "-metadata",
        "location=+37.7749-122.4194/",
        "-metadata",
        "creation_time=2025-05-10T12:34:56Z",
        "-metadata",
        "title=Secret",
        inMp4,
      ]).completed;
      expect(createMp4.isSuccess, isTrue, reason: createMp4.output);

      final mp4InputViolations = await videoMetadataViolationsForFile(inMp4);
      expect(
        mp4InputViolations,
        containsAll([
          "format.tags.location",
          "format.tags.creation_time",
          "format.tags.title",
        ]),
      );
      expect(
        await share_api.detectVideoContainerExtension(
          inputPath: inMp4,
          title: "in.mp4",
        ),
        ".mp4",
      );

      final stripMp4 = await FfmpegService.instance
          .start(
            await videoStripFfmpegCommand(inputPath: inMp4, outputPath: outMp4),
          )
          .completed;
      expect(stripMp4.isSuccess, isTrue, reason: stripMp4.output);
      expect(await videoMetadataViolationsForFile(outMp4), isEmpty);

      // QuickTime MOV with rotation Display Matrix and QuickTime metadata tags.
      final baseMp4 = p.join(tempDir.path, "base.mp4");
      final inMov = p.join(tempDir.path, "in.mov");
      final outMov = p.join(tempDir.path, "out.mov");
      final createBase = await FfmpegService.instance.start([
        "-y",
        "-f",
        "lavfi",
        "-i",
        "testsrc=duration=1:size=320x240:rate=30",
        "-c:v",
        "libx264",
        "-pix_fmt",
        "yuv420p",
        baseMp4,
      ]).completed;
      expect(createBase.isSuccess, isTrue, reason: createBase.output);

      final createMov = await FfmpegService.instance.start([
        "-y",
        "-display_rotation:v:0",
        "90",
        "-i",
        baseMp4,
        "-c",
        "copy",
        "-metadata",
        "com.apple.quicktime.make=Apple",
        "-metadata",
        "com.apple.quicktime.location.ISO6709=+37.7749-122.4194/",
        "-movflags",
        "use_metadata_tags",
        inMov,
      ]).completed;
      expect(createMov.isSuccess, isTrue, reason: createMov.output);

      final movInputViolations = await videoMetadataViolationsForFile(inMov);
      expect(
        movInputViolations,
        containsAll([
          "format.tags.com.apple.quicktime.make",
          "format.tags.com.apple.quicktime.location.ISO6709",
        ]),
      );
      expect(
        await share_api.detectVideoContainerExtension(
          inputPath: inMov,
          title: "in.mov",
        ),
        ".mov",
      );

      final stripMov = await FfmpegService.instance
          .start(
            await videoStripFfmpegCommand(inputPath: inMov, outputPath: outMov),
          )
          .completed;
      expect(stripMov.isSuccess, isTrue, reason: stripMov.output);
      expect(await videoMetadataViolationsForFile(outMov), isEmpty);

      // JPEG with COM comment metadata stripped via Rust FRB.
      final rawJpg = p.join(tempDir.path, "raw.jpg");
      final createJpg = await FfmpegService.instance.start([
        "-y",
        "-f",
        "lavfi",
        "-i",
        "testsrc=duration=1:size=32x32:rate=1",
        "-vframes",
        "1",
        "-q:v",
        "2",
        rawJpg,
      ]).completed;
      expect(createJpg.isSuccess, isTrue, reason: createJpg.output);

      final rawBytes = await File(rawJpg).readAsBytes();
      final secret = utf8.encode("SecretCamera");
      final segLen = secret.length + 2;
      final comSegment = <int>[
        0xff,
        0xfe,
        (segLen >> 8) & 0xff,
        segLen & 0xff,
        ...secret,
      ];
      final inJpg = p.join(tempDir.path, "in.jpg");
      await File(inJpg).writeAsBytes([
        ...rawBytes.sublist(0, 2),
        ...comSegment,
        ...rawBytes.sublist(2),
      ]);

      final preparedJpg = await share_api.preparePhotoWithoutMetadata(
        inputPath: inJpg,
        outputDir: tempDir.path,
        stem: "Photo 1",
        jpegQuality: 92,
      );
      expect(preparedJpg, p.join(tempDir.path, "Photo 1.jpg"));
      final preparedBytes = await File(preparedJpg).readAsBytes();
      expect(preparedBytes, isNotEmpty);
      expect(
        utf8.decode(preparedBytes, allowMalformed: true),
        isNot(contains("SecretCamera")),
      );
    },
  );
}
