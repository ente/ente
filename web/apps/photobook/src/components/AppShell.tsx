import EditPage from "@/components/EditPage";
import ResultsPage from "@/components/ResultsPage";
import { useBook, useBookSelector } from "@/context/book";
import { usePhotoImport } from "@/hooks/usePhotoImport";
import { imageFileAccept, isSupportedImage } from "@/lib/imageFormats";
import { MAX_AUTO_LAYOUT_PHOTOS } from "@/lib/photoPlacement";
import { getPrintBinding, PRINT_BINDINGS } from "@/lib/printProducts";
import { popupShadow, uiColors } from "@/theme/colors";
import {
    Alert,
    Backdrop,
    Box,
    CircularProgress,
    Snackbar,
    Typography,
    useMediaQuery,
} from "@mui/material";
import {
    useCallback,
    useEffect,
    useLayoutEffect,
    useRef,
    useState,
} from "react";
import type { SidebarTab, SidebarTabsState } from "./BookSidebar";
import DeliveryCheckDialog from "./DeliveryCheckDialog";
import { MOBILE_QUERY } from "./editorLayout";
import ImportProgress from "./ImportProgress";
import PhotoChoiceDialog from "./PhotoChoiceDialog";

export default function AppShell() {
    const mobile = useMediaQuery(MOBILE_QUERY, { noSsr: true });
    const hasPlacedPhotos = useBookSelector((state) =>
        state.book.pages.some((page) =>
            page.slots.some((slot) => slot.photoId),
        ),
    );
    const isLargeAlbum = useBookSelector(
        (state) => state.photos.length > MAX_AUTO_LAYOUT_PHOTOS,
    );
    const [sidebarOpen, setSidebarOpen] = useState(!mobile);
    const [sidebarTab, setSidebarTab] = useState<SidebarTab>(
        hasPlacedPhotos && !isLargeAlbum ? "pages" : "photos",
    );
    const sidebarScrollPositions = useRef({ pages: 0, photos: 0 });
    const sidebarTabsState = useRef<SidebarTabsState["current"]>(null);
    const toggleSidebar = useCallback(
        () => setSidebarOpen((open) => !open),
        [],
    );
    const openSidebar = useCallback(() => setSidebarOpen(true), []);
    const {
        appView,
        setAppView,
        loading,
        importNotice,
        clearImportNotice,
        spreadPageNotice,
        clearSpreadPageNotice,
        book,
        addPhotos,
        processingPhotos,
        processingProgress,
        setDeliveryDestination,
    } = useBook(
        "appView",
        "setAppView",
        "loading",
        "importNotice",
        "clearImportNotice",
        "spreadPageNotice",
        "clearSpreadPageNotice",
        "book",
        "addPhotos",
        "processingPhotos",
        "processingProgress",
        "setDeliveryDestination",
    );
    const showPreview = mobile || appView === "results";
    const handleEdit = useCallback(() => {
        if (sidebarOpen) setSidebarTab("pages");
        setAppView("edit");
    }, [sidebarOpen, setAppView]);
    useLayoutEffect(() => {
        setSidebarOpen(!showPreview);
    }, [showPreview]);
    const {
        importActive,
        importCompleted,
        clearImportCompleted,
        deliveryCheckPending,
        dismissDeliveryCheck,
        skippedPhotoCount,
        setSkippedPhotoCount,
    } = usePhotoImport();
    const [deliveryCheckOpen, setDeliveryCheckOpen] = useState(false);
    useEffect(() => {
        if (importActive || skippedPhotoCount > 0 || !deliveryCheckPending) {
            setDeliveryCheckOpen(false);
            return;
        }
        const timeout = window.setTimeout(
            () => setDeliveryCheckOpen(true),
            8000,
        );
        return () => window.clearTimeout(timeout);
    }, [importActive, skippedPhotoCount, deliveryCheckPending]);
    const showPhotoChoice =
        !importActive &&
        skippedPhotoCount === 0 &&
        importCompleted &&
        isLargeAlbum &&
        !mobile;
    useEffect(() => {
        if (importActive) {
            sidebarScrollPositions.current = { pages: 0, photos: 0 };
            setSidebarOpen(true);
        }
        if (importCompleted) {
            setSidebarTab(
                hasPlacedPhotos && !isLargeAlbum ? "pages" : "photos",
            );
            if (!importActive && (!isLargeAlbum || mobile))
                clearImportCompleted();
        }
    }, [
        importActive,
        importCompleted,
        clearImportCompleted,
        hasPlacedPhotos,
        isLargeAlbum,
        mobile,
    ]);
    const [photoImportError, setPhotoImportError] = useState<string | null>(
        null,
    );
    const [showPhotoImportProgress, setShowPhotoImportProgress] =
        useState(false);
    const pagePhotoImportBusy =
        !importActive && processingPhotos && book.pages.length > 0;

    useEffect(() => {
        if (!pagePhotoImportBusy) {
            setShowPhotoImportProgress(false);
            return;
        }
        const timeout = window.setTimeout(
            () => setShowPhotoImportProgress(true),
            300,
        );
        return () => window.clearTimeout(timeout);
    }, [pagePhotoImportBusy]);

    const photoInputRef = useRef<HTMLInputElement>(null);

    const handleAddPhotos = useCallback(() => {
        if (processingPhotos) return;
        setPhotoImportError(null);
        photoInputRef.current?.click();
    }, [processingPhotos]);

    if (loading) {
        return (
            <Box
                sx={{
                    minHeight: "100vh",
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "center",
                }}
            >
                <CircularProgress sx={{ color: "#08C225" }} />
            </Box>
        );
    }

    return (
        <>
            {importActive ? (
                <ImportProgress />
            ) : (
                <Box data-workspace-view={showPreview ? "results" : "edit"}>
                    {showPreview ? (
                        <ResultsPage
                            onEdit={handleEdit}
                            sidebarOpen={sidebarOpen}
                            sidebarScrollPositions={sidebarScrollPositions}
                            sidebarTabsState={sidebarTabsState}
                            onToggleSidebar={toggleSidebar}
                            onAddPhotos={handleAddPhotos}
                        />
                    ) : (
                        <EditPage
                            sidebarOpen={sidebarOpen}
                            sidebarTab={sidebarTab}
                            sidebarScrollPositions={sidebarScrollPositions}
                            sidebarTabsState={sidebarTabsState}
                            onSidebarTabChange={setSidebarTab}
                            onToggleSidebar={toggleSidebar}
                            onAddPhotos={handleAddPhotos}
                        />
                    )}
                </Box>
            )}
            <input
                ref={photoInputRef}
                type="file"
                accept={imageFileAccept}
                multiple
                style={{ display: "none" }}
                onChange={async (event) => {
                    const files = Array.from(event.currentTarget.files ?? []);
                    event.currentTarget.value = "";
                    if (files.length === 0) return;
                    const supported = files.filter((file) =>
                        isSupportedImage(file.name, file.type),
                    );
                    const skipped = files.length - supported.length;
                    setSkippedPhotoCount(0);
                    if (supported.length === 0) {
                        setSkippedPhotoCount(skipped);
                        return;
                    }
                    setSidebarTab("photos");
                    openSidebar();
                    try {
                        await addPhotos(supported, {
                            replace: book.pages.length === 0,
                            destination: { kind: "gallery" },
                        });
                        setSkippedPhotoCount(skipped);
                    } catch (error) {
                        setPhotoImportError(
                            error instanceof Error
                                ? error.message
                                : "Couldn't add these photos. Please try again.",
                        );
                    }
                }}
            />
            <Backdrop
                open={pagePhotoImportBusy}
                invisible={!showPhotoImportProgress}
                transitionDuration={0}
                sx={{ zIndex: (theme) => theme.zIndex.modal + 1 }}
            >
                {pagePhotoImportBusy && showPhotoImportProgress && (
                    <Box
                        role="status"
                        aria-live="polite"
                        sx={{
                            display: "flex",
                            alignItems: "center",
                            gap: 2,
                            bgcolor: uiColors.surface,
                            color: uiColors.text,
                            p: 3,
                            borderRadius: 3,
                        }}
                    >
                        <CircularProgress size={24} sx={{ color: "#08C225" }} />
                        <Typography>
                            {"Adding photos… "}
                            {processingProgress}%
                        </Typography>
                    </Box>
                )}
            </Backdrop>
            <Snackbar
                open={!!photoImportError}
                onClose={() => setPhotoImportError(null)}
                anchorOrigin={{ vertical: "top", horizontal: "center" }}
            >
                <Alert
                    severity="error"
                    onClose={() => setPhotoImportError(null)}
                >
                    {photoImportError}
                </Alert>
            </Snackbar>

            <PhotoChoiceDialog
                open={showPhotoChoice}
                title="Make it yours"
                description="We’ve picked some photos to get you started. You’ll find your whole album in the Photos tab to choose from."
                primary={{
                    label: "Start editing",
                    onClick: clearImportCompleted,
                }}
                onClose={clearImportCompleted}
            />

            <PhotoChoiceDialog
                open={spreadPageNotice > 0}
                icon="book"
                title={
                    spreadPageNotice > 1
                        ? "Extra pages were added"
                        : "An extra page was added"
                }
                description={
                    spreadPageNotice > 1
                        ? `We added ${spreadPageNotice} blank pages to keep your full-spread photos together.`
                        : "We added a blank page to keep your full-spread photos together."
                }
                primary={{ label: "Got it", onClick: clearSpreadPageNotice }}
                onClose={clearSpreadPageNotice}
            />

            {!importActive &&
                deliveryCheckPending &&
                deliveryCheckOpen &&
                !showPhotoChoice && (
                    <DeliveryCheckDialog
                        cover={
                            getPrintBinding(book.printSelection) ??
                            PRINT_BINDINGS[0]
                        }
                        pages={book.pages.length}
                        onClose={dismissDeliveryCheck}
                        onDestinationChange={setDeliveryDestination}
                    />
                )}

            <Snackbar
                open={Boolean(importNotice)}
                autoHideDuration={10000}
                onClose={clearImportNotice}
                anchorOrigin={{ vertical: "bottom", horizontal: "center" }}
            >
                <Alert
                    severity="info"
                    onClose={clearImportNotice}
                    sx={{
                        bgcolor: uiColors.surface,
                        color: uiColors.text,
                        boxShadow: popupShadow,
                        "& .MuiAlert-icon": { color: "#08C225" },
                    }}
                >
                    {importNotice}
                </Alert>
            </Snackbar>
        </>
    );
}
