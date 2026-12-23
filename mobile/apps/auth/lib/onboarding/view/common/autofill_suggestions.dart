import 'package:ente_auth/src/rust/api/autofill_api.dart' as autofill;
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:material_ui/material_ui.dart';

class AutoFillSuggestions extends StatelessWidget {
  const AutoFillSuggestions({
    required this.websites,
    required this.onChanged,
    super.key,
  });

  final List<String> websites;
  final ValueChanged<List<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    final title = pendingTranslation('Autofill suggestions');
    return MenuGroupComponent(
      items: [
        MenuComponent(
          title: title,
          subtitle: switch (websites.length) {
            0 => pendingTranslation('Add website'),
            1 => websites.first,
            _ => '${websites.first} +${websites.length - 1}',
          },
          leading: const Icon(Icons.language),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final updated = await showBottomSheetComponent<List<String>>(
              context: context,
              builder: (_) => _WebsiteSheet(title: title, websites: websites),
            );
            if (context.mounted && updated != null) onChanged(updated);
          },
        ),
      ],
    );
  }
}

class _WebsiteSheet extends StatefulWidget {
  const _WebsiteSheet({required this.title, required this.websites});

  final String title;
  final List<String> websites;

  @override
  State<_WebsiteSheet> createState() => _WebsiteSheetState();
}

class _WebsiteSheetState extends State<_WebsiteSheet> {
  late final _websites = widget.websites.toSet();
  final _input = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _add({bool done = false}) {
    if (_input.text.trim().isNotEmpty || !done) {
      final host = autofill.websiteHost(input: _input.text);
      if (host == null) {
        setState(() => _error = pendingTranslation('Enter a valid website'));
        return;
      }
      setState(() {
        _websites.add(host);
        _input.clear();
      });
    }
    if (done) Navigator.of(context).pop(_websites.toList());
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    const inputHeight = 52.0;
    final buttonStyle = IconButton.styleFrom(
      minimumSize: const Size(kMinInteractiveDimension, inputHeight),
      padding: const EdgeInsetsDirectional.only(start: Spacing.md),
    );
    return BottomSheetComponent(
      title: widget.title,
      closeTooltip: context.strings.close,
      isKeyboardAware: true,
      isScrollable: true,
      shrinkWrap: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            pendingTranslation('Suggest this code on these websites.'),
            style: TextStyles.body.copyWith(color: colors.textLight),
          ),
          const SizedBox(height: Spacing.lg),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextInputComponent(
                  controller: _input,
                  autofocus: widget.websites.isEmpty,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  hintText: 'example.com',
                  message: _error,
                  messageType: _error == null
                      ? TextInputComponentMessageType.helper
                      : TextInputComponentMessageType.alert,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  onSubmit: (_) => _add(),
                ),
              ),
              IconButton(
                style: buttonStyle,
                tooltip: context.strings.add,
                onPressed: _add,
                color: colors.primary,
                icon: const Icon(Icons.add_circle_outline),
              ),
            ],
          ),
          for (final host in _websites)
            Row(
              children: [
                Expanded(
                  child: Text(
                    host,
                    style: TextStyles.body.copyWith(color: colors.textBase),
                  ),
                ),
                IconButton(
                  style: buttonStyle,
                  tooltip: '${context.strings.remove} $host',
                  onPressed: () => setState(() => _websites.remove(host)),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ],
            ),
        ],
      ),
      actions: [
        ButtonComponent(
          label: context.strings.done,
          shouldShowSuccessState: false,
          onTap: () => _add(done: true),
        ),
      ],
    );
  }
}
