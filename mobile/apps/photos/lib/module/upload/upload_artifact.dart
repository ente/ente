import 'package:path/path.dart' as p;
import 'package:photos/core/constants.dart';

const uploadStagedOriginSuffix = '.origin.staged';

bool isUploadTempArtifactPath(String path) {
  final fileName = p.basename(path);
  return fileName.startsWith(uploadTempFilePrefix) &&
      fileName.endsWith('.encrypted');
}

bool isStagedOriginArtifactPath(String path, {required String tempDirectory}) {
  if (!p.isWithin(tempDirectory, path)) {
    return false;
  }
  final fileName = p.basename(path);
  return fileName.startsWith(uploadTempFilePrefix) &&
      fileName.endsWith(uploadStagedOriginSuffix);
}
