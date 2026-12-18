import "dart:async";
import "dart:io";

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/signed_in_event.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/notification_key_service.dart';
import 'package:photos/services/notification_service.dart';
import 'package:photos/services/sync/sync_service.dart';
import 'package:photos/utils/bg_task_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef BackgroundPushHandler = Future<void> Function(Object message);

class PushService {
  static const kFCMPushToken = "fcm_push_token";
  static const kLastFCMTokenUpdationTime = "fcm_push_token_updation_time";
  static const kFCMTokenUpdationIntervalInMicroSeconds = 30 * microSecondsInDay;
  static const kPushAction = "action";
  static const kSync = "sync";

  static final PushService instance = PushService._privateConstructor();
  static final _logger = Logger("PushService");

  late SharedPreferences _prefs;
  StreamSubscription<RemoteMessage>? _foregroundMessageSubscription;
  StreamSubscription<SignedInEvent>? _signedInSubscription;
  StreamSubscription<String>? _tokenRefreshSubscription;

  PushService._privateConstructor();

  Future<void> init({BackgroundPushHandler? onBackgroundPush}) async {
    _prefs = await SharedPreferences.getInstance();
    await Firebase.initializeApp();
    if (Platform.isAndroid) {
      FirebaseMessaging.onBackgroundMessage(handleAndroidBackgroundPush);
    } else if (onBackgroundPush != null) {
      FirebaseMessaging.onBackgroundMessage(onBackgroundPush);
    }
    if (_foregroundMessageSubscription != null) {
      await _foregroundMessageSubscription!.cancel();
    }
    _foregroundMessageSubscription = FirebaseMessaging.onMessage.listen((
      RemoteMessage message,
    ) {
      _logger.info("Got a message whilst in the foreground!");
      _handleForegroundPushMessage(message);
    });
    if (_signedInSubscription != null) {
      await _signedInSubscription!.cancel();
    }
    _signedInSubscription = Bus.instance.on<SignedInEvent>().listen((_) {
      unawaited(_configurePushToken());
    });
    await _tokenRefreshSubscription?.cancel();
    // ignore: deprecated_member_use
    _tokenRefreshSubscription = FirebaseMessaging.instance.onTokenRefresh
        .listen(
          (_) => unawaited(_configurePushToken()),
          onError: (Object error, StackTrace stack) {
            _logPushError("Could not refresh push token", error, stack);
          },
        );
    await _configurePushToken();
  }

  static bool get canRefreshPushRegistration =>
      Platform.isIOS &&
      flagService.flags.internalUser &&
      !localSettings.isInternalUserDisabled;

  Future<bool> refreshPushRegistration() async =>
      canRefreshPushRegistration && await _configurePushToken(force: true);

  Future<bool> _configurePushToken({bool force = false}) async {
    final sessionToken = Configuration.instance.getToken();
    if (sessionToken == null) return false;
    try {
      final String? apnsToken = Platform.isIOS
          ? await FirebaseMessaging.instance.getAPNSToken()
          : null;
      if (Platform.isIOS && apnsToken == null) {
        _logger.info("APNs token not yet available; waiting for token refresh");
        return false;
      }
      // ignore: deprecated_member_use
      final String? fcmToken = await FirebaseMessaging.instance.getToken();
      final shouldForceRefreshServerToken =
          DateTime.now().microsecondsSinceEpoch -
              (_prefs.getInt(kLastFCMTokenUpdationTime) ?? 0) >
          kFCMTokenUpdationIntervalInMicroSeconds;
      if (fcmToken != null &&
          (_prefs.getString(kFCMPushToken) != fcmToken ||
              shouldForceRefreshServerToken ||
              force)) {
        final notificationKey = await _prepareNotificationKey();
        if (force &&
            (notificationKey == null ||
                Configuration.instance.getToken() != sessionToken)) {
          return false;
        }
        _logger.info("Updating token on server");
        await pushGateway.registerToken(
          fcmToken: fcmToken,
          platform: Platform.operatingSystem,
          apnsToken: apnsToken,
          notificationKey: notificationKey,
        );
        if (Configuration.instance.getToken() != sessionToken) return false;
        await _prefs.setString(kFCMPushToken, fcmToken);
        await _prefs.setInt(
          kLastFCMTokenUpdationTime,
          DateTime.now().microsecondsSinceEpoch,
        );
        _logger.info("Push token updated on server");
        return true;
      } else {
        _logger.info("Skipping token update");
      }
    } catch (e, s) {
      _logPushError("Could not configure push token", e, s);
    }
    return false;
  }

  Future<String?> _prepareNotificationKey() async {
    try {
      return await NotificationKeyService.generateNotificationKey();
    } catch (e, s) {
      _logPushError("Could not prepare notification key", e, s);
    }
    return null;
  }

  void _logPushError(String message, Object error, StackTrace stack) {
    if (error is FirebaseException &&
        (error.message?.contains("MISSING_INSTANCEID_SERVICE") == true ||
            error.message?.contains("SERVICE_NOT_AVAILABLE") == true ||
            error.message?.contains("FCM Registration failed!") == true ||
            error.message?.contains("The request timed out") == true)) {
      _logger.warning("$message: $error");
    } else {
      _logger.warning(message, error, stack);
    }
  }

  Future<void> _handleForegroundPushMessage(RemoteMessage message) async {
    await NotificationService.instance.handlePushNotification(
      message.data,
      onSync: () => SyncService.instance.sync(),
    );
  }

  static bool shouldSync(Object message) {
    if (message is! RemoteMessage) {
      return false;
    }
    return message.data.containsKey(kPushAction) &&
        message.data[kPushAction] == kSync;
  }
}

@pragma('vm:entry-point')
Future<void> handleAndroidBackgroundPush(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp().timeout(const Duration(seconds: 10));
  NotificationService.instance.init(await SharedPreferences.getInstance());
  await NotificationService.instance.handlePushNotification(
    message.data,
    onSync: () => BgTaskUtils.scheduleAndroidBackgroundRefresh().timeout(
      const Duration(seconds: 10),
    ),
  );
}
