import type { FileListHeaderOrFooter } from "@/components/FileList";
import { AlbumContentHeader } from "@/components/collections/AlbumContentHeader";
import { AlbumSlideshow } from "@/components/collections/AlbumSlideshow";
import { CollectionMap } from "@/components/collections/CollectionMap";
import {
    EditAlbumDetailsDialog,
    type AlbumDetails,
} from "@/components/collections/EditAlbumDetailsDialog";
import { GalleryEmptyState } from "@/components/gallery";
import { AlbumsOverview } from "@/components/gallery/sections/albums/AlbumsOverview";
import { useAlbumNavigationData } from "@/components/gallery/sections/albums/use-album-navigation-data";
import { useGallerySlideshow } from "@/components/gallery/sections/albums/use-gallery-slideshow";
import { albumFilters, visibleAlbumFilters } from "@/utils/album-filters";
import { useModalVisibility } from "ente-base/components/utils/modal";
import {
    isSaveCancelled,
    isSaveComplete,
} from "ente-gallery/components/utils/save-groups";
import { ItemVisibility } from "ente-media/file-metadata";
import {
    canAddFilesToCollection,
    renameCollection,
    updateCollectionDetails,
} from "ente-new/photos/services/collection";
import {
    PseudoCollectionID,
    type CollectionSummary,
} from "ente-new/photos/services/collection-summary";

import { uploadManager } from "@/services/upload-manager";
import dynamic from "next/dynamic";
import { useCallback, useEffect, useMemo, useState } from "react";
import { albumFiles, albumView } from "./album-files";

import { CreateAlbumDialog } from "@/components/collections/CreateAlbumDialog";
import { GalleryMedia } from "../../media/GalleryMedia";
import { GallerySectionLayout } from "../../navigation/GallerySectionLayout";
import { usePhotosNavigation } from "../../navigation/PhotosNavigationContext";
import type { GallerySectionProps } from "../types";
import { AlbumsNavigation } from "./AlbumsNavigation";
import { GalleryLoadingSkeleton } from "./GalleryLoadingSkeleton";

const PhotobookDialog = dynamic(
    () => import("@/components/collections/PhotobookDialog"),
    { ssr: false },
);

const emptyAlbums: CollectionSummary[] = [];

export const AlbumsSection = ({
    library,
    operations,
    navigation,
    preferences,
    presentation,
}: GallerySectionProps) => {
    const state = library;
    const {
        user,
        hiddenFileIDs,
        tempDeletedFileIDs,
        tempHiddenFileIDs,
        favoriteFileIDs,
        fileNormalCollectionIDs,
        collectionNameByID,
    } = library;
    const {
        onRemotePull: remotePull,
        onRemoteFilesPull: remoteFilesPull,
        onAddSaveGroup,
        setBlockingLoad,
        onMarkTempDeleted: handleMarkTempDeleted,
        onAddFileToCollection: handleAddSingleFileToCollection,
        onVisualFeedback: handleVisualFeedback,
    } = operations;
    const { selectedPlace, placeSelectionRevision } = navigation;
    const isMapView = !!navigation.destination.collectionMap;
    const isInSearchMode = navigation.overlay?.section === "search";
    const {
        albumFilter,
        setAlbumFilter,
        albumSearchQuery,
        collectionsSortBy,
        onChangeCollectionsSortBy,
        albumExpansion,
        albumOpenedFromOverview,
        setAlbumSearchQuery,
    } = preferences;
    const view = useMemo(
        () => albumView(library, navigation.destination),
        [library, navigation.destination],
    );
    const filteredFiles = useMemo(
        () => albumFiles(library, view),
        [library, view],
    );
    const albumMode =
        view.type == "hidden-albums"
            ? "hidden-albums"
            : view.type == "archive-albums"
              ? "archive-albums"
              : "albums";
    const isAlbumOverview = view.type == "album-overview";
    const overviewFilter = isAlbumOverview ? view.albumFilter : undefined;
    const activeCollectionID =
        view.type == "albums" ||
        view.type == "hidden-albums" ||
        view.type == "archive-albums"
            ? view.activeCollectionSummaryID
            : undefined;
    const isEmptyGallery =
        activeCollectionID === PseudoCollectionID.all &&
        !library.collectionFiles.length;
    const activeCollection =
        view.type == "albums" ||
        view.type == "hidden-albums" ||
        view.type == "archive-albums"
            ? view.activeCollection
            : undefined;
    const activeCollectionSummary =
        view.type == "albums" ||
        view.type == "hidden-albums" ||
        view.type == "archive-albums"
            ? view.activeCollectionSummary
            : undefined;
    const { onUpload } = operations;
    const handleAddPhotos = useCallback(
        () => onUpload("upload", activeCollection),
        [onUpload, activeCollection],
    );
    const canAddPhotos =
        !library.isFirstLoad &&
        user &&
        (activeCollection?.type == "album" ||
            activeCollection?.type == "folder") &&
        canAddFilesToCollection(activeCollection, user.id);
    const [fileListHeader, setFileListHeader] =
        useState<FileListHeaderOrFooter>();
    const {
        show: showEditAlbumDetails,
        props: editAlbumDetailsVisibilityProps,
    } = useModalVisibility();
    const createAlbum = useModalVisibility();
    const [createFromOverview, setCreateFromOverview] = useState(false);
    const { selectCollection, showAlbumOverview, openOverviewAlbum } =
        usePhotosNavigation();
    const sectionCollectionSummaries =
        albumMode == "hidden-albums"
            ? library.hiddenCollectionSummaries
            : albumMode == "archive-albums"
              ? library.archivedCollectionSummaries
              : library.normalCollectionSummaries;
    const useRegularAlbumsNavigation =
        albumMode != "albums" &&
        ![...sectionCollectionSummaries.values()].some(
            ({ id, attributes }) =>
                id != PseudoCollectionID.archiveItems &&
                id != PseudoCollectionID.hiddenItems &&
                id != library.uncategorizedCollectionSummaryID &&
                !attributes.has("hideFromCollectionBar"),
        );
    const navigationMode = useRegularAlbumsNavigation ? "albums" : albumMode;
    const {
        sidebarCollectionSummaries,
        overviewAlbums,
        visibleAlbumFilters: sidebarAlbumFilters,
    } = useAlbumNavigationData({
        mode: navigationMode,
        collectionsSortBy,
        collectionSummaries: useRegularAlbumsNavigation
            ? library.normalCollectionSummaries
            : sectionCollectionSummaries,
        uncategorizedCollectionSummaryID:
            library.uncategorizedCollectionSummaryID,
        albumFilter,
        albumSearchQuery,
    });
    const sectionAlbums = useRegularAlbumsNavigation
        ? emptyAlbums
        : sidebarCollectionSummaries;
    useEffect(() => {
        const available = visibleAlbumFilters([
            ...library.normalCollectionSummaries.values(),
        ]);
        if (!available.some(({ value }) => value == albumFilter)) {
            setAlbumFilter("ente");
            if (overviewFilter) showAlbumOverview("ente");
        }
    }, [
        library.normalCollectionSummaries,
        albumFilter,
        overviewFilter,
        setAlbumFilter,
        showAlbumOverview,
    ]);
    const isActiveCollectionDownloadInProgress = useCallback(() => {
        const group = operations.saveGroups.find(
            (g) => g.collectionSummaryID === activeCollectionID,
        );
        return !!group && !isSaveComplete(group) && !isSaveCancelled(group);
    }, [operations.saveGroups, activeCollectionID]);
    const activeCollectionFiles = useMemo(() => {
        if (!activeCollection) return [];
        if (albumMode == "hidden-albums" || albumMode == "archive-albums") {
            return filteredFiles;
        }

        return filteredFiles.filter(({ id, magicMetadata }) => {
            const visibility = magicMetadata?.data.visibility;
            const isVisible =
                visibility === undefined ||
                visibility === ItemVisibility.visible;

            return (
                isVisible &&
                !hiddenFileIDs.has(id) &&
                !tempDeletedFileIDs.has(id) &&
                !tempHiddenFileIDs.has(id)
            );
        });
    }, [
        activeCollection,
        albumMode,
        filteredFiles,
        hiddenFileIDs,
        tempDeletedFileIDs,
        tempHiddenFileIDs,
    ]);
    const [photobookURL, setPhotobookURL] = useState<string>();
    const [photobookAlbum, setPhotobookAlbum] =
        useState<typeof import("ente-photobook/album")>();
    useEffect(() => {
        if (activeCollection && !photobookAlbum)
            void import("ente-photobook/album").then(setPhotobookAlbum);
    }, [activeCollection, photobookAlbum]);
    const hasPhotobookPhotos = useMemo(
        () =>
            activeCollection &&
            photobookAlbum &&
            filteredFiles.some((file) => photobookAlbum.albumPhoto(file)),
        [activeCollection, filteredFiles, photobookAlbum],
    );
    const { slideshow, startSlideshow, closeSlideshow } = useGallerySlideshow({
        activeCollection,
        activeCollectionFiles,
        activeCollectionSummary,
        isInSearchMode,
        user,
    });

    const mapFileSource = useMemo(
        () => ({
            collectionFiles: state.collectionFiles,
            favoriteFileIDs,
            hiddenFileIDs,
            archivedFileIDs: state.archivedFileIDs,
            tempDeletedFileIDs,
            tempHiddenFileIDs,
        }),
        [
            favoriteFileIDs,
            hiddenFileIDs,
            state.archivedFileIDs,
            state.collectionFiles,
            tempDeletedFileIDs,
            tempHiddenFileIDs,
        ],
    );
    const handleEditAlbumDetails = useCallback(
        async ({ name, description, coverID }: AlbumDetails) => {
            if (!activeCollection) return;

            let didAttemptWrite = false;
            try {
                if (activeCollection.name != name) {
                    didAttemptWrite = true;
                    await renameCollection(activeCollection, name);
                }
                const descriptionChanged =
                    (
                        activeCollection.pubMagicMetadata?.data.caption ?? ""
                    ).trim() != description;
                if (descriptionChanged || coverID !== undefined) {
                    didAttemptWrite = true;
                    await updateCollectionDetails(activeCollection, {
                        description: descriptionChanged
                            ? description
                            : undefined,
                        coverID,
                    });
                }
            } finally {
                if (didAttemptWrite) {
                    await remotePull({
                        silent: true,
                        source: "update-album-details",
                    });
                }
            }
        },
        [activeCollection, remotePull],
    );

    const collectionMap = activeCollectionSummary && (
        <CollectionMap
            collectionSummary={activeCollectionSummary}
            files={activeCollection ? activeCollectionFiles : filteredFiles}
            selectedPlace={
                activeCollectionID === PseudoCollectionID.all
                    ? selectedPlace
                    : undefined
            }
            placeSelectionRevision={placeSelectionRevision}
            mapFileSource={mapFileSource}
            onRemotePull={remotePull}
            onAddSaveGroup={onAddSaveGroup}
            onMarkTempDeleted={handleMarkTempDeleted}
            onAddFileToCollection={handleAddSingleFileToCollection}
            onRemoteFilesPull={remoteFilesPull}
            onVisualFeedback={handleVisualFeedback}
            fileNormalCollectionIDs={fileNormalCollectionIDs}
            collectionNameByID={collectionNameByID}
            emailByUserID={state.emailByUserID}
        />
    );

    const { setSectionActivity } = operations;
    useEffect(() => {
        setSectionActivity({
            selection: !!slideshow || editAlbumDetailsVisibilityProps.open,
            drop: !!slideshow,
        });
        return () => setSectionActivity({ selection: false, drop: false });
    }, [slideshow, editAlbumDetailsVisibilityProps.open, setSectionActivity]);
    return (
        <GallerySectionLayout
            presentation={presentation}
            fullBleed={isMapView}
            navigation={
                <AlbumsNavigation
                    mode={navigationMode}
                    {...presentation}
                    albumExpansion={albumExpansion}
                    albumFilter={albumFilter}
                    albumSearchQuery={albumSearchQuery}
                    onAlbumSearchQueryChange={setAlbumSearchQuery}
                    collectionSummaries={sidebarCollectionSummaries}
                    visibleAlbumFilters={sidebarAlbumFilters}
                    uncategorizedCollectionSummaryID={
                        library.uncategorizedCollectionSummaryID
                    }
                    activeCollectionID={activeCollectionID}
                    onCreateAlbum={() => {
                        setCreateFromOverview(false);
                        createAlbum.show();
                    }}
                    collectionsSortBy={collectionsSortBy}
                    onChangeCollectionsSortBy={onChangeCollectionsSortBy}
                />
            }
        >
            {isMapView ? (
                collectionMap
            ) : isEmptyGallery ? (
                library.isFirstLoad ? (
                    <GalleryLoadingSkeleton />
                ) : (
                    <GalleryEmptyState
                        isUploadInProgress={uploadManager.isUploadInProgress()}
                        onUpload={operations.onUpload}
                    />
                )
            ) : !library.isFirstLoad && isAlbumOverview ? (
                <AlbumsOverview
                    onRemotePull={remotePull}
                    albums={overviewAlbums}
                    collections={library.collections}
                    title={(
                        albumFilters.find(
                            ({ value }) => value == overviewFilter,
                        ) ?? albumFilters[0]!
                    ).title()}
                    filter={overviewFilter!}
                    searchQuery={albumSearchQuery}
                    sortBy={collectionsSortBy}
                    onCreateAlbum={() => {
                        setCreateFromOverview(true);
                        createAlbum.show();
                    }}
                />
            ) : (
                <GalleryMedia
                    {...{ library, operations, navigation }}
                    header={fileListHeader}
                    suppressEmptyState={
                        (activeCollectionSummary?.type == "hiddenItems" ||
                            activeCollectionSummary?.type == "archiveItems") &&
                        sectionAlbums.length > 0
                    }
                    enableDateScrubber={
                        !library.isFirstLoad &&
                        albumMode === "albums" &&
                        activeCollectionID === PseudoCollectionID.all &&
                        !isInSearchMode
                    }
                    onAddPhotos={canAddPhotos ? handleAddPhotos : undefined}
                    source={{
                        mode: albumMode,
                        modePlus: albumMode,
                        files: filteredFiles,
                        activeCollectionID: activeCollectionID!,
                        activeCollectionSummary,
                        activeCollection,
                        activePersonID: undefined,
                        disableGrouping:
                            activeCollection?.pubMagicMetadata?.data.sortBy ==
                            "fileName",
                    }}
                >
                    {(hasActiveFileSelection) => (
                        <AlbumContentHeader
                            albums={sectionAlbums}
                            user={user!}
                            activeCollection={activeCollection}
                            collectionSummary={activeCollectionSummary}
                            setBlockingLoad={setBlockingLoad}
                            setFileListHeader={setFileListHeader}
                            hasActiveFileSelection={hasActiveFileSelection}
                            isActiveCollectionDownloadInProgress={
                                isActiveCollectionDownloadInProgress
                            }
                            onAddSaveGroup={onAddSaveGroup}
                            showBackToAlbums={
                                (albumMode != "albums" &&
                                    (activeCollectionSummary?.id ?? 0) > 0) ||
                                (albumOpenedFromOverview !== undefined &&
                                    albumOpenedFromOverview.collectionID ===
                                        activeCollectionSummary?.id)
                            }
                            onEditAlbumDetails={showEditAlbumDetails}
                            onCollectionSlideshow={startSlideshow}
                            onCollectionPrint={
                                hasPhotobookPhotos ? setPhotobookURL : undefined
                            }
                            emailByUserID={library.emailByUserID}
                            shareSuggestionEmails={
                                library.shareSuggestionEmails
                            }
                            onRemotePull={remotePull}
                        />
                    )}
                </GalleryMedia>
            )}
            <CreateAlbumDialog
                {...createAlbum.props}
                isHidden={albumMode == "hidden-albums"}
                onRemoteFilesPull={remoteFilesPull}
                onSelectCollectionID={(id) => {
                    if (createFromOverview) openOverviewAlbum(id);
                    else selectCollection(id);
                    presentation.mobileDrawerProps.onClose();
                }}
            />
            {slideshow &&
                slideshow.collectionID === activeCollection?.id &&
                !isInSearchMode && (
                    <AlbumSlideshow
                        files={slideshow.files}
                        title={slideshow.title}
                        onClose={closeSlideshow}
                    />
                )}
            {activeCollection && photobookURL && (
                <PhotobookDialog
                    key={activeCollection.id}
                    collection={activeCollection}
                    files={filteredFiles}
                    appURL={photobookURL}
                    onClose={() => setPhotobookURL(undefined)}
                />
            )}
            {activeCollection && editAlbumDetailsVisibilityProps.open && (
                <EditAlbumDetailsDialog
                    key={activeCollection.id}
                    {...editAlbumDetailsVisibilityProps}
                    collection={activeCollection}
                    files={activeCollectionFiles}
                    initialCoverFile={activeCollectionSummary?.coverFile}
                    onSubmit={handleEditAlbumDetails}
                />
            )}
        </GallerySectionLayout>
    );
};
