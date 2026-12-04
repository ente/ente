import { CollectionGrid } from "@/components/collections/CollectionGrid";
import { CollectionHeaderMenu } from "@/components/collections/CollectionHeaderMenu";
import { CollectionsPanel } from "@/components/collections/CollectionsPanel";
import { CreateCollectionDialog } from "@/components/collections/CreateCollectionDialog";
import { RenameCollectionDialog } from "@/components/collections/RenameCollectionDialog";
import { ItemDetailView } from "@/components/items/ItemDetailView";
import { ItemsSection } from "@/components/items/ItemsSection";
import { LockerFileLinkDialog } from "@/components/items/LockerFileLinkDialog";
import { RestoreItemDialog } from "@/components/items/RestoreItemDialog";
import { SelectionActionBar } from "@/components/items/SelectionActionBar";
import { LockerConfirmDialog } from "@/components/ui/LockerConfirmDialog";
import { downloadLockerFile } from "@/services/download";
import {
    lockerColorSx,
    lockerIslandSx,
    lockerTextDisplay2Sx,
    lockerTextLargeSx,
    lockerTextMiniSx,
} from "@/styles/tokens";
import type { LockerCollection, LockerItem, LockerItemType } from "@/types";
import {
    canEditCollection,
    canLeaveCollection,
    canOpenCollectionSharing,
    canShareLockerFileLink,
    getItemTitle,
    isLockerItemOwner,
    restoreTargetLockerCollections,
    sortLockerCollections,
} from "@/types";
import { Delete02Icon, PlusSignIcon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import ArrowBackRoundedIcon from "@mui/icons-material/ArrowBackRounded";
import ShareOutlinedIcon from "@mui/icons-material/ShareOutlined";
import {
    Box,
    IconButton,
    Snackbar,
    Stack,
    Tooltip,
    Typography,
} from "@mui/material";
import { savedLocalUser } from "ente-accounts/services/accounts-db";
import log from "ente-base/log";
import { t } from "i18next";
import React, { useCallback, useEffect, useMemo, useState } from "react";
import { typeDisplayName } from "../create-item/item-form-fields-utils";
import { useFileLink } from "./use-file-link";
import { useItemSelection } from "./use-item-selection";

const homeItemTypeOrder: LockerItemType[] = [
    "file",
    "note",
    "accountCredential",
    "emergencyContact",
    "physicalRecord",
];

const uniqueCollectionsByID = (collections: LockerCollection[]) => {
    const seen = new Set<number>();
    return collections.filter((collection) => {
        if (seen.has(collection.id)) {
            return false;
        }
        seen.add(collection.id);
        return true;
    });
};

interface ItemListProps {
    collections: LockerCollection[];
    trashItems?: LockerItem[];
    isTrashView: boolean;
    isCollectionsView: boolean;
    selectedCollectionID: number | null;
    onSelectCollection: (id: number | null) => void;
    onEditItem?: (item: LockerItem) => void;
    onDeleteItem?: (item: LockerItem) => void;
    onDeleteItems?: (items: LockerItem[]) => void;
    onPermanentlyDelete?: (items: LockerItem[]) => void;
    onRestoreItem?: (
        item: LockerItem,
        collectionID: number,
    ) => void | Promise<void>;
    onEmptyTrash?: () => void;
    onRenameCollection?: (
        collectionID: number,
        newName: string,
    ) => void | Promise<void>;
    onDeleteCollection?: (collectionID: number) => void;
    onCreateCollection?: (name: string) => Promise<number>;
    onShareCollection?: (collection: LockerCollection) => void;
    onLeaveCollection?: (collection: LockerCollection) => void;
    openItemID?: number | null;
    onOpenItemHandled?: () => void;
    onNavigateBack?: () => void;
    onSelectTrash?: () => void;
    collectionsPanelOpen?: boolean;
    onCloseCollectionsPanel?: () => void;
}

export const ItemList: React.FC<ItemListProps> = ({
    collections,
    trashItems,
    isTrashView,
    isCollectionsView,
    selectedCollectionID,
    onSelectCollection,
    onEditItem,
    onDeleteItem,
    onDeleteItems,
    onPermanentlyDelete,
    onRestoreItem,
    onEmptyTrash,
    onRenameCollection,
    onDeleteCollection,
    onCreateCollection,
    onShareCollection,
    onLeaveCollection,
    openItemID,
    onOpenItemHandled,
    onNavigateBack,
    onSelectTrash,
    collectionsPanelOpen = false,
    onCloseCollectionsPanel,
}) => {
    const currentUserID = savedLocalUser()?.id;
    const [selectedItemID, setSelectedItemID] = useState<number | null>(null);
    const [restoreItemID, setRestoreItemID] = useState<number | null>(null);
    const [renameCollection, setRenameCollection] =
        useState<LockerCollection | null>(null);
    const [createCollectionOpen, setCreateCollectionOpen] = useState(false);
    const [homeSelectedCollectionIDs, setHomeSelectedCollectionIDs] = useState<
        number[]
    >([]);
    const [bulkDownloading, setBulkDownloading] = useState(false);
    const [bulkDownloadProgress, setBulkDownloadProgress] = useState<{
        completed: number;
        total: number;
    } | null>(null);
    const [feedbackMessage, setFeedbackMessage] = useState<string | null>(null);

    const displayCollections = useMemo(
        () => uniqueCollectionsByID(sortLockerCollections(collections)),
        [collections],
    );
    const restoreCollections = useMemo(
        () =>
            uniqueCollectionsByID(
                restoreTargetLockerCollections(collections, currentUserID),
            ),
        [collections, currentUserID],
    );
    const allItems = useMemo(() => {
        const itemsByID = new Map<number, LockerItem>();
        for (const collection of collections) {
            for (const item of collection.items) {
                const existing = itemsByID.get(item.id);
                if (!existing) {
                    itemsByID.set(item.id, item);
                    continue;
                }

                itemsByID.set(item.id, {
                    ...existing,
                    ownerID: existing.ownerID ?? item.ownerID,
                    collectionIDs: Array.from(
                        new Set([
                            ...existing.collectionIDs,
                            ...item.collectionIDs,
                        ]),
                    ),
                });
            }
        }
        return [...itemsByID.values()];
    }, [collections]);
    const allItemsByID = useMemo(
        () => new Map(allItems.map((item) => [item.id, item])),
        [allItems],
    );
    const trashItemsByID = useMemo(
        () => new Map((trashItems ?? []).map((item) => [item.id, item])),
        [trashItems],
    );
    const selectedCollection = useMemo(
        () =>
            selectedCollectionID === null
                ? null
                : (collections.find(
                      (collection) => collection.id === selectedCollectionID,
                  ) ?? null),
        [collections, selectedCollectionID],
    );
    const selectedItem = useMemo(() => {
        if (selectedItemID === null) {
            return null;
        }

        return (
            allItemsByID.get(selectedItemID) ??
            trashItemsByID.get(selectedItemID) ??
            null
        );
    }, [allItemsByID, selectedItemID, trashItemsByID]);
    const selectedItemCollectionNames = useMemo(
        () =>
            (isTrashView ? [] : (selectedItem?.collectionIDs ?? [])).flatMap(
                (id) => {
                    const collection = collections.find(
                        (collection) => collection.id === id,
                    );
                    return collection ? [collection.name] : [];
                },
            ),
        [collections, isTrashView, selectedItem],
    );
    const restoreItem = useMemo(
        () =>
            restoreItemID === null
                ? null
                : (trashItemsByID.get(restoreItemID) ?? null),
        [restoreItemID, trashItemsByID],
    );
    const {
        activeFileLinkItem,
        activeFileLink,
        canNativeShare,
        isCreatingFileLink,
        isDeletingFileLink,
        isDeleteFileLinkConfirmOpen,
        setIsDeleteFileLinkConfirmOpen,
        closeFileLinkDialog,
        openFileLinkDialog,
        copyActiveFileLink,
        shareActiveFileLink,
        deleteActiveFileLink,
    } = useFileLink({ allItemsByID, currentUserID, setFeedbackMessage });
    const isHomeView =
        !isTrashView && !isCollectionsView && selectedCollectionID === null;

    const filteredItems = useMemo(() => {
        if (isTrashView) {
            return trashItems ?? [];
        }
        if (selectedCollection) {
            return selectedCollection.items;
        }
        return allItems;
    }, [allItems, isTrashView, selectedCollection, trashItems]);

    useEffect(() => {
        setSelectedItemID(null);
    }, [isTrashView, isCollectionsView, selectedCollectionID]);

    useEffect(() => {
        if (openItemID == null) return;
        setSelectedItemID(openItemID);
        onOpenItemHandled?.();
    }, [openItemID, onOpenItemHandled]);

    const sortedItems = useMemo(
        () =>
            [...filteredItems].sort(
                (a, b) =>
                    (b.updatedAt ?? b.createdAt ?? 0) -
                    (a.updatedAt ?? a.createdAt ?? 0),
            ),
        [filteredItems],
    );
    const homeFilteredItems = useMemo(() => {
        if (!isHomeView || homeSelectedCollectionIDs.length === 0) {
            return sortedItems;
        }

        return sortedItems.filter((item) =>
            homeSelectedCollectionIDs.every((collectionID) =>
                item.collectionIDs.includes(collectionID),
            ),
        );
    }, [homeSelectedCollectionIDs, isHomeView, sortedItems]);
    const homeItemGroups = useMemo(
        () =>
            homeItemTypeOrder.flatMap((type) => {
                const items = homeFilteredItems.filter(
                    (item) => item.type === type,
                );
                return items.length > 0 ? [{ type, items }] : [];
            }),
        [homeFilteredItems],
    );
    const visibleItems = useMemo(() => {
        if (isCollectionsView) {
            return [];
        }
        return isHomeView ? homeFilteredItems : sortedItems;
    }, [homeFilteredItems, isCollectionsView, isHomeView, sortedItems]);
    useEffect(() => {
        if (isCollectionsView || !selectedItem) return;
        if (!visibleItems.some((item) => item.id == selectedItem.id)) {
            setSelectedItemID(null);
        }
    }, [isCollectionsView, selectedItem, visibleItems]);
    const closeItemDetail = useCallback(() => setSelectedItemID(null), []);
    const clearBulkDownloadProgress = useCallback(
        () => setBulkDownloadProgress(null),
        [],
    );
    const {
        selectionMode,
        selectedItemIDSet,
        selectedVisibleItems,
        selectedDownloadableItems,
        selectedOwnedItems,
        canBulkSelectVisibleItems,
        skippedSharedSelectionCount,
        skippedDownloadSelectionCount,
        allVisibleItemsSelected,
        startSelectionModeForItem,
        stopSelectionMode,
        toggleItemSelection,
        toggleSelectAllVisibleItems,
    } = useItemSelection({
        visibleItems,
        currentUserID,
        isTrashView,
        isCollectionsView,
        onStartSelection: closeItemDetail,
        onStopSelection: clearBulkDownloadProgress,
    });
    useEffect(() => {
        if (selectedItemID !== null && !selectedItem) {
            setSelectedItemID(null);
        }
    }, [selectedItem, selectedItemID]);

    useEffect(() => {
        if (restoreItemID !== null && !restoreItem) {
            setRestoreItemID(null);
        }
    }, [restoreItem, restoreItemID]);

    const canEditSelectedCollection =
        selectedCollection !== null &&
        currentUserID !== undefined &&
        canEditCollection(selectedCollection, currentUserID);
    const canLeaveSelectedCollection =
        selectedCollection !== null &&
        currentUserID !== undefined &&
        canLeaveCollection(selectedCollection, currentUserID);
    const canShareSelectedCollection =
        selectedCollection !== null &&
        canOpenCollectionSharing(selectedCollection);
    const handleShareSelectedCollection = useCallback(() => {
        if (selectedCollection && onShareCollection) {
            onShareCollection(selectedCollection);
        }
    }, [onShareCollection, selectedCollection]);
    const toggleHomeCollection = useCallback((collectionID: number) => {
        setHomeSelectedCollectionIDs((current) =>
            current.includes(collectionID)
                ? current.filter((id) => id !== collectionID)
                : [...current, collectionID],
        );
    }, []);
    const clearHomeCollectionSelection = useCallback(() => {
        setHomeSelectedCollectionIDs([]);
    }, []);
    const downloadSelectedFiles = useCallback(async () => {
        if (bulkDownloading || selectedDownloadableItems.length === 0) {
            return;
        }

        setBulkDownloading(true);
        setBulkDownloadProgress({
            completed: 0,
            total: selectedDownloadableItems.length,
        });
        try {
            for (const [index, item] of selectedDownloadableItems.entries()) {
                await downloadLockerFile(item.id, getItemTitle(item));
                setBulkDownloadProgress({
                    completed: index + 1,
                    total: selectedDownloadableItems.length,
                });
            }
            if (skippedDownloadSelectionCount > 0) {
                setFeedbackMessage(
                    t("downloadSkippedUnavailableFiles", {
                        count: skippedDownloadSelectionCount,
                    }),
                );
            }
            stopSelectionMode();
        } catch (error) {
            log.error("Failed to download selected Locker files", error);
            setFeedbackMessage(t("downloadFailed"));
        } finally {
            setBulkDownloading(false);
            setBulkDownloadProgress(null);
        }
    }, [
        bulkDownloading,
        selectedDownloadableItems,
        skippedDownloadSelectionCount,
        stopSelectionMode,
    ]);
    const deleteSelectedFiles = useCallback(() => {
        if (selectedOwnedItems.length === 0) {
            if (skippedSharedSelectionCount > 0) {
                setFeedbackMessage(
                    t("actionNotSupportedForSharedFiles", {
                        count: skippedSharedSelectionCount,
                    }),
                );
            }
            return;
        }

        if (skippedSharedSelectionCount > 0) {
            setFeedbackMessage(
                t("actionNotSupportedForSharedFiles", {
                    count: skippedSharedSelectionCount,
                }),
            );
        }

        onDeleteItems?.(selectedOwnedItems);
        stopSelectionMode();
    }, [
        onDeleteItems,
        selectedOwnedItems,
        skippedSharedSelectionCount,
        stopSelectionMode,
    ]);

    React.useEffect(() => {
        if (!isHomeView) setHomeSelectedCollectionIDs([]);
    }, [isHomeView]);
    const createCollectionAction = onCreateCollection ? (
        <Tooltip title={t("createCollectionButton")}>
            <IconButton
                aria-label={t("createCollectionButton")}
                onClick={() => {
                    setCreateCollectionOpen(true);
                }}
                sx={(theme) => ({
                    width: 36,
                    height: 36,
                    borderRadius: "12px",
                    padding: 0,
                    ...lockerColorSx(theme, {
                        backgroundColor: "fillLight",
                        color: "iconColor",
                    }),
                    "&:hover": {
                        ...lockerColorSx(theme, {
                            backgroundColor: "fillDark",
                        }),
                    },
                })}
            >
                <HugeiconsIcon
                    icon={PlusSignIcon}
                    size={18}
                    strokeWidth={1.5}
                />
            </IconButton>
        </Tooltip>
    ) : undefined;

    return (
        <Stack
            direction="row"
            sx={{ flex: 1, minHeight: 0, overflow: "hidden", height: "100%" }}
        >
            <CollectionsPanel
                open={collectionsPanelOpen}
                onClose={() => onCloseCollectionsPanel?.()}
                collections={displayCollections}
                selectedCollectionID={selectedCollectionID}
                onSelectCollection={(collectionID) => {
                    setSelectedItemID(null);
                    onSelectCollection(collectionID);
                }}
                onCreateCollection={
                    onCreateCollection
                        ? () => setCreateCollectionOpen(true)
                        : undefined
                }
                onShareCollection={onShareCollection}
                onLeaveCollection={onLeaveCollection}
                onRenameCollection={setRenameCollection}
                onDeleteCollection={onDeleteCollection}
                filterCollectionIDs={homeSelectedCollectionIDs}
                onToggleFilter={(collectionID) => {
                    if (!isHomeView) onSelectCollection(null);
                    toggleHomeCollection(collectionID);
                }}
                onClearFilter={clearHomeCollectionSelection}
                trashActive={isTrashView}
                onSelectTrash={
                    onSelectTrash &&
                    (() => {
                        setSelectedItemID(null);
                        onSelectTrash();
                    })
                }
            />
            <Stack
                sx={(theme) => ({
                    flex: 1,
                    minWidth: 0,
                    minHeight: 0,
                    overflow: "hidden",
                    borderRadius: "20px",
                    ...lockerIslandSx(theme),
                })}
            >
                <Box
                    sx={(theme) => ({
                        flex: 1,
                        minHeight: 0,
                        overflowY: "auto",
                        overscrollBehavior: "contain",
                        WebkitOverflowScrolling: "touch",
                        scrollbarWidth: "thin",
                        scrollbarColor: `${theme.vars.palette.fill.muted} transparent`,
                        "&::-webkit-scrollbar": { width: 6 },
                        "&::-webkit-scrollbar-track": {
                            background: "transparent",
                        },
                        "&::-webkit-scrollbar-thumb": {
                            borderRadius: "999px",
                            backgroundColor: theme.vars.palette.fill.muted,
                        },
                        "&::-webkit-scrollbar-thumb:hover": {
                            backgroundColor: theme.vars.palette.stroke.muted,
                        },
                        ...lockerColorSx(theme, {
                            backgroundColor: "backgroundBase",
                        }),
                    })}
                >
                    <Box
                        sx={(theme) => ({
                            px: { xs: 2, sm: 3 },
                            pt: isHomeView ? "16px" : { xs: 2, sm: 3 },
                            pb: isTrashView
                                ? 3
                                : "calc(env(safe-area-inset-bottom) + 120px)",
                            ...lockerColorSx(theme, {
                                backgroundColor: "backgroundBase",
                            }),
                        })}
                    >
                        {isHomeView &&
                            (homeItemGroups.length == 0 ? (
                                <ItemsSection
                                    items={homeFilteredItems}
                                    isTrashView={false}
                                    onEditItem={onEditItem}
                                    onDeleteItem={onDeleteItem}
                                    onPermanentlyDelete={onPermanentlyDelete}
                                    onRequestRestore={(item) => {
                                        setRestoreItemID(item.id);
                                    }}
                                    onSelectItem={(item) =>
                                        setSelectedItemID(item.id)
                                    }
                                    currentUserID={currentUserID}
                                    onShareLink={openFileLinkDialog}
                                    selectionMode={selectionMode}
                                    selectedItemIDSet={selectedItemIDSet}
                                    onToggleItemSelection={toggleItemSelection}
                                    onStartSelection={
                                        canBulkSelectVisibleItems
                                            ? startSelectionModeForItem
                                            : undefined
                                    }
                                    emptyState={
                                        <EmptyState
                                            image={
                                                homeSelectedCollectionIDs.length >
                                                0
                                                    ? {
                                                          src: "/images/no-results.svg",
                                                      }
                                                    : undefined
                                            }
                                            title={
                                                homeSelectedCollectionIDs.length >
                                                0
                                                    ? t("noResults")
                                                    : t("homeLockerEmptyTitle")
                                            }
                                            subtitle={
                                                homeSelectedCollectionIDs.length >
                                                0
                                                    ? t(
                                                          "noItemsMatchSelectedFilters",
                                                      )
                                                    : t(
                                                          "homeLockerEmptySubtitle",
                                                      )
                                            }
                                        />
                                    }
                                />
                            ) : (
                                homeItemGroups.map((group) => (
                                    <Box
                                        key={group.type}
                                        component="section"
                                        sx={{ mb: 4 }}
                                    >
                                        <Typography
                                            component="h2"
                                            sx={{
                                                mb: 1.5,
                                                fontSize: 18,
                                                lineHeight: "32px",
                                                fontWeight: 600,
                                            }}
                                        >
                                            {typeDisplayName(group.type)}
                                        </Typography>
                                        <ItemsSection
                                            items={group.items}
                                            isTrashView={false}
                                            onEditItem={onEditItem}
                                            onDeleteItem={onDeleteItem}
                                            onPermanentlyDelete={
                                                onPermanentlyDelete
                                            }
                                            onRequestRestore={(item) => {
                                                setRestoreItemID(item.id);
                                            }}
                                            onSelectItem={(item) =>
                                                setSelectedItemID(item.id)
                                            }
                                            currentUserID={currentUserID}
                                            onShareLink={openFileLinkDialog}
                                            selectionMode={selectionMode}
                                            selectedItemIDSet={
                                                selectedItemIDSet
                                            }
                                            onToggleItemSelection={
                                                toggleItemSelection
                                            }
                                            onStartSelection={
                                                canBulkSelectVisibleItems
                                                    ? startSelectionModeForItem
                                                    : undefined
                                            }
                                            emptyState={
                                                <EmptyState
                                                    image={
                                                        homeSelectedCollectionIDs.length >
                                                        0
                                                            ? {
                                                                  src: "/images/no-results.svg",
                                                              }
                                                            : undefined
                                                    }
                                                    title={
                                                        homeSelectedCollectionIDs.length >
                                                        0
                                                            ? t("noResults")
                                                            : t(
                                                                  "homeLockerEmptyTitle",
                                                              )
                                                    }
                                                    subtitle={
                                                        homeSelectedCollectionIDs.length >
                                                        0
                                                            ? t(
                                                                  "noItemsMatchSelectedFilters",
                                                              )
                                                            : t(
                                                                  "homeLockerEmptySubtitle",
                                                              )
                                                    }
                                                />
                                            }
                                        />
                                    </Box>
                                ))
                            ))}

                        {!isHomeView && isCollectionsView && (
                            <>
                                <SectionHeader
                                    title={t("collections")}
                                    countLabel={t("lockerCollectionsCount", {
                                        count: displayCollections.length,
                                    })}
                                    onBack={onNavigateBack}
                                    action={createCollectionAction}
                                />

                                {displayCollections.length > 0 ? (
                                    <Box sx={{ mt: 1.25 }}>
                                        <CollectionGrid
                                            collections={displayCollections}
                                            onSelectCollection={
                                                onSelectCollection
                                            }
                                            onShareCollection={
                                                onShareCollection
                                            }
                                            onLeaveCollection={
                                                onLeaveCollection
                                            }
                                            onRequestRenameCollection={(
                                                collection,
                                            ) => {
                                                setRenameCollection(collection);
                                            }}
                                            onDeleteCollection={
                                                onDeleteCollection
                                            }
                                        />
                                    </Box>
                                ) : (
                                    <EmptyState
                                        image={{
                                            src: "/images/empty_state.png",
                                        }}
                                        title={t("noCollections")}
                                    />
                                )}
                            </>
                        )}

                        {!isHomeView && !isCollectionsView && (
                            <>
                                <SectionHeader
                                    title={
                                        isTrashView
                                            ? t("trash")
                                            : (selectedCollection?.name ??
                                              t("allItems"))
                                    }
                                    countLabel={
                                        isTrashView && sortedItems.length === 0
                                            ? undefined
                                            : t("lockerItemsCount", {
                                                  count: sortedItems.length,
                                              })
                                    }
                                    onBack={onNavigateBack}
                                    action={
                                        <Stack
                                            direction="row"
                                            sx={{
                                                alignItems: "center",
                                                gap: 1,
                                            }}
                                        >
                                            {isTrashView &&
                                                sortedItems.length > 0 &&
                                                onEmptyTrash && (
                                                    <Tooltip
                                                        title={t("empty_trash")}
                                                    >
                                                        <IconButton
                                                            aria-label={t(
                                                                "empty_trash",
                                                            )}
                                                            onClick={
                                                                onEmptyTrash
                                                            }
                                                            sx={(theme) => ({
                                                                width: 36,
                                                                height: 36,
                                                                borderRadius:
                                                                    "12px",
                                                                padding: 0,
                                                                ...lockerColorSx(
                                                                    theme,
                                                                    {
                                                                        backgroundColor:
                                                                            "fillLight",
                                                                        color: "warning",
                                                                    },
                                                                ),
                                                                "&:hover": {
                                                                    ...lockerColorSx(
                                                                        theme,
                                                                        {
                                                                            backgroundColor:
                                                                                "fillDark",
                                                                        },
                                                                    ),
                                                                },
                                                            })}
                                                        >
                                                            <HugeiconsIcon
                                                                icon={
                                                                    Delete02Icon
                                                                }
                                                                size={18}
                                                                strokeWidth={
                                                                    1.5
                                                                }
                                                            />
                                                        </IconButton>
                                                    </Tooltip>
                                                )}
                                            {selectedCollection &&
                                                canShareSelectedCollection &&
                                                onShareCollection && (
                                                    <Tooltip
                                                        title={t("sharedWith")}
                                                    >
                                                        <IconButton
                                                            color="secondary"
                                                            onClick={() =>
                                                                onShareCollection(
                                                                    selectedCollection,
                                                                )
                                                            }
                                                            sx={{
                                                                color: "text.muted",
                                                            }}
                                                        >
                                                            <ShareOutlinedIcon />
                                                        </IconButton>
                                                    </Tooltip>
                                                )}
                                            {(canEditSelectedCollection ||
                                                canLeaveSelectedCollection) && (
                                                <CollectionHeaderMenu
                                                    onShare={
                                                        canShareSelectedCollection &&
                                                        onShareCollection
                                                            ? handleShareSelectedCollection
                                                            : undefined
                                                    }
                                                    onRename={
                                                        canEditSelectedCollection &&
                                                        onRenameCollection
                                                            ? () => {
                                                                  setRenameCollection(
                                                                      selectedCollection,
                                                                  );
                                                              }
                                                            : undefined
                                                    }
                                                    onDelete={
                                                        canEditSelectedCollection &&
                                                        onDeleteCollection
                                                            ? () =>
                                                                  onDeleteCollection(
                                                                      selectedCollection.id,
                                                                  )
                                                            : undefined
                                                    }
                                                    onLeave={
                                                        onLeaveCollection &&
                                                        canLeaveSelectedCollection
                                                            ? () =>
                                                                  onLeaveCollection(
                                                                      selectedCollection,
                                                                  )
                                                            : undefined
                                                    }
                                                />
                                            )}
                                        </Stack>
                                    }
                                />

                                <ItemsSection
                                    items={sortedItems}
                                    isTrashView={isTrashView}
                                    onEditItem={onEditItem}
                                    onDeleteItem={onDeleteItem}
                                    onPermanentlyDelete={onPermanentlyDelete}
                                    onRequestRestore={(item) => {
                                        setRestoreItemID(item.id);
                                    }}
                                    onSelectItem={(item) =>
                                        setSelectedItemID(item.id)
                                    }
                                    currentUserID={currentUserID}
                                    onShareLink={
                                        isTrashView
                                            ? undefined
                                            : openFileLinkDialog
                                    }
                                    selectionMode={selectionMode}
                                    selectedItemIDSet={selectedItemIDSet}
                                    onToggleItemSelection={toggleItemSelection}
                                    onStartSelection={
                                        canBulkSelectVisibleItems
                                            ? startSelectionModeForItem
                                            : undefined
                                    }
                                    emptyState={
                                        isTrashView ? (
                                            <EmptyState
                                                image={{
                                                    src: "/images/empty_state.png",
                                                }}
                                                title={t("yourTrashIsEmpty")}
                                            />
                                        ) : (
                                            <EmptyState
                                                title={t(
                                                    "collectionEmptyStateTitle",
                                                )}
                                                subtitle={t(
                                                    "collectionEmptyStateSubtitle",
                                                )}
                                            />
                                        )
                                    }
                                />
                            </>
                        )}
                    </Box>
                </Box>
            </Stack>

            {selectionMode && canBulkSelectVisibleItems && (
                <SelectionActionBar
                    selectedCount={selectedVisibleItems.length}
                    allSelected={allVisibleItemsSelected}
                    bulkDownloading={bulkDownloading}
                    bulkDownloadProgress={bulkDownloadProgress}
                    canDownload={selectedDownloadableItems.length > 0}
                    canDelete={
                        !!onDeleteItems && selectedVisibleItems.length > 0
                    }
                    onToggleSelectAll={toggleSelectAllVisibleItems}
                    onDownload={downloadSelectedFiles}
                    onDelete={deleteSelectedFiles}
                    onDone={stopSelectionMode}
                />
            )}

            <ItemDetailView
                item={selectedItem}
                collectionNames={selectedItemCollectionNames}
                onClose={() => setSelectedItemID(null)}
                onEdit={
                    onEditItem &&
                    !isTrashView &&
                    selectedItem &&
                    isLockerItemOwner(selectedItem, currentUserID)
                        ? onEditItem
                        : undefined
                }
                onDelete={
                    onDeleteItem &&
                    !isTrashView &&
                    selectedItem &&
                    isLockerItemOwner(selectedItem, currentUserID)
                        ? (item) => {
                              setSelectedItemID(null);
                              onDeleteItem(item);
                          }
                        : undefined
                }
                onDeleteDisabledHint={
                    !isTrashView &&
                    selectedItem &&
                    !isLockerItemOwner(selectedItem, currentUserID)
                        ? t("actionNotSupportedForSharedFiles", { count: 1 })
                        : undefined
                }
                isTrashView={isTrashView}
                onShareLink={
                    !isTrashView &&
                    selectedItem &&
                    canShareLockerFileLink(selectedItem, currentUserID)
                        ? openFileLinkDialog
                        : undefined
                }
            />

            <LockerFileLinkDialog
                open={activeFileLinkItem !== null}
                itemTitle={
                    activeFileLinkItem ? getItemTitle(activeFileLinkItem) : ""
                }
                url={activeFileLink?.url}
                loading={isCreatingFileLink}
                deleting={isDeletingFileLink}
                showShareAction={canNativeShare}
                onClose={closeFileLinkDialog}
                onCopy={() => void copyActiveFileLink()}
                onShare={() => void shareActiveFileLink()}
                onDelete={() => setIsDeleteFileLinkConfirmOpen(true)}
            />

            <LockerConfirmDialog
                open={isDeleteFileLinkConfirmOpen}
                illustration="/images/file_delete_icon.png"
                title={t("deleteShareLinkDialogTitle")}
                body={t("deleteShareLinkConfirmation")}
                confirmLabel={t("delete")}
                loading={isDeletingFileLink}
                onClose={() => {
                    if (!isDeletingFileLink) {
                        setIsDeleteFileLinkConfirmOpen(false);
                    }
                }}
                onConfirm={() => void deleteActiveFileLink()}
            />

            <RestoreItemDialog
                restoreItem={restoreItem}
                restoreCollections={restoreCollections}
                onClose={() => setRestoreItemID(null)}
                onRestoreItem={onRestoreItem}
            />
            <RenameCollectionDialog
                collection={renameCollection}
                onClose={() => setRenameCollection(null)}
                onRenameCollection={onRenameCollection}
            />
            <CreateCollectionDialog
                open={createCollectionOpen}
                onClose={() => setCreateCollectionOpen(false)}
                onCreateCollection={onCreateCollection}
                onSelectCollection={onSelectCollection}
            />
            <Snackbar
                open={feedbackMessage !== null}
                message={feedbackMessage}
                autoHideDuration={2500}
                onClose={() => setFeedbackMessage(null)}
            />
        </Stack>
    );
};

const SectionHeader: React.FC<{
    title: string;
    countLabel?: string;
    action?: React.ReactNode;
    onBack?: () => void;
}> = ({ title, countLabel, action, onBack }) =>
    onBack ? (
        <Stack
            direction="row"
            sx={{ alignItems: "center", gap: 1.5, mt: 1, mb: 2.25 }}
        >
            <IconButton
                aria-label="Back"
                onClick={onBack}
                sx={(theme) => ({
                    width: 36,
                    height: 36,
                    flexShrink: 0,
                    borderRadius: "12px",
                    padding: 0,
                    ...lockerColorSx(theme, {
                        color: "iconColor",
                        backgroundColor: "fillLight",
                    }),
                    "&:hover": {
                        ...lockerColorSx(theme, {
                            backgroundColor: "fillHover",
                        }),
                    },
                })}
            >
                <ArrowBackRoundedIcon sx={{ fontSize: 18 }} />
            </IconButton>
            <Box sx={{ flex: 1, minWidth: 0 }}>
                <Typography
                    noWrap
                    sx={{ ...lockerTextDisplay2Sx, minWidth: 0 }}
                >
                    {title}
                </Typography>
                {countLabel && (
                    <Typography
                        sx={(theme) => ({
                            ...lockerTextMiniSx,
                            mt: 0.25,
                            ...lockerColorSx(theme, { color: "textLight" }),
                        })}
                    >
                        {countLabel}
                    </Typography>
                )}
            </Box>
            {action}
        </Stack>
    ) : (
        <Stack
            direction="row"
            sx={{
                alignItems: "center",
                justifyContent: "space-between",
                gap: 2,
                mt: 1,
                mb: 2.25,
            }}
        >
            <Box sx={{ minWidth: 0 }}>
                <Typography
                    variant="h3"
                    sx={{ fontWeight: "bold", minWidth: 0 }}
                >
                    {title}
                </Typography>
                {countLabel && (
                    <Typography
                        variant="small"
                        sx={{ color: "text.muted", mt: 1 }}
                    >
                        {countLabel}
                    </Typography>
                )}
            </Box>
            {action}
        </Stack>
    );

const EmptyState: React.FC<{
    title: string;
    subtitle?: string;
    image?: { src: string; alt?: string };
}> = ({ title, subtitle, image }) => (
    <Box
        sx={{
            textAlign: "center",
            py: 6,
            minHeight: "calc(100dvh - 320px)",
            display: "flex",
            flexDirection: "column",
            alignItems: "center",
            justifyContent: "center",
        }}
    >
        {image && (
            <img
                src={image.src}
                alt={image.alt ?? ""}
                style={{
                    height: 180,
                    width: "auto",
                    display: "block",
                    margin: "0 auto",
                }}
            />
        )}
        {image ? (
            <Typography
                sx={{
                    ...lockerTextLargeSx,
                    fontSize: 22,
                    lineHeight: "28px",
                    mt: 3,
                    mb: 0.75,
                }}
            >
                {title}
            </Typography>
        ) : (
            <Typography variant="h4" sx={{ mb: 0.5 }}>
                {title}
            </Typography>
        )}
        {subtitle && (
            <Typography variant="body" sx={{ color: "text.muted" }}>
                {subtitle}
            </Typography>
        )}
    </Box>
);
