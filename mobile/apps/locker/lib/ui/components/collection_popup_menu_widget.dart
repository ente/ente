import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:locker/services/collections/models/collection.dart";
import "package:locker/services/collections/models/collection_view_type.dart";
import "package:locker/services/configuration.dart";
import "package:locker/ui/components/collection_sort_sheet.dart";
import "package:locker/utils/collection_actions.dart";
import "package:material_ui/material_ui.dart";

class CollectionPopupMenuWidget extends StatelessWidget {
  final Collection collection;
  final Widget? child;

  const CollectionPopupMenuWidget({
    super.key,
    required this.collection,
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    return EntePopupMenuButton<String>(
      optionsBuilder: () => _buildOptions(context),
      onSelected: (value) => _handleMenuAction(context, value),
      child: child,
    );
  }

  List<EntePopupMenuOption<String>> _buildOptions(BuildContext context) {
    final colors = context.componentColors;

    final collectionViewType = getCollectionViewType(
      collection,
      Configuration.instance.getUserID()!,
    );

    final options = <EntePopupMenuOption<String>>[];

    if (!collectionViewType.isIncomingShare) {
      options.add(
        EntePopupMenuOption(
          value: 'sort',
          label: context.strings.sort,
          secondaryLabel: collectionSortLabel(
            context.strings,
            ascending: collection.pubMagicMetadata.isNameAscending,
          ),
          leadingWidget: const HugeIcon(
            icon: HugeIcons.strokeRoundedSorting01,
            size: IconSizes.small,
          ),
          trailingWidget: const HugeIcon(
            icon: HugeIcons.strokeRoundedArrowRight01,
            size: IconSizes.small,
          ),
        ),
      );
    }

    if (collectionViewType == CollectionViewType.ownedCollection ||
        collectionViewType == CollectionViewType.hiddenOwnedCollection ||
        collectionViewType == CollectionViewType.quickLink) {
      options.add(
        EntePopupMenuOption(
          value: 'edit',
          label: context.strings.edit,
          leadingWidget: const HugeIcon(
            icon: HugeIcons.strokeRoundedEdit02,
            size: IconSizes.small,
          ),
        ),
      );
      options.add(
        EntePopupMenuOption(
          value: 'delete',
          label: context.strings.delete,
          labelColor: colors.warning,
          leadingWidget: HugeIcon(
            icon: HugeIcons.strokeRoundedDelete01,
            color: colors.warning,
            size: IconSizes.small,
          ),
        ),
      );
    }

    if (collectionViewType == CollectionViewType.sharedCollectionViewer ||
        collectionViewType == CollectionViewType.sharedCollectionCollaborator) {
      options.add(
        EntePopupMenuOption(
          value: 'leave_collection',
          label: context.strings.leaveCollection,
          labelColor: colors.warning,
          leadingWidget: HugeIcon(
            icon: HugeIcons.strokeRoundedLogout02,
            color: colors.warning,
            size: IconSizes.small,
          ),
        ),
      );
    }

    return options;
  }

  void _handleMenuAction(BuildContext context, String action) {
    switch (action) {
      case 'sort':
        _sortCollection(context);
        break;
      case 'edit':
        _editCollection(context);
        break;
      case 'delete':
        _deleteCollection(context);
        break;
      case 'leave_collection':
        _leaveCollection(context);
        break;
    }
  }

  Future<void> _sortCollection(BuildContext context) async {
    await CollectionActions.sortCollection(context, collection);
  }

  Future<void> _editCollection(BuildContext context) async {
    await CollectionActions.editCollection(context, collection);
  }

  Future<void> _deleteCollection(BuildContext context) async {
    await CollectionActions.deleteCollection(context, collection);
  }

  Future<void> _leaveCollection(BuildContext context) async {
    await CollectionActions.leaveCollection(context, collection);
  }
}
