// ignore_for_file: public_member_api_docs, sort_constructors_first
import "dart:async";
import "dart:collection";

import "package:collection/collection.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import "package:photos/core/event_bus.dart";
import "package:photos/events/backup_updated_event.dart";
import "package:photos/events/file_uploaded_event.dart";
import "package:photos/models/backup/backup_item.dart";
import "package:photos/models/backup/backup_item_status.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/services/search_service.dart";
import "package:photos/ui/settings/backup/backup_item_card.dart";

class BackupStatusScreen extends StatefulWidget {
  const BackupStatusScreen({super.key});

  @override
  State<BackupStatusScreen> createState() => _BackupStatusScreenState();
}

class _BackupStatusScreenState extends State<BackupStatusScreen> {
  final LinkedHashMap<String, BackupItem> _items = LinkedHashMap();
  final List<BackupItem> _uploadedItems = [];
  final Map<int, int> _uploadedIndices = {};
  StreamSubscription? _fileUploadedSubscription;
  StreamSubscription? _backupUpdatedSubscription;

  @override
  void initState() {
    super.initState();

    _items.addAll(FileUploader.instance.allBackups);
    checkBackupUpdatedEvent();
    _loadUploadedItems();
  }

  Future<void> _loadUploadedItems() async {
    final files = (await SearchService.instance.getAllFilesForSearch())
        .where((e) => e.uploadedFileID != null && e.isOwner)
        .sorted((a, b) => a.uploadedFileID!.compareTo(b.uploadedFileID!));
    if (!mounted) return;

    for (final file in files) {
      _upsertUploadedItem(file);
    }
    _fileUploadedSubscription = Bus.instance.on<FileUploadedEvent>().listen((
      event,
    ) {
      _upsertUploadedItem(event.file);
      safeSetState();
    });
    safeSetState();
  }

  void _upsertUploadedItem(EnteFile file) {
    final id = file.uploadedFileID!;
    final previousIndex = _uploadedIndices[id];
    if (previousIndex != null) {
      _uploadedItems.removeAt(previousIndex);
      for (var index = previousIndex; index < _uploadedItems.length; index++) {
        _uploadedIndices[_uploadedItems[index].file.uploadedFileID!] = index;
      }
    }
    _uploadedIndices[id] = _uploadedItems.length;
    _uploadedItems.add(
      BackupItem(
        status: BackupItemStatus.uploaded,
        file: file,
        collectionID: file.collectionID ?? 0,
      ),
    );
  }

  void checkBackupUpdatedEvent() {
    _backupUpdatedSubscription = Bus.instance.on<BackupUpdatedEvent>().listen((
      event,
    ) {
      for (final localID in event.removedLocalIDs) {
        _items.remove(localID);
      }
      _items.addAll(event.upserts);
      safeSetState();
    });
  }

  void safeSetState() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _fileUploadedSubscription?.cancel();
    _backupUpdatedSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final queue = _items.entries
        .where((entry) => entry.value.status != BackupItemStatus.uploaded)
        .sorted((a, b) => a.value.status.index.compareTo(b.value.status.index));
    final queueIndices = {
      for (var index = 0; index < queue.length; index++)
        queue[index].key: index,
    };
    final itemCount = queue.length + _uploadedItems.length;

    return Scaffold(
      backgroundColor: context.componentColors.backgroundBase,
      body: AppBarComponent(
        title: context.strings.backupStatus,
        slivers: [
          if (itemCount == 0)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: _EmptyBackupStatus(),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
              sliver: SliverList.builder(
                findChildIndexCallback: (key) {
                  if (key is ValueKey<String>) {
                    return queueIndices[key.value];
                  }
                  if (key is ValueKey<int>) {
                    final index = _uploadedIndices[key.value];
                    return index == null ? null : itemCount - 1 - index;
                  }
                  return null;
                },
                itemBuilder: (context, index) {
                  if (index < queue.length) {
                    final entry = queue[index];
                    return BackupItemCard(
                      item: entry.value,
                      key: ValueKey(entry.key),
                    );
                  }
                  final item = _uploadedItems[itemCount - 1 - index];
                  return BackupItemCard(
                    item: item,
                    key: ValueKey(item.file.uploadedFileID!),
                  );
                },
                itemCount: itemCount,
              ),
            ),
        ],
      ),
    );
  }
}

class _EmptyBackupStatus extends StatelessWidget {
  const _EmptyBackupStatus();

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 60, vertical: Spacing.md),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          HugeIcon(
            icon: HugeIcons.strokeRoundedCloudUpload,
            color: colors.textLight,
            size: IconSizes.medium,
          ),
          const SizedBox(height: Spacing.lg),
          Text(
            context.strings.backupStatusDescription,
            textAlign: TextAlign.center,
            style: TextStyles.large.copyWith(color: colors.textLight),
          ),
          const SizedBox(height: 48),
        ],
      ),
    );
  }
}
