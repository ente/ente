import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

class SortCodeMenuWidget extends StatelessWidget {
  const SortCodeMenuWidget({
    super.key,
    required this.currentKey,
    required this.onSelected,
    this.onEditTags,
    this.inToolbar = false,
  });

  final CodeSortKey currentKey;
  final void Function(CodeSortKey) onSelected;
  final VoidCallback? onEditTags;
  final bool inToolbar;

  static final List<CodeSortKey> _menuOrder = [
    ...CodeSortKey.values.where((key) => key != CodeSortKey.manual),
    CodeSortKey.manual,
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    return Semantics(
      label: l10n.editOrder,
      identifier: 'auth_sort_codes',
      child: IconButton(
        style: IconButton.styleFrom(
          backgroundColor:
              inToolbar || Theme.of(context).brightness == Brightness.dark
              ? context.componentColors.fillLight
              : context.componentColors.backgroundBase,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.md),
          ),
        ),
        tooltip: l10n.editOrder,
        icon: SvgPicture.asset(
          'assets/svg/filter-icon.svg',
          width: IconSizes.medium,
          height: IconSizes.medium,
          colorFilter: ColorFilter.mode(
            context.componentColors.textBase,
            BlendMode.srcIn,
          ),
        ),
        onPressed: () => _showSortOptions(context),
      ),
    );
  }

  Future<void> _showSortOptions(BuildContext context) {
    final l10n = context.strings;
    return showBottomSheetComponent<void>(
      context: context,
      builder: (sheetContext) => Semantics(
        identifier: 'auth_sort_sheet',
        child: BottomSheetComponent(
          title: l10n.editOrder,
          closeTooltip: l10n.close,
          content: MenuGroupComponent(
            showDividers: true,
            items: [
              if (onEditTags != null)
                Semantics(
                  identifier: 'auth_edit_tags',
                  child: MenuComponent(
                    title: l10n.editTags,
                    leading: const Icon(Icons.reorder),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      onEditTags!();
                    },
                  ),
                ),
              for (final key in _menuOrder)
                MenuComponent(
                  title: _labelFor(l10n, key),
                  selected: key == currentKey,
                  trailing: RadioComponent(
                    selected: key == currentKey,
                    onChanged: (_) => _select(sheetContext, key),
                  ),
                  onTap: () => _select(sheetContext, key),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _select(BuildContext sheetContext, CodeSortKey key) {
    Navigator.of(sheetContext).pop();
    onSelected(key);
  }

  String _labelFor(StringsLocalizations l10n, CodeSortKey key) {
    return switch (key) {
      CodeSortKey.issuerName => l10n.codeIssuerHint,
      CodeSortKey.accountName => l10n.account,
      CodeSortKey.mostFrequentlyUsed => l10n.mostFrequentlyUsed,
      CodeSortKey.recentlyUsed => l10n.mostRecentlyUsed,
      CodeSortKey.manual => l10n.manualSort,
      CodeSortKey.newestFirst => l10n.sortNewestFirst,
    };
  }
}
