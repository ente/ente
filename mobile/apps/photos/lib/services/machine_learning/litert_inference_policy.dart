import "dart:io" show Platform;

import "package:photos/service_locator.dart" show flagService;

bool get useLiteRtInference =>
    Platform.isAndroid && flagService.liteRtInference;
