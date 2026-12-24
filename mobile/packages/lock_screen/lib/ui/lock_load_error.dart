import 'package:ente_strings/ente_strings.dart';
import 'package:material_ui/material_ui.dart';

class LockLoadError extends StatelessWidget {
  const LockLoadError({
    super.key,
    required this.enabled,
    required this.onRetry,
    this.onLogout,
  });

  final bool enabled;
  final VoidCallback onRetry;
  final void Function(BuildContext)? onLogout;

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(context.strings.areYouSureYouWantToLogout),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.strings.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.strings.logout),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) onLogout?.call(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(context.strings.somethingWentWrong),
          TextButton(
            onPressed: enabled ? onRetry : null,
            child: Text(context.strings.retry),
          ),
          if (onLogout != null)
            TextButton(
              onPressed: enabled ? () => _confirmLogout(context) : null,
              child: Text(context.strings.logout),
            ),
        ],
      ),
    ),
  );
}
