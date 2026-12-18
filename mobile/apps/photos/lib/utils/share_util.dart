import 'dart:async';
import "dart:io";
import "dart:typed_data";

import "package:ente_lock_screen/ui/app_lock.dart";
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart';
import "package:photo_manager/photo_manager.dart";
import 'package:photos/core/configuration.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/metadata/exif.dart';
import 'package:photos/module/metadata/filename.dart';
import 'package:photos/module/metadata/local_file.dart';
import "package:photos/settings/local_settings.dart";
import 'package:photos/utils/dialog_util.dart';
import "package:photos/utils/share_prepare.dart";
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:share_plus/share_plus.dart';
import "package:uuid/uuid.dart";

final _logger = Logger("ShareUtil");

Future<void> share(
  BuildContext context,
  List<EnteFile> files, {
  GlobalKey? shareButtonKey,
  Rect? shareOriginRect,
  ShareMode mode = ShareMode.original,
  Future<Uint8List?> Function(BuildContext)? preparePng,
}) async {
  if (mode == ShareMode.withoutMetadata) {
    await shareWithoutMetadata(
      context,
      files,
      shareOriginRect:
          shareOriginRect ?? shareButtonRect(context, shareButtonKey),
    );
    return;
  }

  final remoteOnlyFileCount = files
      .where((element) => element.isRemoteOnlyFile)
      .length;
  try {
    Uint8List? png;
    if (preparePng != null) {
      png = await preparePng(context);
      if (png == null || !context.mounted || !_canShareAttachment(context)) {
        return;
      }
    }
    // iOS origin files are faster to share but remain cached until restart;
    // the share API has no completion callback for cleanup.
    final prepared = await prepareOriginalFilesForShare(context, files);
    if (prepared.cancelled || !context.mounted) return;
    if (prepared.paths.isEmpty && (files.isNotEmpty || png == null)) {
      _logger.severe(
        "share aborted: unable to resolve any files "
        "(requested: ${files.length}, remoteOnly: $remoteOnlyFileCount)",
      );
      throw ArgumentError("No files resolved for system share");
    }
    final xFiles = prepared.paths.map((path) => XFile(path)).toList();
    if (png != null) {
      final path = join(
        Configuration.instance.getTempDirectory(),
        "${const Uuid().v4()}.png",
      );
      final file = await File(path).writeAsBytes(png);
      if (!context.mounted || !_canShareAttachment(context)) {
        file.delete().ignore();
        return;
      }
      xFiles.add(XFile(path, mimeType: "image/png"));
    }
    await SharePlus.instance.share(
      ShareParams(
        files: xFiles,
        sharePositionOrigin:
            shareOriginRect ?? shareButtonRect(context, shareButtonKey),
      ),
    );
  } catch (e, s) {
    _logger.severe(
      "failed to complete system share ${files.length} "
      "(remoteOnly: $remoteOnlyFileCount)",
      e,
      s,
    );
    if (!context.mounted) return;
    await showGenericErrorDialog(context: context, error: e);
  }
}

bool _canShareAttachment(BuildContext context) =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    (ModalRoute.isCurrentOf(context) ?? true) &&
    !(AppLock.of(context)?.isHidingContent ?? false);

Rect shareButtonRect(BuildContext context, GlobalKey? shareButtonKey) {
  Size size = MediaQuery.sizeOf(context);
  final RenderObject? renderObject = shareButtonKey?.currentContext
      ?.findRenderObject();
  RenderBox? renderBox;
  if (renderObject != null && renderObject is RenderBox) {
    renderBox = renderObject;
  }
  if (renderBox == null) {
    return Rect.fromLTWH(0, 0, size.width, size.height / 2);
  }
  size = renderBox.size;
  final Offset position = renderBox.localToGlobal(Offset.zero);
  return Rect.fromCenter(
    center: position + Offset(size.width / 2, size.height / 2),
    width: size.width,
    height: size.height,
  );
}

Future<ShareResult> shareText(
  String text, {
  BuildContext? context,
  GlobalKey? key,
}) async {
  try {
    final sharePosOrigin = _sharePosOrigin(context, key);
    return await SharePlus.instance.share(
      ShareParams(text: text, sharePositionOrigin: sharePosOrigin),
    );
  } catch (e, s) {
    _logger.severe("failed to share text", e, s);
    return ShareResult.unavailable;
  }
}

String formatMemoryShareText(String title, String shareUrl) =>
    '$title: $shareUrl';

String formatAlbumShareText(
  String albumName,
  String? albumDescription,
  String shareUrl,
) {
  final sharedDescription =
      albumDescription != null && albumDescription.characters.length > 100
      ? '${albumDescription.characters.take(100)}...'
      : albumDescription;
  return sharedDescription == null
      ? '$albumName: $shareUrl'
      : '$albumName - $sharedDescription: $shareUrl';
}

Future<ShareResult> shareLinkWithDescription(
  String url, {
  String? description,
  BuildContext? context,
  GlobalKey? key,
}) async {
  final text = description != null ? '$url\n$description' : url;
  return shareText(text, context: context, key: key);
}

Future<List<EnteFile>> convertIncomingSharedMediaToFile(
  List<SharedMediaFile> sharedMedia,
  int collectionID,
) async {
  final List<EnteFile> localFiles = [];
  for (var media in sharedMedia) {
    if (!(media.type == SharedMediaType.image ||
        media.type == SharedMediaType.video)) {
      _logger.warning(
        "ignore unsupported file type ${media.type.toString()} path: ${media.path}",
      );
      continue;
    }
    final enteFile = EnteFile();
    final fileExtension = extension(media.path);
    final safeExtension =
        RegExp(r'^\.[A-Za-z0-9]{1,15}$').stringMatch(fileExtension) ==
            fileExtension
        ? fileExtension
        : '';
    final sharedLocalId = const Uuid().v4() + safeExtension;
    enteFile.title = basename(media.path);
    var ioFile = File(media.path);
    try {
      ioFile = ioFile.renameSync(
        Configuration.instance.getSharedMediaDirectory() + "/" + sharedLocalId,
      );
    } catch (e) {
      if (e is FileSystemException) {
        // renameSync may not move files across filesystems.
        _logger.info("Creating new copy of file in path ${ioFile.path}");
        final newIoFile = ioFile.copySync(
          Configuration.instance.getSharedMediaDirectory() +
              "/" +
              sharedLocalId,
        );
        if (media.path.contains("io.ente.photos")) {
          _logger.info("delete original file in path ${ioFile.path}");
          ioFile.deleteSync();
        }
        ioFile = newIoFile;
      } else {
        rethrow;
      }
    }
    enteFile.localID = sharedMediaIdentifier + sharedLocalId;
    enteFile.collectionID = collectionID;
    enteFile.fileType = media.type == SharedMediaType.image
        ? FileType.image
        : FileType.video;
    if (enteFile.fileType == FileType.image) {
      final dateResult = await tryParseExifDateTime(ioFile, null);
      if (dateResult != null) {
        enteFile.creationTime = dateResult.time.microsecondsSinceEpoch;
      }
    } else if (enteFile.fileType == FileType.video) {
      enteFile.duration = (media.duration ?? 0) ~/ 1000;
    }
    if (enteFile.creationTime == null || enteFile.creationTime == 0) {
      final parsedDateTime = parseDateTimeFromFileName(
        basenameWithoutExtension(media.path),
      );
      if (parsedDateTime != null) {
        enteFile.creationTime = parsedDateTime.microsecondsSinceEpoch;
      } else {
        enteFile.creationTime = DateTime.now().microsecondsSinceEpoch;
      }
    }
    enteFile.modificationTime = enteFile.creationTime;
    enteFile.metadataVersion = -1;
    localFiles.add(enteFile);
  }
  return localFiles;
}

Future<List<EnteFile>> convertPicketAssets(
  List<AssetEntity> pickedAssets,
  int collectionID,
) async {
  final List<EnteFile> localFiles = [];
  for (var asset in pickedAssets) {
    final enteFile = fileFromAsset('', asset);
    enteFile.collectionID = collectionID;
    localFiles.add(enteFile);
  }
  return localFiles;
}

void shareSelected(
  BuildContext context,
  GlobalKey shareButtonKey,
  List<EnteFile> selectedFiles,
) {
  share(context, selectedFiles.toList(), shareButtonKey: shareButtonKey);
}

Future<void> shareAlbumLink(
  BuildContext context,
  String url,
  GlobalKey key, {
  required String albumName,
  String? albumDescription,
}) async {
  await shareText(
    formatAlbumShareText(albumName, albumDescription, url),
    context: context,
    key: key,
  );
}

// iPad share sheets require a source rectangle.
Rect _sharePosOrigin(BuildContext? context, GlobalKey? key) {
  late final Rect rect;
  if (context != null) {
    rect = shareButtonRect(context, key);
  } else {
    rect = const Offset(20.0, 20.0) & const Size(10, 10);
  }
  return rect;
}
