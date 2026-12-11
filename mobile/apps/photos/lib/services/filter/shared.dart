import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/services/filter/filter.dart";

class SkipSharedFileFilter extends Filter {
  final int userID;

  SkipSharedFileFilter(this.userID);

  @override
  bool filter(EnteFile file) {
    return file.uploaderName == null &&
        (file.ownerID == null || file.ownerID == userID);
  }
}
