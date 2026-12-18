import { ArrowLeft01Icon, ArrowRight01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, IconButton, Typography, useMediaQuery } from "@mui/material";
import {
    forwardRef,
    memo,
    useImperativeHandle,
    useLayoutEffect,
    useRef,
    useState,
    type ReactNode,
} from "react";
import { createPortal } from "react-dom";
import { BookIntro } from "./BookIntro";
import { BookPreviewSheet } from "./BookPreviewSheet";
import { MAX_DISPLAY_PAGE_SIZE, type PrintBinding } from "./bookFormats";
import { getSpreadPageIndices, type Spread } from "./spreads";
import type { BookPage } from "./types";
import { useBookPageFlip } from "./useBookPageFlip";
import { LARGE_DESKTOP_QUERY, MOBILE_QUERY, uiColors } from "./viewerStyles";

const PAGE_NAVIGATION_SPACE = 72;
const PAGE_LABEL_SPACE = 30;

const navigationButtonSx = {
    color: uiColors.text,
    bgcolor: uiColors.control,
    "&:hover, &:focus-visible": { bgcolor: uiColors.controlHover },
    "&.Mui-disabled": {
        color: uiColors.text,
        bgcolor: uiColors.control,
        opacity: 0.45,
    },
} as const;

const desktopNavigationButtonSx = {
    ...navigationButtonSx,
    position: "absolute",
    top: 0,
    transform: "translateY(-50%)",
    pointerEvents: "auto",
    width: { xs: 40, sm: 48 },
    height: { xs: 40, sm: 48 },
} as const;

export interface BookViewerHandle {
    flipNext: () => void;
    flipPrev: () => void;
    goToSpread: (spreadIndex: number) => void;
}

export interface BookViewerProps {
    pages: BookPage[];
    binding: PrintBinding | undefined;
    compact?: boolean;
    initialSpreadIndex?: number;
    intro?: { playing: boolean; onEnd: () => void; decoration?: ReactNode };
    onSpreadChange?: (spreadIndex: number) => void;
    renderPage: (
        page: BookPage,
        width: number,
        height: number,
        cover: "front" | "back" | undefined,
    ) => ReactNode;
    renderMobileNavigation?: (
        pages: Spread[],
        index: number,
        select: (index: number) => void,
    ) => ReactNode;
}

const BookViewer = forwardRef<BookViewerHandle, BookViewerProps>(
    function BookViewer(
        {
            pages,
            binding,
            compact = false,
            initialSpreadIndex,
            intro,
            onSpreadChange,
            renderPage,
            renderMobileNavigation,
        },
        ref,
    ) {
        const singlePage = useMediaQuery(
            compact ? "(max-width: 599px)" : MOBILE_QUERY,
        );
        const playingIntro = intro?.playing ?? false;
        const largeDesktop = useMediaQuery(LARGE_DESKTOP_QUERY);
        const navigationSpace = singlePage
            ? PAGE_NAVIGATION_SPACE
            : compact
              ? 0
              : PAGE_LABEL_SPACE;
        const swipeStart = useRef<{ x: number; y: number } | null>(null);
        const containerRef = useRef<HTMLDivElement>(null);
        const {
            flipPages,
            spreads,
            mountRef,
            pageFlipRef,
            pageElements,
            currentPage,
            turning,
            spreadOffset,
            visibleSpread,
            renderedPages,
            flipNext,
            flipPrev,
            goToSpread,
            showMobilePage,
        } = useBookPageFlip({
            pageCount: pages.length,
            binding,
            singlePage,
            initialSpreadIndex,
            onSpreadChange,
        });
        const [displaySize, setDisplaySize] = useState(1);
        const overhang = binding === "Layflat" ? 6 : 0;
        const pageSize = Math.max(1, displaySize - overhang * 2);
        const coverWidth = pageSize + overhang;
        const coverHeight = pageSize + overhang * 2;
        useLayoutEffect(() => {
            const container = containerRef.current;
            if (!container) return;
            const measure = () => {
                const { width, height } = container.getBoundingClientRect();
                const availableSize = Math.min(
                    width / (singlePage ? 1 : 2),
                    Math.max(1, height - navigationSpace),
                );
                const scale = singlePage || largeDesktop ? 1 : 0.768;
                setDisplaySize(
                    Math.max(
                        1,
                        Math.floor(
                            Math.min(
                                availableSize * scale,
                                MAX_DISPLAY_PAGE_SIZE + overhang * 2,
                            ),
                        ),
                    ),
                );
            };
            measure();
            const observer = new ResizeObserver(measure);
            observer.observe(container);
            return () => observer.disconnect();
        }, [singlePage, largeDesktop, overhang, navigationSpace]);

        useImperativeHandle(
            playingIntro ? null : ref,
            () => ({ flipNext, flipPrev, goToSpread }),
            [flipNext, flipPrev, goToSpread],
        );

        useLayoutEffect(() => {
            if (!singlePage) pageFlipRef.current?.update();
        }, [pageSize, singlePage, pageFlipRef]);

        const atStart = currentPage === 0 || flipPages.length === 0;
        const atEnd = currentPage >= flipPages.length - 1;
        const frontCover = atStart && flipPages.length > 1;
        const backCover = currentPage === flipPages.length - 1;
        const closed = frontCover || backCover;
        const showSpread = !closed || turning;
        const shift = turning ? 0 : frontCover ? "-25%" : backCover ? "25%" : 0;
        const introNavigationSx = playingIntro && {
            visibility: "hidden",
            opacity: 0,
        };

        const boardSx = {
            position: "absolute",
            top: 0,
            width: coverWidth + 1,
            height: coverHeight,
        };

        const renderSheet = (index: number, singlePage: boolean) => {
            const pageIndex = flipPages[index]?.pageIndex;
            return (
                <BookPreviewSheet
                    index={index}
                    pageIndex={pageIndex}
                    pages={pages}
                    pageSize={pageSize}
                    overhang={overhang}
                    singlePage={singlePage}
                    renderPage={renderPage}
                />
            );
        };

        const renderPreviewPage = (index: number) => {
            const sheet = renderSheet(index, singlePage);
            if (index !== 0 || !intro) return sheet;
            const sheets: ReactNode[] = [];
            if (playingIntro) {
                for (const [i, spread] of spreads.slice(1, 6).entries()) {
                    const indices = getSpreadPageIndices(spread);
                    if (!indices.some((n) => pages[n]?.slots.length)) break;
                    sheets.push(
                        renderSheet(2 * i + 1, false),
                        renderSheet(2 * i + 2, false),
                    );
                }
            }
            return (
                <BookIntro
                    onEnd={intro.onEnd}
                    decoration={intro.decoration}
                    pageSize={pageSize}
                    overhang={overhang}
                    singlePage={singlePage}
                    sheets={sheets}
                >
                    {sheet}
                </BookIntro>
            );
        };

        if (singlePage) {
            const mobileNavigationButtonSx = {
                ...(compact && navigationButtonSx),
                width: 44,
                height: 44,
            };
            const entry = flipPages[currentPage];
            const page =
                entry?.pageIndex != null ? pages[entry.pageIndex] : null;
            const navigationPages = flipPages.map(({ pageIndex }) => ({
                left: pageIndex ?? ("printer-blank" as const),
                right: null,
            }));
            return (
                <Box
                    ref={containerRef}
                    inert={playingIntro}
                    data-binding={binding}
                    sx={{
                        flex: 1,
                        minWidth: 0,
                        minHeight: 0,
                        my: compact ? 0 : 2,
                        position: "relative",
                    }}
                >
                    <Box
                        sx={{
                            position: "absolute",
                            top: "50%",
                            left: "50%",
                            transform: "translate(-50%, -50%)",
                            width: coverWidth,
                            maxWidth: "100%",
                        }}
                    >
                        <Box
                            aria-label={
                                page
                                    ? entry?.pageIndex === 0
                                        ? "Front cover"
                                        : entry?.pageIndex === pages.length - 1
                                          ? "Back cover"
                                          : `Page ${entry?.pageIndex}`
                                    : "Blank page (required)"
                            }
                            onPointerDown={(event) => {
                                if (event.button !== 0) return;
                                swipeStart.current = {
                                    x: event.clientX,
                                    y: event.clientY,
                                };
                                event.currentTarget.setPointerCapture(
                                    event.pointerId,
                                );
                            }}
                            onPointerUp={(event) => {
                                const start = swipeStart.current;
                                swipeStart.current = null;
                                if (!start) return;
                                const dx = event.clientX - start.x;
                                if (
                                    Math.abs(dx) > 45 &&
                                    Math.abs(dx) >
                                        Math.abs(event.clientY - start.y)
                                ) {
                                    if (dx < 0) flipNext();
                                    else flipPrev();
                                }
                            }}
                            onPointerCancel={() => {
                                swipeStart.current = null;
                            }}
                            sx={{
                                position: "relative",
                                touchAction: "pan-y pinch-zoom",
                                height: coverHeight,
                            }}
                        >
                            {renderPreviewPage(currentPage)}
                        </Box>
                        <Box
                            sx={{
                                display: "flex",
                                alignItems: "center",
                                justifyContent: renderMobileNavigation
                                    ? "space-between"
                                    : "center",
                                width: "max-content",
                                minWidth: "100%",
                                position: "relative",
                                left: "50%",
                                transform: "translateX(-50%)",
                                gap: 1,
                                mt: 3,
                            }}
                        >
                            {renderMobileNavigation?.(
                                navigationPages,
                                currentPage,
                                showMobilePage,
                            )}
                            <Box
                                sx={{
                                    display: "flex",
                                    gap: 1,
                                    ...introNavigationSx,
                                    transition: "opacity 200ms ease-out",
                                }}
                            >
                                <IconButton
                                    aria-label="Previous page"
                                    disabled={atStart}
                                    onClick={flipPrev}
                                    sx={mobileNavigationButtonSx}
                                >
                                    <HugeiconsIcon
                                        icon={ArrowLeft01Icon}
                                        size={24}
                                        strokeWidth={1.8}
                                    />
                                </IconButton>
                                <IconButton
                                    aria-label="Next page"
                                    disabled={atEnd}
                                    onClick={flipNext}
                                    sx={mobileNavigationButtonSx}
                                >
                                    <HugeiconsIcon
                                        icon={ArrowRight01Icon}
                                        size={24}
                                        strokeWidth={1.8}
                                    />
                                </IconButton>
                            </Box>
                        </Box>
                    </Box>
                </Box>
            );
        }

        return (
            <Box
                ref={containerRef}
                inert={playingIntro}
                data-binding={binding}
                sx={{
                    flex: 1,
                    minWidth: 0,
                    minHeight: 0,
                    position: "relative",
                    mx: compact ? "72px" : { xs: 0, sm: 7 },
                    my: compact ? 0 : 3,
                    "& .book-preview-root, & .book-preview-mount": {
                        width: "100%",
                        height: "100%",
                    },
                    "& .book-preview-page[data-spine-edge]": {
                        backgroundColor: uiColors.paper,
                    },
                }}
            >
                <Box
                    sx={{
                        position: "absolute",
                        left: "50%",
                        top: "50%",
                        width: coverWidth * 2,
                        height: coverHeight + navigationSpace,
                        transform: "translate(-50%, -50%)",
                    }}
                >
                    <Box
                        sx={{
                            position: "relative",
                            width: "100%",
                            height: coverHeight,
                            padding: `${overhang}px`,
                            transform: `translateX(${shift})`,
                            transition: "transform 300ms ease",
                            "@media (prefers-reduced-motion: reduce)": {
                                transition: "none",
                            },
                        }}
                    >
                        {overhang > 0 && showSpread && visibleSpread > 1 && (
                            <Box
                                data-preview-board="left"
                                sx={{ ...boardSx, left: 0 }}
                            />
                        )}
                        {overhang > 0 &&
                            showSpread &&
                            visibleSpread < spreads.length - 2 && (
                                <Box
                                    data-preview-board="right"
                                    sx={{ ...boardSx, right: 0 }}
                                />
                            )}
                        <div ref={mountRef} className="book-preview-mount" />
                    </Box>
                    {!compact && (
                        <Box
                            sx={{
                                display: "flex",
                                justifyContent: "center",
                                mt: "12px",
                                "@media (prefers-reduced-motion: no-preference)":
                                    {
                                        opacity:
                                            turning && spreadOffset === 0
                                                ? 0
                                                : 1,
                                        transition: "opacity 240ms ease-in-out",
                                    },
                            }}
                        >
                            {flipPages
                                .filter(
                                    ({ spreadIndex }) =>
                                        spreadIndex === visibleSpread,
                                )
                                .map(({ pageIndex }, index) => (
                                    <Typography
                                        key={index}
                                        sx={{
                                            width: pageSize,
                                            fontSize: 14,
                                            lineHeight: "18px",
                                            color: uiColors.muted,
                                            fontWeight: 600,
                                            textAlign: "center",
                                        }}
                                    >
                                        {pageIndex === null
                                            ? "Blank page (required)"
                                            : pageIndex === 0
                                              ? "Cover"
                                              : pageIndex === pages.length - 1
                                                ? "Back cover"
                                                : pageIndex}
                                    </Typography>
                                ))}
                        </Box>
                    )}
                    <Box
                        sx={{
                            position: "absolute",
                            left: "50%",
                            top: coverHeight / 2,
                            width: showSpread ? "100%" : "50%",
                            height: 0,
                            transform: "translate(-50%, -50%)",
                            ...introNavigationSx,
                            transition:
                                "width 300ms ease, opacity 200ms ease-out",
                            "@media (prefers-reduced-motion: reduce)": {
                                transition: "none",
                            },
                            zIndex: 20,
                            pointerEvents: "none",
                        }}
                    >
                        <IconButton
                            aria-label="Previous pages"
                            disableRipple
                            onClick={flipPrev}
                            disabled={atStart}
                            sx={{
                                ...desktopNavigationButtonSx,
                                right: "100%",
                                mr: { xs: 1, sm: 3 },
                            }}
                        >
                            <HugeiconsIcon
                                icon={ArrowLeft01Icon}
                                size={32}
                                strokeWidth={1.8}
                            />
                        </IconButton>
                        <IconButton
                            aria-label="Next pages"
                            disableRipple
                            onClick={flipNext}
                            disabled={atEnd}
                            sx={{
                                ...desktopNavigationButtonSx,
                                left: "100%",
                                ml: { xs: 1, sm: 3 },
                            }}
                        >
                            <HugeiconsIcon
                                icon={ArrowRight01Icon}
                                size={32}
                                strokeWidth={1.8}
                            />
                        </IconButton>
                    </Box>
                </Box>
                {renderedPages.map(({ pageIndex, spreadIndex, index }) => {
                    const element = pageElements.at(index);
                    if (!element || (pageIndex === null && !overhang))
                        return null;
                    return createPortal(
                        renderPreviewPage(index),
                        element,
                        compact
                            ? index
                            : `${pageIndex === null ? "blank" : pages[pageIndex]!.id}-${spreadIndex}`,
                    );
                })}
            </Box>
        );
    },
);

export default memo(BookViewer);
