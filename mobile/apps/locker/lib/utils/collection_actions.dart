import "dart:async";

import "package:ente_accounts/services/user_service.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_sharing/components/invite_dialog.dart";
import "package:ente_sharing/models/user.dart";
import 'package:ente_strings/ente_strings.dart';
import "package:ente_ui/utils/toast_util.dart";
import "package:locker/core/errors.dart";
import "package:locker/services/collections/collections_api_client.dart";
import 'package:locker/services/collections/collections_service.dart';
import 'package:locker/services/collections/models/collection.dart';
import "package:locker/services/configuration.dart";
import "package:locker/services/trash/trash_service.dart";
import "package:locker/ui/components/collection_sort_sheet.dart";
import "package:locker/ui/components/delete_confirmation_sheet.dart";
import 'package:locker/ui/components/locker_progress_dialog.dart';
import "package:locker/ui/components/subscription_required_sheet.dart";
import "package:locker/ui/components/text_input_sheet.dart";
import "package:locker/utils/bottom_sheet_illustration.dart";
import "package:locker/utils/error_sheet.dart";
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

class CollectionActions {
  static final _logger = Logger('CollectionActions');

  static Future<Collection?> createCollection(
    BuildContext context, {
    bool autoSelectInParent = false,
  }) async {
    Collection? createdCollection;

    final result = await showTextInputSheet(
      context,
      title: context.strings.newCollection,
      hintText: context.strings.enterCollectionName,
      submitButtonLabel: context.strings.createCollection,
      onSubmit: (String text) async {
        if (text.trim().isEmpty) {
          return;
        }

        try {
          createdCollection = await CollectionService.instance.createCollection(
            text.trim(),
          );
        } catch (e, s) {
          _logger.severe('Failed to create collection', e, s);
          rethrow;
        }
      },
    );

    if (result is Exception) {
      if (context.mounted) {
        await showLockerErrorSheet(context, result);
      }
      return null;
    } else if (createdCollection != null) {
      return createdCollection;
    }

    return null;
  }

  static Future<void> editCollection(
    BuildContext context,
    Collection collection, {
    VoidCallback? onSuccess,
  }) async {
    final l10n = context.strings;
    if (!collection.type.canEdit) {
      showToast(context, l10n.collectionCannotBeEdited);
      return;
    }

    await showTextInputSheet(
      context,
      title: l10n.renameCollection,
      initialValue: collection.name ?? '',
      hintText: l10n.documentsHint,
      submitButtonLabel: l10n.save,
      onSubmit: (String newName) async {
        if (newName.isEmpty || newName == collection.name) return;

        final progressDialog = await showLockerProgressDialog(
          context,
          l10n.pleaseWait,
        );

        try {
          await CollectionService.instance.rename(collection, newName);
          await progressDialog.hide();

          if (context.mounted) {
            showToast(context, l10n.collectionRenamedSuccessfully);
          }

          collection.setName(newName);

          onSuccess?.call();
        } catch (error) {
          await progressDialog.hide();

          if (context.mounted) {
            await showLockerErrorSheet(context, error);
          }
        }
      },
    );
  }

  static Future<void> sortCollection(
    BuildContext context,
    Collection collection,
  ) async {
    final wasAscending = collection.pubMagicMetadata.isNameAscending;
    final ascending = await showCollectionSortSheet(
      context,
      ascending: wasAscending,
    );
    if (ascending == null || ascending == wasAscending || !context.mounted) {
      return;
    }

    final progressDialog = await showLockerProgressDialog(
      context,
      context.strings.pleaseWait,
    );
    try {
      await CollectionService.instance.updateNameSort(
        collection,
        ascending: ascending,
      );
      await progressDialog.hide();
    } catch (error) {
      await progressDialog.hide();

      if (context.mounted) {
        await showLockerErrorSheet(context, error);
      }
    }
  }

  static Future<void> deleteMultipleCollections(
    BuildContext context,
    List<Collection> collections, {
    VoidCallback? onSuccess,
  }) async {
    if (collections.isEmpty) return;
    final l10n = context.strings;

    final dialogChoice = await showDeleteConfirmationSheet(
      context,
      title: l10n.areYouSure,
      body: l10n.deleteMultipleCollectionsDialogBody(count: collections.length),
      deleteButtonLabel: l10n.yesDeleteCollections(count: collections.length),
      illustration: LockerBottomSheetIllustration.collectionDelete,
      showDeleteFromAllCollectionsOption: true,
    );

    if (dialogChoice == null) return;

    LockerProgressDialog? progressDialog;
    if (context.mounted) {
      progressDialog = await showLockerProgressDialog(context, l10n.pleaseWait);
    }

    bool isFavoriteCollection = false;
    final bool keepFiles = !dialogChoice.deleteFromAllCollections;
    final List<Collection> emptyCollections = [];
    final List<Collection> nonEmptyCollections = [];
    final List<dynamic> errors = [];
    var deletedCount = 0;

    try {
      for (final collection in collections) {
        if (collection.type == CollectionType.favorites) {
          isFavoriteCollection = true;
          continue;
        }
        if (!collection.type.canDelete) {
          continue;
        }

        final fileCount = await CollectionService.instance.getFileCount(
          collection,
        );

        if (fileCount == 0) {
          emptyCollections.add(collection);
        } else {
          nonEmptyCollections.add(collection);
        }
      }

      for (final collection in emptyCollections) {
        try {
          await CollectionService.instance.trashEmptyCollection(
            collection,
            isBulkDelete: true,
          );
          deletedCount++;
        } catch (e, s) {
          _logger.severe("Failed to trash empty collection", e, s);
          errors.add(e);
        }
      }

      if (emptyCollections.isNotEmpty) {
        await CollectionService.instance.sync();
        await TrashService.instance.syncTrash();
      }

      for (final collection in nonEmptyCollections) {
        try {
          await CollectionService.instance.trashCollection(
            context.mounted ? context : null,
            collection,
            keepFiles: keepFiles,
          );
          deletedCount++;
        } catch (e, s) {
          _logger.severe("Failed to trash collection", e, s);
          errors.add(e);
        }
      }

      await progressDialog?.hide();

      if (deletedCount > 0) {
        onSuccess?.call();
      }

      if (errors.isNotEmpty && context.mounted) {
        await showLockerErrorSheet(context, errors.first);
      }

      if (context.mounted) {
        if (deletedCount > 0) {
          showToast(
            context,
            l10n.collectionsDeletedSuccessfully(count: deletedCount),
          );
        }

        if (isFavoriteCollection) {
          showToast(context, l10n.actionNotSupportedOnFavouritesAlbum);
        }
      }
    } catch (error) {
      await progressDialog?.hide();

      if (context.mounted) {
        await showLockerErrorSheet(context, error);
      }
    }
  }

  static Future<void> deleteCollection(
    BuildContext context,
    Collection collection, {
    VoidCallback? onSuccess,
  }) async {
    final l10n = context.strings;
    if (!collection.type.canDelete) {
      showToast(context, l10n.collectionCannotBeDeleted);
      return;
    }

    final fileCount = await CollectionService.instance.getFileCount(collection);

    if (fileCount == 0) {
      LockerProgressDialog? progressDialog;
      if (context.mounted) {
        progressDialog = await showLockerProgressDialog(
          context,
          l10n.pleaseWait,
        );
      }

      try {
        await CollectionService.instance.trashEmptyCollection(collection);

        await progressDialog?.hide();

        if (context.mounted) {
          showToast(context, l10n.collectionDeletedSuccessfully);
        }

        onSuccess?.call();
      } catch (error) {
        await progressDialog?.hide();

        if (context.mounted) {
          await showLockerErrorSheet(context, error);
        }
      }
      return;
    }

    final collectionName = collection.name ?? 'this collection';
    if (!context.mounted) return;

    final result = await showDeleteConfirmationSheet(
      context,
      title: l10n.areYouSure,
      body: l10n.deleteCollectionDialogBody(collectionName: collectionName),
      deleteButtonLabel: l10n.yesDeleteCollections(count: 1),
      illustration: LockerBottomSheetIllustration.collectionDelete,
      showDeleteFromAllCollectionsOption: true,
    );

    if (result == null) {
      return;
    }

    LockerProgressDialog? progressDialog;
    if (context.mounted) {
      progressDialog = await showLockerProgressDialog(context, l10n.pleaseWait);
    }

    try {
      await CollectionService.instance.trashCollection(
        context.mounted ? context : null,
        collection,
        keepFiles: !result.deleteFromAllCollections,
      );

      await progressDialog?.hide();

      if (context.mounted) {
        showToast(context, l10n.collectionDeletedSuccessfully);
      }

      onSuccess?.call();
    } catch (error) {
      await progressDialog?.hide();

      if (context.mounted) {
        await showLockerErrorSheet(context, error);
      }
    }
  }

  static Future<void> leaveCollection(
    BuildContext context,
    Collection collection, {
    VoidCallback? onSuccess,
  }) async {
    final confirmed = await showBottomSheetComponent(
      context: context,
      builder: (_) => BottomSheetComponent(
        title: context.strings.leaveCollection,
        message: context.strings.filesAddedByYouWillBeRemovedFromTheCollection,
        illustration: LockerBottomSheetIllustration.warningGrey,
        actions: [
          ButtonComponent(
            label: context.strings.leaveCollection,
            onTap: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      try {
        await CollectionApiClient.instance.leaveCollection(collection);
        onSuccess?.call();
        if (context.mounted) {
          showToast(context, context.strings.leaveCollectionSuccessfully);
        }
      } catch (e) {
        _logger.severe("Failed to leave collection", e);
        if (context.mounted) {
          await showLockerErrorSheet(context, e);
        }
      }
    }
  }

  static Future<void> leaveMultipleCollection(
    BuildContext context,
    List<Collection> collections, {
    VoidCallback? onSuccess,
  }) async {
    final confirmed = await showBottomSheetComponent(
      context: context,
      builder: (_) => BottomSheetComponent(
        title: context.strings.leaveCollection,
        message: context.strings.filesAddedByYouWillBeRemovedFromTheCollection,
        illustration: LockerBottomSheetIllustration.warningGrey,
        actions: [
          ButtonComponent(
            label: context.strings.leaveCollection,
            onTap: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      try {
        for (final col in collections) {
          await CollectionApiClient.instance.leaveCollection(col);
        }
        onSuccess?.call();
        if (context.mounted) {
          showToast(
            context,
            context.strings.leftCollectionsSuccessfully(
              count: collections.length,
            ),
          );
        }
      } catch (e) {
        _logger.severe("Failed to leave collections", e);
        if (context.mounted) {
          await showLockerErrorSheet(context, e);
        }
      }
    }
  }

  static Future<bool> enableUrl(
    BuildContext context,
    Collection collection, {
    bool enableCollect = false,
  }) async {
    try {
      await CollectionApiClient.instance.createShareUrl(
        collection,
        enableCollect: enableCollect,
      );
      return true;
    } catch (e) {
      if (e is! SharingNotPermittedForFreeAccountsError) {
        _logger.severe("Failed to update shareUrl collection", e);
      }
      if (context.mounted) {
        if (e is SharingNotPermittedForFreeAccountsError) {
          await showSubscriptionRequiredSheet(context);
        } else {
          await showLockerErrorSheet(context, e);
        }
      }
      return false;
    }
  }

  static Future<bool> disableUrl(
    BuildContext context,
    Collection collection,
  ) async {
    final shouldRemove = await showBottomSheetComponent<bool>(
      context: context,
      builder: (_) => BottomSheetComponent(
        title: context.strings.removePublicLink,
        message: context.strings.removePublicLinkConfirmation(
          collectionName: collection.name ?? "this collection",
        ),
        illustration: LockerBottomSheetIllustration.warningGrey,
        actions: [
          ButtonComponent(
            label: context.strings.yesRemove,
            variant: ButtonComponentVariant.critical,
            onTap: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );

    if (shouldRemove != true) {
      return false;
    }

    try {
      await CollectionApiClient.instance.disableShareUrl(collection);
      return true;
    } catch (e) {
      if (context.mounted) {
        await showLockerErrorSheet(context, e);
      }
      return false;
    }
  }

  Future<bool> doesEmailHaveAccount(
    BuildContext context,
    String email, {
    bool showProgress = false,
  }) async {
    LockerProgressDialog? dialog;
    PublicKeys? publicKey;
    if (showProgress) {
      dialog = await showLockerProgressDialog(
        context,
        context.strings.sharing,
        isDismissible: true,
      );
    }
    try {
      publicKey = await UserService.instance.getPublicKey(email);
    } catch (e) {
      await dialog?.hide();
      _logger.severe("Failed to get public key", e);
      if (context.mounted) {
        await showLockerErrorSheet(context, e);
      }
      return false;
    }
    if (publicKey == null || publicKey.publicKey == '') {
      // todo: neeraj replace this as per the design where a new screen
      // is used for error. Do this change along with handling of network errors
      if (context.mounted) {
        await showInviteSheet(context, email: email);
      }
      return false;
    } else {
      return true;
    }
  }

  Future<bool> addEmailToCollection(
    BuildContext? context,
    Collection collection,
    String email,
    CollectionParticipantRole role, {
    bool showProgress = false,
    PublicKeys? publicKey,
  }) async {
    if (!isValidEmail(email)) {
      if (context != null && context.mounted) {
        await showBottomSheetComponent(
          context: context,
          builder: (_) => BottomSheetComponent(
            title: context.strings.invalidEmailAddress,
            message: context.strings.enterValidEmail,
            illustration: LockerBottomSheetIllustration.warningBlue,
          ),
        );
      }
      return false;
    } else if (email.trim().toLowerCase() ==
        Configuration.instance.getEmail()) {
      if (context != null && context.mounted) {
        await showBottomSheetComponent(
          context: context,
          builder: (_) => BottomSheetComponent(
            title: context.strings.oops,
            message: context.strings.youCannotShareWithYourself,
            illustration: LockerBottomSheetIllustration.warningBlue,
          ),
        );
      }
      return false;
    }

    LockerProgressDialog? dialog;
    if (showProgress && context != null && context.mounted) {
      dialog = await showLockerProgressDialog(
        context,
        context.strings.sharing,
        isDismissible: true,
      );
    }

    try {
      publicKey ??= await UserService.instance.getPublicKey(email);
    } catch (e) {
      await dialog?.hide();
      _logger.severe("Failed to get public key", e);
      if (context != null && context.mounted) {
        await showLockerErrorSheet(context, e);
      }
      return false;
    }
    if (publicKey == null || publicKey.publicKey == '') {
      await dialog?.hide();
      if (context != null && context.mounted) {
        await showInviteSheet(context, email: email);
      }
      return false;
    } else {
      try {
        final newSharees = await CollectionApiClient.instance.share(
          collection.id,
          email,
          publicKey,
          role,
        );
        await dialog?.hide();
        collection.updateSharees(newSharees);
        return true;
      } catch (e) {
        await dialog?.hide();
        if (e is! SharingNotPermittedForFreeAccountsError) {
          _logger.severe("failed to share collection", e);
        }
        if (context != null && context.mounted) {
          if (e is SharingNotPermittedForFreeAccountsError) {
            await showSubscriptionRequiredSheet(context);
          } else {
            await showLockerErrorSheet(context, e);
          }
        }
        return false;
      }
    }
  }

  Future<bool> removeParticipant(
    BuildContext context,
    Collection collection,
    User user,
  ) async {
    try {
      final newSharees = await CollectionApiClient.instance.unshare(
        collection.id,
        user.email,
      );
      collection.updateSharees(newSharees);
      return true;
    } catch (e) {
      _logger.severe("Failed to remove participant", e);
      if (context.mounted) {
        await showLockerErrorSheet(context, e);
      }
      return false;
    }
  }
}
