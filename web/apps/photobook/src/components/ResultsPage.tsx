import { useBook } from "@/context/book";
import { usePhotoImport } from "@/hooks/usePhotoImport";
import { usePreviews } from "@/hooks/usePreviews";
import { useSpreads } from "@/hooks/useSpreads";
import { normalizeBookPages } from "@/lib/bookPages";
import {
    createCheckout,
    uploadBook,
    UploadSessionExpiredError,
    type DeliveryDestination,
    type UploadedBook,
} from "@/lib/checkout";
import { exportPdfX4Pages } from "@/lib/export";
import {
    getBindingPrintSelection,
    getPrintBinding,
    getPrintExportError,
    getSpineTitle,
    getSpineTitleError,
    PRINT_BINDINGS,
    PrintExportValidationError,
    type PrintBinding,
    type PrintSelection,
} from "@/lib/printProducts";
import { getSpreadLabel, getSpreadPageIndices } from "@/lib/spreads";
import {
    editorButtonSx,
    editorToolbarButtonSx,
    headerButtonSx,
} from "@/theme/buttons";
import { toolbarColors, uiColors } from "@/theme/colors";
import { dialogPaperSx } from "@/theme/dialogs";
import {
    Alert,
    Box,
    Button,
    Dialog,
    Link,
    Snackbar,
    Typography,
    useMediaQuery,
} from "@mui/material";
import { saveAsFileAndRevokeObjectURL } from "ente-base/utils/web";
import BookViewer, { type BookViewerHandle } from "ente-photobook/BookViewer";
import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Layer, Stage } from "react-konva";
import BookBindingSelect from "./BookBindingSelect";
import BookHeader from "./BookHeader";
import BookProgressContent from "./BookProgressContent";
import BookSidebar, {
    type SidebarScrollPositions,
    type SidebarTabsState,
} from "./BookSidebar";
import BookTitleInput from "./BookTitleInput";
import CheckoutDialog from "./CheckoutDialog";
import type { CheckoutProgress } from "./CheckoutProgressContent";
import CoverTypeDialog from "./CoverTypeDialog";
import DesktopEditingDialog from "./DesktopEditingDialog";
import {
    EDITOR_HEADER_HEIGHT,
    EDITOR_PANEL_BOTTOM_INSET,
    EDITOR_PANEL_INSET,
    EDITOR_PANEL_SX,
    MOBILE_QUERY,
} from "./editorLayout";
import { ArrowRightIcon, BookIcon, CheckoutIcon, EditIcon } from "./icons";
import MobileBookViewer from "./MobileBookViewer";
import PageCanvas from "./PageCanvas";
import PrintValidationDialog, {
    type PrintValidation,
} from "./PrintValidationDialog";
import ResetBookButton from "./ResetBookButton";

type BookAction = "download" | "checkout";

const spineTitleErrorMessage = "Emojis are not supported in the spine title";
const mobileFooterBottomInset = "max(16px, env(safe-area-inset-bottom))";

function ResultsPage({
    onEdit,
    sidebarOpen,
    sidebarScrollPositions,
    sidebarTabsState,
    onToggleSidebar,
    onAddPhotos,
}: {
    onEdit: () => void;
    sidebarOpen: boolean;
    sidebarScrollPositions: SidebarScrollPositions;
    sidebarTabsState: SidebarTabsState;
    onToggleSidebar: () => void;
    onAddPhotos: () => void;
}) {
    const mobile = useMediaQuery(MOBILE_QUERY, { noSsr: true });
    const { dismissDeliveryCheck } = usePhotoImport();
    const {
        book,
        blockedEntePhotos,
        setBook,
        waitForEnteOriginals,
        deliveryDestination,
        setDeliveryDestination,
    } = useBook(
        "book",
        "blockedEntePhotos",
        "setBook",
        "waitForEnteOriginals",
        "deliveryDestination",
        "setDeliveryDestination",
    );
    const viewerRef = useRef<BookViewerHandle>(null);
    const previewContainerRef = useRef<HTMLElement>(null);
    const [spreadIndex, setSpreadIndex] = useState(0);
    const Viewer = mobile ? MobileBookViewer : BookViewer;
    const [desktopEditingOpen, setDesktopEditingOpen] = useState(false);
    const [checkoutProgress, setCheckoutProgress] =
        useState<CheckoutProgress>();
    const checkoutAttempt = useRef<{
        pages: typeof book.pages;
        cover: PrintBinding;
        title: string;
        pdf?: Blob;
        uploaded?: UploadedBook;
    } | null>(null);
    const [pendingCoverAction, setPendingCoverAction] = useState<BookAction>();
    const [deliveryBook, setDeliveryBook] = useState<{
        cover: PrintBinding;
        title: string;
    }>();
    const actionInProgress = useRef(false);
    const [exportProgress, setExportProgress] = useState<number | null>(null);
    const [exportError, setExportError] = useState({
        message: "",
        open: false,
    });
    const [originalsProgress, setOriginalsProgress] = useState({
        done: 0,
        total: 0,
    });
    const busy = exportProgress !== null || !!checkoutProgress;
    const waitingForOriginals = originalsProgress.total > 0;
    const [printValidation, setPrintValidation] =
        useState<PrintValidation | null>(null);
    const pages = book.pages;
    const binding = getPrintBinding(book.printSelection);
    const exportPages = useMemo(() => normalizeBookPages(pages), [pages]);
    const totalPages = pages.length;
    const spreads = useSpreads(totalPages);
    const nearbyPhotoIds = useMemo(
        () =>
            spreads
                .slice(Math.max(0, spreadIndex - 1), spreadIndex + 2)
                .flatMap(getSpreadPageIndices)
                .flatMap((i) =>
                    pages[i]!.slots.flatMap(({ photoId }) =>
                        photoId ? [photoId] : [],
                    ),
                ),
        [pages, spreads, spreadIndex],
    );
    usePreviews(nearbyPhotoIds);
    const pageLabel = getSpreadLabel(spreads[spreadIndex], totalPages);
    const isAtStart = spreadIndex === 0;
    const isAtEnd = spreadIndex >= spreads.length - 1;

    const handleSpreadChange = useCallback((idx: number) => {
        setSpreadIndex(idx);
    }, []);

    useEffect(() => {
        const onPageShow = (event: PageTransitionEvent) => {
            if (event.persisted && checkoutProgress?.stage === "opening") {
                setDeliveryBook(undefined);
                setCheckoutProgress(undefined);
            }
        };
        window.addEventListener("pageshow", onPageShow);
        return () => window.removeEventListener("pageshow", onPageShow);
    }, [checkoutProgress?.stage]);

    useEffect(() => {
        const handleKeyDown = (e: KeyboardEvent) => {
            if (e.defaultPrevented) return;
            const target = e.target as HTMLElement | null;
            if (
                target &&
                (target.tagName === "INPUT" ||
                    target.tagName === "TEXTAREA" ||
                    target.isContentEditable ||
                    target.closest(
                        '[role="dialog"], [role="combobox"], [role="listbox"], [role="option"]',
                    ))
            ) {
                return;
            }
            if (e.key === "ArrowLeft" && !isAtStart) {
                e.preventDefault();
                viewerRef.current?.flipPrev();
            } else if (e.key === "ArrowRight" && !isAtEnd) {
                e.preventDefault();
                viewerRef.current?.flipNext();
            }
        };
        window.addEventListener("keydown", handleKeyDown);
        return () => window.removeEventListener("keydown", handleKeyDown);
    }, [isAtStart, isAtEnd]);

    const showExportError = (message: string) =>
        setExportError({ message, open: true });
    const dismissExportError = () =>
        setExportError((previous) => ({ ...previous, open: false }));
    const mobileSpineTitleError =
        mobile && exportError.message === spineTitleErrorMessage;

    const continueWithCover = (action: BookAction, cover: PrintBinding) => {
        const printSelection = getBindingPrintSelection(cover);
        const validationError = getPrintExportError(
            printSelection,
            exportPages,
        );
        if (validationError) {
            setPrintValidation({
                selection: printSelection,
                pageCount: exportPages.length,
                error: validationError,
            });
            return;
        }
        if (action === "checkout") {
            const title = getSpineTitle(book.title);
            if (getSpineTitleError(title)) {
                showExportError(spineTitleErrorMessage);
                return;
            }
            setDeliveryBook({ cover, title });
            if (deliveryDestination?.cover === cover)
                void startCheckout(cover, title, deliveryDestination);
        } else void downloadPdf(printSelection);
    };

    const requestBook = (action: BookAction) => {
        if (action === "checkout") dismissDeliveryCheck();
        if (PRINT_BINDINGS.length === 1)
            continueWithCover(action, PRINT_BINDINGS[0]);
        else if (binding) continueWithCover(action, binding);
        else setPendingCoverAction(action);
    };

    const preparePdf = async (
        printSelection: PrintSelection,
        onProgress: (progress: number) => void,
        onOriginalsProgress?: (progress: {
            done: number;
            total: number;
        }) => void,
    ) => {
        const pendingIds = blockedEntePhotos.map((photo) => photo.id);

        const downloadShare = Math.min(
            75,
            Math.round(
                (100 * pendingIds.length) /
                    (pendingIds.length + exportPages.length),
            ),
        );

        if (pendingIds.length > 0) {
            onOriginalsProgress?.({ done: 0, total: pendingIds.length });
            const ready = await waitForEnteOriginals(
                pendingIds,
                (done, total) => {
                    onOriginalsProgress?.({ done, total });
                    onProgress(
                        total ? Math.round((done / total) * downloadShare) : 0,
                    );
                },
            );
            onOriginalsProgress?.({ done: 0, total: 0 });
            if (!ready) return null;
        }

        await new Promise<void>((resolve) =>
            requestAnimationFrame(() => setTimeout(resolve, 0)),
        );
        return exportPdfX4Pages(exportPages, printSelection, (progress) => {
            onProgress(
                downloadShare +
                    Math.round((progress * (100 - downloadShare)) / 100),
            );
        });
    };

    const startCheckout = async (
        cover: PrintBinding,
        title: string,
        destination: DeliveryDestination,
    ) => {
        if (actionInProgress.current) return;
        actionInProgress.current = true;
        dismissExportError();
        let attempt = checkoutAttempt.current;
        if (
            attempt?.pages !== pages ||
            attempt.cover !== cover ||
            attempt.title !== title
        ) {
            attempt = { pages, cover, title };
            checkoutAttempt.current = attempt;
        }
        try {
            if (!attempt.uploaded) {
                if (!attempt.pdf) {
                    setCheckoutProgress({ stage: "preparing", percent: 0 });
                    const pdf = await preparePdf(
                        getBindingPrintSelection(cover),
                        (percent) =>
                            setCheckoutProgress({
                                stage: "preparing",
                                percent,
                            }),
                    );
                    if (!pdf) {
                        setCheckoutProgress(undefined);
                        setDeliveryBook(undefined);
                        return;
                    }
                    attempt.pdf = pdf;
                }
                setCheckoutProgress({ stage: "uploading", percent: 0 });
                attempt.uploaded = await uploadBook(
                    attempt.pdf,
                    { binding: cover, pages: exportPages.length, title },
                    (percent) =>
                        setCheckoutProgress({ stage: "uploading", percent }),
                );
                delete attempt.pdf;
            }
            setCheckoutProgress({ stage: "opening" });
            window.location.assign(
                await createCheckout(attempt.uploaded, destination),
            );
        } catch (error) {
            if (error instanceof UploadSessionExpiredError)
                delete attempt.uploaded;
            setCheckoutProgress(undefined);
            setDeliveryBook(undefined);
            showExportError(
                error instanceof Error
                    ? error.message
                    : "Checkout failed. Please try again.",
            );
        } finally {
            actionInProgress.current = false;
        }
    };

    const downloadPdf = async (selection: PrintSelection) => {
        if (actionInProgress.current) return;
        actionInProgress.current = true;
        setExportProgress(0);
        dismissExportError();
        try {
            const pdf = await preparePdf(
                selection,
                setExportProgress,
                setOriginalsProgress,
            );
            if (!pdf) return;
            saveAsFileAndRevokeObjectURL(
                URL.createObjectURL(pdf),
                `photobook-${selection.sizeMm}mm.pdf`,
            );
        } catch (error) {
            if (error instanceof PrintExportValidationError) {
                setPrintValidation({
                    selection,
                    pageCount: exportPages.length,
                    error: error.message,
                });
            } else {
                console.error("Export failed:", error);
                showExportError("Export failed. Please try again.");
            }
        } finally {
            actionInProgress.current = false;
            setExportProgress(null);
            setOriginalsProgress({ done: 0, total: 0 });
        }
    };

    const coverControls = (
        <Box
            sx={{
                display: "flex",
                alignItems: "center",
                gap: { xs: "16px", md: "24px" },
                flexShrink: 0,
            }}
        >
            <Button
                variant="text"
                disableRipple
                startIcon={<EditIcon />}
                disabled={busy}
                onClick={() =>
                    mobile ? setDesktopEditingOpen(true) : onEdit()
                }
                sx={{
                    ...editorToolbarButtonSx,
                    ...(mobile ? {} : headerButtonSx),
                    minWidth: "auto",
                    mr: mobile ? 0 : 1,
                    gap: 0,
                    "&, &:hover, &:active, &.Mui-focusVisible, &.Mui-disabled":
                        { boxShadow: "inset 0 0 0 1px rgba(255,255,255,0.04)" },
                    "& .MuiButton-startIcon": { ml: 0, mr: "8px" },
                }}
            >
                Edit
            </Button>
            {!mobile && PRINT_BINDINGS.length > 1 && (
                <BookBindingSelect disabled={busy} />
            )}
        </Box>
    );

    const primaryAction = (
        <Button
            variant="contained"
            startIcon={
                !checkoutProgress && deliveryDestination ? (
                    <CheckoutIcon />
                ) : undefined
            }
            endIcon={
                !checkoutProgress && !deliveryDestination ? (
                    <ArrowRightIcon />
                ) : undefined
            }
            aria-busy={!!checkoutProgress}
            disabled={busy || pages.length === 0}
            sx={{
                ...(mobile ? editorButtonSx : headerButtonSx),
                "& .MuiButton-endIcon": { ml: mobile ? "6px" : 0, mr: 0 },
                ...(busy && { "&.Mui-disabled": { opacity: 1 } }),
            }}
            onClick={() => requestBook("checkout")}
        >
            {deliveryDestination ? "Checkout" : "Continue"}
        </Button>
    );

    return (
        <Box
            sx={{
                height: "100dvh",
                display: "flex",
                flexDirection: "column",
                px: EDITOR_PANEL_INSET,
                bgcolor: uiColors.background,
            }}
        >
            {mobile ? (
                <Box
                    component="header"
                    sx={{
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "space-between",
                        minHeight: EDITOR_HEADER_HEIGHT,
                        px: 1,
                        gap: 1,
                        flexShrink: 0,
                    }}
                >
                    <BookTitleInput
                        disabled={busy}
                        onValidate={(valid) => {
                            if (!valid) showExportError(spineTitleErrorMessage);
                            else if (mobileSpineTitleError)
                                dismissExportError();
                        }}
                    />
                    {primaryAction}
                </Box>
            ) : (
                <BookHeader
                    titleDisabled={busy}
                    sidebarOpen={sidebarOpen}
                    onToggleSidebar={onToggleSidebar}
                    center={
                        <Typography
                            component="div"
                            sx={{
                                color: toolbarColors.muted,
                                fontSize: 13,
                                lineHeight: "20px",
                                textAlign: "center",
                                maxWidth: { xs: 210, lg: 400, xl: 720 },
                            }}
                        >
                            <Link
                                component="button"
                                type="button"
                                variant="inherit"
                                underline="always"
                                disabled={busy || pages.length === 0}
                                onClick={() => requestBook("download")}
                                sx={{
                                    color: toolbarColors.text,
                                    "&:hover": { color: toolbarColors.text },
                                    verticalAlign: "baseline",
                                    textUnderlineOffset: "3px",
                                    "&:focus-visible": {
                                        outline: "2px solid currentColor",
                                        outlineOffset: 2,
                                    },
                                }}
                            >
                                {exportProgress === null
                                    ? "Download the full-resolution print file"
                                    : `Preparing PDF… ${exportProgress}%`}
                            </Link>
                        </Typography>
                    }
                >
                    {coverControls}
                    {primaryAction}
                </BookHeader>
            )}

            <Box
                sx={{
                    display: "flex",
                    flex: 1,
                    minHeight: 0,
                    mb: mobile ? 0 : EDITOR_PANEL_BOTTOM_INSET,
                }}
            >
                {!mobile && (
                    <BookSidebar
                        open={sidebarOpen}
                        scrollPositions={sidebarScrollPositions}
                        tabsState={sidebarTabsState}
                        preview
                        gallery={{ onAddPhotos, previewContainerRef }}
                        onSpreadClick={(index) =>
                            viewerRef.current?.goToSpread(index)
                        }
                    />
                )}
                <Box
                    component="main"
                    ref={previewContainerRef}
                    aria-label={`Photobook preview: ${pageLabel}`}
                    sx={{
                        ...EDITOR_PANEL_SX,
                        ...(mobile && { bgcolor: "transparent" }),
                        flex: 1,
                        minWidth: 0,
                        borderRadius: "20px",
                        display: "flex",
                        position: "relative",
                        overflow: "hidden",
                        px: { xs: 1, sm: 4 },
                    }}
                >
                    <Viewer
                        initialSpreadIndex={spreadIndex}
                        ref={viewerRef}
                        pages={pages}
                        binding={binding}
                        onSpreadChange={handleSpreadChange}
                        renderPage={(page, width, height, cover) => (
                            <Stage
                                width={width}
                                height={height}
                                listening={false}
                            >
                                <Layer>
                                    <PageCanvas
                                        page={page}
                                        preview
                                        pageWidth={width}
                                        pageHeight={height}
                                        isFrontCover={cover === "front"}
                                        isBackCover={cover === "back"}
                                    />
                                </Layer>
                            </Stage>
                        )}
                    />
                </Box>
            </Box>

            {mobile && (
                <Box
                    component="footer"
                    aria-label="Photobook actions"
                    inert={mobileSpineTitleError && exportError.open}
                    sx={{
                        display: "flex",
                        justifyContent: "space-between",
                        alignItems: "center",
                        gap: 0.5,
                        px: 1,
                        pt: 1,
                        pb: mobileFooterBottomInset,
                        flexShrink: 0,
                    }}
                >
                    <ResetBookButton disabled={busy} />
                    {coverControls}
                </Box>
            )}

            <DesktopEditingDialog
                open={mobile && desktopEditingOpen}
                fromPhotos={book.albumAccessExpiresAt !== undefined}
                onClose={() => setDesktopEditingOpen(false)}
            />

            {deliveryBook && (
                <CheckoutDialog
                    cover={deliveryBook.cover}
                    pages={exportPages.length}
                    progress={checkoutProgress}
                    onClose={() => setDeliveryBook(undefined)}
                    onDestinationChange={setDeliveryDestination}
                    onContinue={(destination) => {
                        void startCheckout(
                            deliveryBook.cover,
                            deliveryBook.title,
                            destination,
                        );
                    }}
                />
            )}
            {PRINT_BINDINGS.length > 1 && pendingCoverAction && (
                <CoverTypeDialog
                    onClose={() => setPendingCoverAction(undefined)}
                    onContinue={(cover) => {
                        setBook((previous) => ({
                            ...previous,
                            printSelection: getBindingPrintSelection(cover),
                        }));
                        setPendingCoverAction(undefined);
                        continueWithCover(pendingCoverAction, cover);
                    }}
                />
            )}

            {printValidation && (
                <PrintValidationDialog
                    validation={printValidation}
                    onClose={() => setPrintValidation(null)}
                />
            )}
            <Dialog
                open={waitingForOriginals}
                maxWidth={false}
                aria-labelledby="download-progress-title"
                aria-describedby="download-progress-description"
                slotProps={{
                    paper: { sx: dialogPaperSx },
                    backdrop: { sx: { bgcolor: "rgba(0,0,0,0.5)" } },
                }}
            >
                <BookProgressContent
                    id="download-progress"
                    Icon={BookIcon}
                    title="Loading your photos"
                    description="Downloading the full-resolution photos used in your book before creating your PDF."
                    percent={
                        originalsProgress.total
                            ? Math.round(
                                  (originalsProgress.done /
                                      originalsProgress.total) *
                                      100,
                              )
                            : 0
                    }
                    progressLabel="Photo download"
                    showPercentage={false}
                />
            </Dialog>

            <Snackbar
                open={exportError.open}
                autoHideDuration={6000}
                onClose={dismissExportError}
                anchorOrigin={{ vertical: "bottom", horizontal: "center" }}
                sx={{
                    width: mobileSpineTitleError ? "100%" : "max-content",
                    maxWidth: "calc(100% - 24px)",
                    left: "50%",
                    right: "auto",
                    bottom: mobileSpineTitleError
                        ? mobileFooterBottomInset
                        : { xs: 16, sm: 24 },
                    transform: "translateX(-50%)",
                }}
            >
                <Alert
                    onClose={dismissExportError}
                    severity="error"
                    variant="filled"
                    sx={{
                        ...dialogPaperSx,
                        width: "100%",
                        minHeight: mobileSpineTitleError
                            ? editorButtonSx.height
                            : undefined,
                        maxWidth: "none",
                        m: 0,
                        px: 1.5,
                        py: 0.5,
                        borderRadius: "16px",
                        border: "none",
                        bgcolor: "#B71C1C",
                        backgroundImage:
                            "linear-gradient(135deg, #D32F2F, #B71C1C)",
                        color: "#FFFFFF",
                        boxShadow: "0 4px 12px rgba(0,0,0,0.16)",
                        alignItems: "center",
                        fontSize: { xs: 13, sm: 14 },
                        lineHeight: "20px",
                        "& .MuiAlert-icon": {
                            color: "#FFFFFF",
                            fontSize: 20,
                            mr: 1,
                            py: 0,
                        },
                        "& .MuiAlert-message": { py: 0 },
                        "& .MuiAlert-action": { pt: 0, pl: 1 },
                    }}
                >
                    {exportError.message}
                </Alert>
            </Snackbar>
        </Box>
    );
}

export default memo(ResultsPage);
