import "package:dio/dio.dart" show ProgressCallback;
import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";

Future<String?> getPickerResultUri(
  EnteFile file, {
  ProgressCallback? onDownloadProgress,
}) async {
  if (!file.isSharedMediaToAppSandbox) {
    final mediaUri = await (await file.getAsset)?.getMediaUrl();
    if (mediaUri != null) return mediaUri;
  }
  return (await getFile(
    file,
    onDownloadProgress: onDownloadProgress,
  ))?.uri.toString();
}
