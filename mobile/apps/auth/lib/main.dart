import 'dart:async';
import 'dart:io';

import 'package:ente_account_settings/account_settings.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/app/startup.dart';
import 'package:ente_auth/app/view/app.dart';
import 'package:ente_auth/app/view/startup_error_app.dart';
import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/core/constants.dart';
import 'package:ente_auth/ente_theme_data.dart';
import 'package:ente_auth/locale.dart';
import 'package:ente_auth/services/auth_theme_preferences.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/autofill_service.dart';
import 'package:ente_auth/services/local_backup_service.dart';
import 'package:ente_auth/services/notification_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/services/update_service.dart';
import 'package:ente_auth/services/watch/service.dart';
import 'package:ente_auth/services/window_listener_service.dart';
import 'package:ente_auth/src/rust/frb_generated.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/accounts.dart'
    as accounts;
import 'package:ente_auth/store/authenticator_db.dart';
import 'package:ente_auth/store/code_display_store.dart';
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/ui/home_page.dart';
import 'package:ente_auth/ui/settings/app_icon_selection_screen.dart';
import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:ente_auth/utils/debug_build_flags.dart';
import 'package:ente_auth/utils/directory_utils.dart' as auth_dir_utils;
import 'package:ente_auth/utils/gallery_import_util.dart';
import 'package:ente_auth/utils/window_protocol_handler.dart';
import 'package:ente_components/ente_components.dart' as components;
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_crypto_dart_adapter/ente_crypto_dart_adapter.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:ente_lock_screen/ui/lock_screen.dart';
import 'package:ente_logging/logging.dart';
import 'package:ente_network/network.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/theme/theme_config.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

final _logger = Logger("main");

Future<void> initSystemTray() async {
  if (PlatformDetector.isMobile()) return;
  final String path = Platform.isWindows
      ? 'assets/icons/auth-icon.ico'
      : Platform.isMacOS
      ? 'assets/icons/auth-icon-monochrome-padded.png'
      : _linuxTrayIconPath();
  await trayManager.setIcon(path, isTemplate: true);
  if (Platform.isWindows) {
    await trayManager.setToolTip("Ente Auth");
  }
  Menu menu = Menu(
    items: [
      MenuItem(key: 'hide_window', label: 'Hide Window'),
      MenuItem(key: 'show_window', label: 'Show Window'),
      MenuItem.separator(),
      MenuItem(key: 'exit_app', label: 'Exit App'),
    ],
  );
  await trayManager.setContextMenu(menu);
}

String _linuxTrayIconPath() {
  if (Platform.environment.containsKey('FLATPAK_ID') ||
      Platform.environment.containsKey('SNAP')) {
    return 'io.ente.auth';
  }
  return 'assets/icons/auth-icon-monochrome.png';
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerCryptoApi(const EnteCryptoDartAdapter());

  if (PlatformDetector.isDesktop()) {
    await windowManager.ensureInitialized();
    await WindowListenerService.instance.init();
    await windowManager.setPreventClose(true);
    if (WindowListenerService.instance.isMenubarMode()) {
      const popoverSize = Size(
        WindowListenerService.menubarPopoverWidth,
        WindowListenerService.menubarPopoverHeight,
      );
      const windowOptions = WindowOptions(
        size: popoverSize,
        skipTaskbar: true,
        titleBarStyle: TitleBarStyle.hidden,
        windowButtonVisibility: false,
      );
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        await auth_dir_utils.DirectoryUtils.migrateNamingChanges();
        // Starts hidden: the tray icon toggle is the only way to show it.
        await windowManager.setResizable(false);
        await windowManager.setMinimumSize(popoverSize);
        await windowManager.setMaximumSize(popoverSize);
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setVisibleOnAllWorkspaces(
          true,
          visibleOnFullScreen: true,
        );
        initSystemTray().ignore();
      });
    } else {
      WindowOptions windowOptions = WindowOptions(
        size: WindowListenerService.instance.getWindowSize(),
        maximumSize: const Size(8192, 8192),
      );
      bool isMaximized = WindowListenerService.instance.getIsMaximized();
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        await auth_dir_utils.DirectoryUtils.migrateNamingChanges();
        isMaximized = await WindowListenerService.instance
            .restoreWindowPlacement(isMaximized);
        await windowManager.show();
        if (isMaximized) {
          await windowManager.maximize();
        }
        await windowManager.focus();
        await WindowListenerService.instance.finishWindowRestore();
        initSystemTray().ignore();
      });
    }
  }

  await _runInForeground();
  if (Platform.isAndroid) {
    FlutterDisplayMode.setHighRefreshRate().ignore();
  }
}

Future<void> _runInForeground() async {
  AppThemeConfig.initialize(EnteApp.auth);
  components.ComponentTheme.configure(app: components.ComponentApp.auth);
  final savedThemeMode = await AuthThemePreferences.getThemeMode();
  final configuration = Configuration.instance;
  return await _runWithLogs(() async {
    _logger.info("Starting app in foreground");
    final logFile = SuperLogging.logFile;
    await runAuthStartup(
      initializer: StartupInitializer(_initSteps()),
      runAppFn: runApp,
      buildApp: () async {
        final Locale? locale = await getLocale(noFallback: true);
        unawaited(UpdateService.instance.showUpdateNotification());
        return AppLock(
          builder: (args) =>
              App(locale: locale, savedThemeMode: savedThemeMode),
          debugShowCheckedModeBanner: false,
          lockScreen: LockScreen(configuration),
          onLockStateChanged: (locked) {
            WatchService.appLockChanged(locked);
            AutoFillService.appLockChanged(locked);
          },
          locale: locale,
          lightTheme: lightThemeData,
          darkTheme: darkThemeData,
          savedThemeMode: savedThemeMode,
          localeListResolutionCallback: localResolutionCallBack,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: appSupportedLocales,
        );
      },
      buildErrorApp: (error, stackTrace, retryFailures, onRetry) async {
        final Locale? locale = await getLocale(noFallback: true);
        return StartupErrorApp(
          error: error,
          stackTrace: stackTrace,
          appVersion: SuperLogging.appVersion,
          logFilePath: logFile?.path,
          onOpenLogsFolder: PlatformDetector.isDesktop() && logFile != null
              ? () async {
                  await launchUrl(
                    Uri.directory(logFile.parent.path),
                    mode: LaunchMode.externalApplication,
                  );
                }
              : null,
          retryFailures: retryFailures,
          locale: locale,
          savedThemeMode: savedThemeMode,
          onRetry: onRetry,
        );
      },
      onError: (e, s) => _logger.severe("Failed to init", e, s),
    );
  });
}

Future _runWithLogs(Function() function, {String prefix = ""}) async {
  String dir = "";
  try {
    dir = "${(await getApplicationSupportDirectory()).path}/logs";
  } catch (_) {}
  await SuperLogging.main(
    LogConfig(
      body: function,
      logDirPath: dir,
      maxLogFiles: 5,
      sentryDsn: sentryDSN,
      enableInDebugMode: true,
      prefix: prefix,
    ),
  );
}

void _registerWindowsProtocol() {
  const kWindowsScheme = 'enteauth';
  if (!kIsWeb && Platform.isWindows) {
    WindowsProtocolHandler().register(
      kWindowsScheme,
      executable: null,
      arguments: null,
    );
  }
}

List<Future<void> Function()> _initSteps() => [
  () async => _registerWindowsProtocol(),
  CryptoUtil.init,
  EnteAuthRust.init,
  () => PreferenceService.instance.init(),
  () => CodeStore.instance.init(),
  () => CodeDisplayStore.instance.init(),
  () => Configuration.instance.init([AuthenticatorDB.instance]),
  () => cleanupPickedImagesOnStartup(logger: _logger),
  () => Network.instance.init(Configuration.instance),
  () => UserService.instance.init(
    Configuration.instance,
    const HomePage(),
    createAccountsClient: accounts.createAccountsClient,
  ),
  () async {
    final groups = await AutoFillService.lockKeychainGroups();
    await LockScreenSettings.instance.init(
      Configuration.instance,
      hideAppContentDefault: true,
      keychainStorage: groups == null
          ? null
          : (
              shared: LockScreenSettings.lockStorage(groupId: groups.shared),
              unshared: LockScreenSettings.lockStorage(
                groupId: groups.unshared,
              ),
            ),
    );
    if (shouldAllowAuthScreenCapture) {
      await LockScreenSettings.instance.setHideAppContent(
        false,
        persist: false,
      );
    }
  },
  () async => AutoFillService.initialize(),
  () => AuthenticatorService.instance.init(),
  () => NotificationService.instance.init(),
  () => UpdateService.instance.init(),
  () => IconUtils.instance.init(),
  AppIconSupport.init,
  () => RemoteIconService.instance.init(),
  () async => AccountSettings.instance.init(host: Configuration.instance),
  () => LocalBackupService.instance.init(
    hasOptedForOfflineMode: Configuration.instance.hasOptedForOfflineMode(),
  ),
  WatchService.initialize,
];
