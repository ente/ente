import { DeleteCollectionDialog } from "@/components/collections/DeleteCollectionDialog";
import { LockerCollectionShareDrawer } from "@/components/collections/LockerCollectionShareDrawer";
import { CreateItemDialog } from "@/components/create-item/CreateItemDialog";
import { ItemList } from "@/components/items/ItemList";
import { EmptyTrashDialog } from "@/components/locker/EmptyTrashDialog";
import { LockerDragOverlay } from "@/components/locker/LockerDragOverlay";
import { UploadShareDialog } from "@/components/locker/UploadShareDialog";
import { useCollectionActions } from "@/components/locker/use-collection-actions";
import { useItemActions } from "@/components/locker/use-item-actions";
import { useLockerConfirmation } from "@/components/locker/use-locker-confirmation";
import { useLockerData } from "@/components/locker/use-locker-data";
import { useLockerNavigation } from "@/components/locker/use-locker-navigation";
import { useLockerUploads } from "@/components/locker/use-locker-uploads";
import { useTrashActions } from "@/components/locker/use-trash-actions";
import {
    LockerLayout,
    type LockerRailSection,
} from "@/components/LockerLayout";
import { LockerSearchDialog } from "@/components/LockerSearchDialog";
import { LockerSidebar } from "@/components/sidebar/LockerSidebar";
import { LockerConfirmDialog } from "@/components/ui/LockerConfirmDialog";
import { useSetupLockerI18n } from "@/i18n/locker";
import { fetchCollectionSharees } from "@/services/collection-sharing";
import { lockerColorSx, lockerIslandSx } from "@/styles/tokens";
import { PlusSignIcon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Box,
    Button,
    Fab,
    Snackbar,
    Stack,
    Typography,
    useTheme,
} from "@mui/material";
import { LoadingIndicator } from "ente-base/components/loaders";
import { useBaseContext } from "ente-base/context";
import { t } from "i18next";
import { useRouter } from "next/router";
import React, { useCallback, useEffect, useState } from "react";

export const LockerPage: React.FC = () => {
    const { logout, showMiniDialog } = useBaseContext();
    const router = useRouter();
    const isLockerI18nReady = useSetupLockerI18n();
    const [sidebarOpen, setSidebarOpen] = useState(false);
    const [searchOpen, setSearchOpen] = useState(false);
    const [openItemID, setOpenItemID] = useState<number | null>(null);
    const [pendingOpenItemID, setPendingOpenItemID] = useState<number | null>(
        null,
    );
    const theme = useTheme();
    const desktopMediaQuery = `(min-width: ${theme.breakpoints.values.md}px)`;
    const [collectionsPanelOpen, setCollectionsPanelOpen] = useState(
        () =>
            typeof window != "undefined" &&
            window.matchMedia(desktopMediaQuery).matches,
    );

    useEffect(() => {
        const mq = window.matchMedia(desktopMediaQuery);
        const onChange = (e: MediaQueryListEvent) => {
            if (!e.matches) setCollectionsPanelOpen(false);
        };
        mq.addEventListener("change", onChange);
        return () => mq.removeEventListener("change", onChange);
    }, [desktopMediaQuery]);

    useEffect(() => {
        if (sidebarOpen) return;
        const handleKeyDown = (e: KeyboardEvent) => {
            if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() == "k") {
                e.preventDefault();
                setSearchOpen(true);
            }
        };
        document.addEventListener("keydown", handleKeyDown);
        return () => document.removeEventListener("keydown", handleKeyDown);
    }, [sidebarOpen]);
    const [toast, setToast] = useState<string | null>(null);

    const closeSidebar = useCallback(() => {
        setSidebarOpen(false);
    }, []);

    const {
        handleNavigateBack,
        handleSelectCollection,
        handleSelectCollections,
        handleSelectTrash,
        isCollectionRoutePending,
        isCollectionsView,
        isHomeView,
        isTrashView,
        navigateHome,
        selectedCollectionID,
    } = useLockerNavigation({ router, onAfterNavigate: closeSidebar });

    useEffect(() => {
        if (
            selectedCollectionID !== null &&
            !window.matchMedia(desktopMediaQuery).matches
        )
            setCollectionsPanelOpen(false);
    }, [selectedCollectionID, desktopMediaQuery]);

    const {
        collections,
        ensureUploadLimitState,
        hasFetched,
        initialLoadError,
        masterKey,
        refreshCollections,
        refreshData,
        removeCollectionFromState,
        trashItems,
        trashLastUpdatedAt,
        userDetails,
        warmContacts,
    } = useLockerData({ router, logout, showMiniDialog });

    const {
        confirmDialog,
        visibleConfirmDialog,
        closeConfirmDialog,
        handleConfirmDialogConfirm,
        requestConfirmation,
    } = useLockerConfirmation();

    const {
        editItem,
        setEditItem,
        handleCreateItem,
        handleUpdateItem,
        handleDeleteItem,
        handleDeleteItems,
        handleEditItem,
    } = useItemActions({
        collections,
        masterKey,
        selectedCollectionID,
        refreshData,
        setToast,
        requestConfirmation,
    });

    const {
        deleteCollectionDialog,
        visibleDeleteCollectionDialog,
        setDeleteCollectionDialog,
        shareCollectionID,
        setShareCollectionID,
        handleCreateCollection,
        createUploadCollection,
        handleRenameCollection,
        handleDeleteCollection,
        handleConfirmDeleteCollection,
        handleOpenShareCollection,
        handleShareCollection,
        handleUnshareCollection,
        handleLeaveCollection,
    } = useCollectionActions({
        collections,
        masterKey,
        selectedCollectionID,
        routerPathname: router.pathname,
        navigateHome,
        removeCollectionFromState,
        refreshData,
        setToast,
        requestConfirmation,
    });

    const {
        createDialogOpen,
        prefilledUploadItems,
        isDragActive,
        handleCreateDialogClose,
        openCreateDialog,
        handleUploadFileWithProgress,
        handleUploadsFinished,
        handleUploadItemComplete,
        handleDragEnter,
        handleDragOver,
        handleDragLeave,
        handleDrop,
        uploadedFileIDs,
        dismissUploadSharing,
    } = useLockerUploads({
        masterKey,
        ensureUploadLimitState,
        refreshData,
        setToast,
    });

    const {
        emptyTrashDialog,
        visibleEmptyTrashDialog,
        setEmptyTrashDialog,
        handlePermanentlyDelete,
        handleRestoreItem,
        handleEmptyTrash,
        handleConfirmEmptyTrash,
    } = useTrashActions({
        refreshData,
        requestConfirmation,
        setToast,
        trashLastUpdatedAt,
    });

    const activeSection: LockerRailSection = isHomeView
        ? "home"
        : "collections";

    const handleSelectSection = (section: LockerRailSection) => {
        switch (section) {
            case "home":
                setCollectionsPanelOpen(false);
                navigateHome();
                break;
            case "collections":
                if (isCollectionsView) {
                    setCollectionsPanelOpen((open) => !open);
                } else {
                    setCollectionsPanelOpen(true);
                    handleSelectCollections();
                }
                break;
        }
    };

    useEffect(() => {
        if (pendingOpenItemID === null || !isHomeView) return;
        setOpenItemID(pendingOpenItemID);
        setPendingOpenItemID(null);
    }, [pendingOpenItemID, isHomeView]);

    const sharedCollection =
        shareCollectionID === null
            ? null
            : (collections.find(
                  (collection) => collection.id === shareCollectionID,
              ) ?? null);
    const isViewLoading =
        !hasFetched || !isLockerI18nReady || isCollectionRoutePending;

    if (isViewLoading) {
        return <LoadingIndicator />;
    }

    if (initialLoadError && collections.length === 0) {
        return (
            <LockerLayout
                activeSection={activeSection}
                onSelectSection={handleSelectSection}
                onOpenSettings={() => setSidebarOpen(true)}
            >
                <Box
                    sx={(theme) => ({
                        flex: 1,
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "center",
                        px: 3,
                        borderRadius: "20px",
                        ...lockerIslandSx(theme),
                    })}
                >
                    <Stack
                        sx={{
                            width: "100%",
                            maxWidth: 480,
                            gap: 1.5,
                            alignItems: "center",
                            textAlign: "center",
                        }}
                    >
                        <Typography variant="h3">{t("error")}</Typography>
                        <Typography variant="body" sx={{ color: "text.muted" }}>
                            {initialLoadError}
                        </Typography>
                        <Button
                            variant="contained"
                            onClick={() => router.reload()}
                        >
                            {t("retry")}
                        </Button>
                    </Stack>
                </Box>
            </LockerLayout>
        );
    }

    return (
        <LockerLayout
            activeSection={activeSection}
            onSelectSection={handleSelectSection}
            onOpenSettings={() => setSidebarOpen(true)}
            onOpenSearch={() => setSearchOpen(true)}
            containerProps={{
                onDragEnter: handleDragEnter,
                onDragOver: handleDragOver,
                onDragLeave: handleDragLeave,
                onDrop: (event) => void handleDrop(event),
            }}
        >
            <Box
                sx={{
                    flex: 1,
                    minWidth: 0,
                    minHeight: 0,
                    display: "flex",
                    overflow: "hidden",
                }}
            >
                <ItemList
                    collections={collections}
                    trashItems={isTrashView ? trashItems : undefined}
                    isTrashView={isTrashView}
                    isCollectionsView={isCollectionsView}
                    selectedCollectionID={selectedCollectionID}
                    onSelectCollection={handleSelectCollection}
                    onEditItem={handleEditItem}
                    onDeleteItem={handleDeleteItem}
                    onDeleteItems={handleDeleteItems}
                    onPermanentlyDelete={handlePermanentlyDelete}
                    onRestoreItem={handleRestoreItem}
                    onEmptyTrash={handleEmptyTrash}
                    onRenameCollection={handleRenameCollection}
                    onDeleteCollection={handleDeleteCollection}
                    onCreateCollection={handleCreateCollection}
                    onShareCollection={handleOpenShareCollection}
                    onLeaveCollection={handleLeaveCollection}
                    openItemID={openItemID}
                    onOpenItemHandled={() => setOpenItemID(null)}
                    onNavigateBack={handleNavigateBack}
                    collectionsPanelOpen={collectionsPanelOpen}
                    onSelectTrash={handleSelectTrash}
                    onCloseCollectionsPanel={() =>
                        setCollectionsPanelOpen(false)
                    }
                />
            </Box>
            <LockerSearchDialog
                open={searchOpen}
                onClose={() => setSearchOpen(false)}
                collections={collections}
                onSelectItem={(item) => {
                    const inCurrentView =
                        !isTrashView &&
                        !isCollectionsView &&
                        (selectedCollectionID === null ||
                            item.collectionIDs.includes(selectedCollectionID));
                    if (inCurrentView) {
                        setOpenItemID(item.id);
                    } else {
                        setPendingOpenItemID(item.id);
                        navigateHome();
                    }
                }}
                onSelectCollection={handleSelectCollection}
            />
            <LockerSidebar
                open={sidebarOpen}
                onClose={closeSidebar}
                collections={collections}
                userDetails={userDetails}
            />
            <LockerCollectionShareDrawer
                open={shareCollectionID !== null}
                collection={sharedCollection}
                onClose={() => setShareCollectionID(null)}
                onShareCollection={handleShareCollection}
                onUnshareCollection={handleUnshareCollection}
                onLeaveCollection={handleLeaveCollection}
                onRefreshSharees={fetchCollectionSharees}
                warmContacts={warmContacts}
            />
            <LockerConfirmDialog
                open={confirmDialog !== null}
                illustration={visibleConfirmDialog?.illustration ?? ""}
                title={visibleConfirmDialog?.title ?? ""}
                body={visibleConfirmDialog?.body}
                confirmLabel={visibleConfirmDialog?.confirmLabel ?? ""}
                tone={visibleConfirmDialog?.tone}
                loading={visibleConfirmDialog?.loading}
                error={visibleConfirmDialog?.error}
                onClose={closeConfirmDialog}
                onConfirm={handleConfirmDialogConfirm}
            />
            <EmptyTrashDialog
                dialogState={emptyTrashDialog}
                visibleDialogState={visibleEmptyTrashDialog}
                onClose={() => setEmptyTrashDialog(null)}
                onConfirm={handleConfirmEmptyTrash}
            />
            <DeleteCollectionDialog
                dialogState={deleteCollectionDialog}
                visibleDialogState={visibleDeleteCollectionDialog}
                onClose={() => setDeleteCollectionDialog(null)}
                onConfirm={handleConfirmDeleteCollection}
                onToggleDeleteFromEverywhere={(checked) =>
                    setDeleteCollectionDialog((current) =>
                        current
                            ? { ...current, deleteFromEverywhere: checked }
                            : current,
                    )
                }
            />

            {!isTrashView && (
                <Fab
                    color="primary"
                    aria-label={t("saveToLocker")}
                    onClick={openCreateDialog}
                    sx={(theme) => ({
                        position: "fixed",
                        right: {
                            xs: "calc(24px + env(safe-area-inset-right, 0px))",
                            sm: "calc(31px + env(safe-area-inset-right, 0px))",
                        },
                        bottom: {
                            xs: "calc(24px + env(safe-area-inset-bottom, 0px))",
                            sm: "calc(31px + env(safe-area-inset-bottom, 0px))",
                        },
                        width: 56,
                        height: 56,
                        minHeight: 56,
                        ...lockerColorSx(theme, {
                            color: "specialWhite",
                            backgroundColor: "primary",
                        }),
                        boxShadow: "0px 8px 16px rgba(0, 0, 0, 0.08)",
                        zIndex: 1200,
                        "&:hover": {
                            ...lockerColorSx(theme, {
                                backgroundColor: "primaryDark",
                            }),
                            boxShadow: "0px 12px 24px rgba(0, 0, 0, 0.14)",
                        },
                    })}
                >
                    <HugeiconsIcon
                        icon={PlusSignIcon}
                        size={24}
                        strokeWidth={1.5}
                    />
                </Fab>
            )}

            <CreateItemDialog
                open={createDialogOpen}
                onClose={handleCreateDialogClose}
                collections={collections}
                onSave={handleCreateItem}
                onUploadProgress={handleUploadFileWithProgress}
                onUploadItemComplete={handleUploadItemComplete}
                onUploadsFinished={handleUploadsFinished}
                onCreateCollection={handleCreateCollection}
                onCreateUploadCollection={createUploadCollection}
                onRefreshUploadCollections={refreshCollections}
                onEnsureUploadLimitState={ensureUploadLimitState}
                defaultCollectionID={selectedCollectionID}
                initialItems={prefilledUploadItems}
                userDetails={userDetails}
            />

            <UploadShareDialog
                open={!createDialogOpen && uploadedFileIDs.length > 0}
                fileIDs={uploadedFileIDs}
                collections={collections}
                onClose={dismissUploadSharing}
                refreshData={refreshData}
                setFeedbackMessage={setToast}
            />

            {editItem && (
                <CreateItemDialog
                    open={!!editItem}
                    onClose={() => setEditItem(null)}
                    collections={collections}
                    onSave={handleUpdateItem}
                    onCreateCollection={handleCreateCollection}
                    editItem={editItem}
                    userDetails={userDetails}
                />
            )}

            <Snackbar
                open={toast !== null}
                message={toast}
                autoHideDuration={3000}
                onClose={(_event, reason) => {
                    if (reason === "clickaway") {
                        return;
                    }
                    setToast(null);
                }}
            />
            {isDragActive && <LockerDragOverlay />}
        </LockerLayout>
    );
};
