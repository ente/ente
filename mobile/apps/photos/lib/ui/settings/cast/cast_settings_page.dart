import "dart:math";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/gateways/cast/cast_gateway.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/src/rust/api/cast_api.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/relative_time_formatter.dart";

Future<void> openCastSettingsPage(BuildContext context) async {
  late final List<CastSession> sessions;
  try {
    sessions = await const CastGateway().getAllCastSessions();
  } catch (error) {
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    await showGenericErrorDialog(context: context, error: error);
    return;
  }
  if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
  await routeToPage(context, _CastSettingsPage(initialSessions: sessions));
}

class _CastSettingsPage extends StatelessWidget {
  const _CastSettingsPage({required this.initialSessions});

  final List<CastSession> initialSessions;

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final textTheme = getEnteTextTheme(context);
    return SettingsPageScaffold(
      title: l10n.castSessions,
      children: [
        CastSessionsList(
          showTitle: false,
          initialSessions: initialSessions,
          fallback: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                height: max(0, MediaQuery.sizeOf(context).height * 0.5 - 200),
              ),
              Image.asset("assets/empty_casts.png"),
              const SizedBox(height: 16),
              Text(l10n.noSessionsFound, style: textTheme.h4Bold),
            ],
          ),
        ),
      ],
    );
  }
}

class CastSessionsList extends StatefulWidget {
  const CastSessionsList({
    required this.showTitle,
    required this.fallback,
    required this.initialSessions,
    this.gateway = const CastGateway(),
    super.key,
  });

  final bool showTitle;

  final Widget fallback;

  final List<CastSession> initialSessions;
  final CastGateway gateway;

  @override
  State<CastSessionsList> createState() => _CastSessionsListState();
}

class _CastSessionsListState extends State<CastSessionsList> {
  final _logger = Logger("CastSessionsList");
  late List<CastSession>? _sessions = widget.initialSessions;
  bool _refreshing = false;

  @override
  Widget build(BuildContext context) {
    if (_refreshing) return const Center(child: EnteLoadingWidget());
    final sessions = _sessions;
    final l10n = context.strings;
    final colors = context.componentColors;
    if (sessions == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 80),
        child: Center(
          child: Text(
            l10n.oopsSomethingWentWrong,
            style: TextStyles.body.copyWith(color: colors.textLight),
          ),
        ),
      );
    }
    if (sessions.isEmpty) return widget.fallback;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showTitle) ...[
          const SizedBox(height: Spacing.xxl),
          Text(
            l10n.activeSessions,
            style: TextStyles.h2.copyWith(color: colors.textBase),
          ),
          const SizedBox(height: Spacing.lg),
        ],
        for (final session in sessions) ...[
          _CastSessionItem(session: session, onRevokeSession: _revokeSession),
          const SizedBox(height: Spacing.sm),
        ],
      ],
    );
  }

  Future<void> _revokeSession(CastSession session) async {
    final l10n = context.strings;
    await showBottomSheetComponent<void>(
      context: context,
      builder: (sheetContext) => BottomSheetComponent(
        title: l10n.stopCastingTitle,
        message: l10n.stopCastingBody,
        illustration: Image.asset("assets/warning-grey.png"),
        actions: [
          ButtonComponent(
            label: l10n.stopCastingTitle,
            variant: ButtonComponentVariant.critical,
            onTap: () async {
              Navigator.of(sheetContext).pop();
              try {
                await autoCastService.stopServerSession(session.deviceId);
              } catch (e, s) {
                _logger.severe("Failed to revoke Cast session", e, s);
                if (!mounted) return;
                await showGenericErrorDialog(context: context, error: e);
                return;
              }
              if (mounted) await _refresh();
            },
          ),
        ],
      ),
    );
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    try {
      _sessions = await widget.gateway.getAllCastSessions();
    } catch (e, s) {
      _logger.severe("Failed to refresh Cast sessions", e, s);
      _sessions = null;
    }
    if (mounted) setState(() => _refreshing = false);
  }
}

class _CastSessionItem extends StatelessWidget {
  const _CastSessionItem({
    required this.session,
    required this.onRevokeSession,
  });

  final CastSession session;
  final Future<void> Function(CastSession session) onRevokeSession;

  @override
  Widget build(BuildContext context) {
    final collection = CollectionsService.instance.getCollectionByID(
      session.collectionId,
    );
    final title = collection?.displayName ?? session.collectionId.toString();
    return SettingsItem(
      title: "$title on ${session.deviceName ?? session.deviceIp}",
      subtitle: formatTimeAgo(
        DateTime.fromMicrosecondsSinceEpoch(session.lastUsedAt),
      ),
      icon: HugeIcons.strokeRoundedTvSmart,
      showChevron: false,
      showOnlyLoadingState: true,
      trailing: IconButtonComponent(
        tooltip: context.strings.stopCastingTitle,
        icon: const HugeIcon(
          icon: HugeIcons.strokeRoundedCancel01,
          size: IconSizes.small,
          strokeWidth: 1.6,
        ),
        onTap: () async {
          await onRevokeSession(session);
        },
        shouldSurfaceExecutionStates: false,
        shouldShowSuccessConfirmation: false,
      ),
    );
  }
}
