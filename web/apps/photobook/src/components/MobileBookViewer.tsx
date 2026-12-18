import { ArrowLeft01Icon, ArrowRight01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, IconButton, useMediaQuery } from "@mui/material";
import { BookPreviewSheet } from "ente-photobook/BookPreviewSheet";
import type {
    BookViewerHandle,
    BookViewerProps,
} from "ente-photobook/BookViewer";
import { MAX_DISPLAY_PAGE_SIZE } from "ente-photobook/bookFormats";
import { useBookPageFlip } from "ente-photobook/useBookPageFlip";
import { uiColors } from "ente-photobook/viewerStyles";
import {
    forwardRef,
    useCallback,
    useImperativeHandle,
    useLayoutEffect,
    useRef,
    useState,
} from "react";
import { createPortal } from "react-dom";

const navigationSpace = 72;

const arrowSx = {
    width: 44,
    height: 44,
    color: uiColors.text,
    "@media (prefers-reduced-motion: no-preference)": {
        transition: "opacity 50ms ease-in-out",
    },
    "&:hover": { bgcolor: "transparent" },
    "&:focus-visible": { outline: "2px solid currentColor" },
    "&.Mui-disabled": { color: uiColors.text, opacity: 0.45 },
} as const;

type MobileBookViewerProps = Pick<
    BookViewerProps,
    "pages" | "binding" | "onSpreadChange" | "initialSpreadIndex" | "renderPage"
>;

const MobileBookViewer = forwardRef<BookViewerHandle, MobileBookViewerProps>(
    function MobileBookViewer(
        { pages, binding, onSpreadChange, initialSpreadIndex, renderPage },
        ref,
    ) {
        const reduceMotion = useMediaQuery("(prefers-reduced-motion: reduce)");
        const {
            flipPages,
            spreads,
            currentPage,
            turning,
            targetSpread,
            visibleSpread,
            renderedPages,
            mountRef,
            pageFlipRef,
            pageElements,
            flipNext,
            flipPrev,
            goToSpread,
        } = useBookPageFlip({
            pageCount: pages.length,
            binding,
            onSpreadChange,
            initialSpreadIndex,
            flippingTime: 1100,
            reduceMotion,
        });
        const turnPage = useCallback(
            (forward: boolean) => {
                if (pageFlipRef.current?.getState() !== "read") return;
                if (forward) flipNext();
                else flipPrev();
            },
            [flipNext, flipPrev, pageFlipRef],
        );
        useImperativeHandle(
            ref,
            () => ({
                flipNext: () => turnPage(true),
                flipPrev: () => turnPage(false),
                goToSpread,
            }),
            [turnPage, goToSpread],
        );

        const containerRef = useRef<HTMLDivElement>(null);
        const [size, setSize] = useState({ width: 1, height: 1, centerY: 0 });
        useLayoutEffect(() => {
            const container = containerRef.current!;
            const measure = () => {
                const { width, height, top } =
                    container.getBoundingClientRect();
                setSize({
                    width,
                    height,
                    centerY: window.innerHeight / 2 - top,
                });
            };
            measure();
            const observer = new ResizeObserver(measure);
            observer.observe(container);
            return () => observer.disconnect();
        }, []);

        const overhang = binding === "Layflat" ? 2 : 0;
        const availableHeight = Math.max(1, size.height - navigationSpace);
        const pageSize = Math.max(
            1,
            Math.min(
                Math.floor(Math.min(size.width / 2, availableHeight)) -
                    2 * overhang,
                MAX_DISPLAY_PAGE_SIZE,
            ),
        );
        const coverWidth = pageSize + overhang;
        const coverHeight = pageSize + 2 * overhang;
        const coverScale = Math.max(
            1,
            Math.min(size.width / coverWidth, availableHeight / coverHeight),
        );
        useLayoutEffect(() => {
            pageFlipRef.current?.update();
        }, [pageFlipRef, pageSize]);

        const front = currentPage === 0;
        const back = currentPage === flipPages.length - 1;
        const closed = (front || back) && !turning;
        const targetFront = targetSpread === 0;
        const targetBack = targetSpread === spreads.length - 1;
        const scale = targetFront || targetBack ? coverScale : 1;
        const shift = targetFront ? "-25%" : targetBack ? "25%" : "0%";
        const animateTurn = turning && !reduceMotion;
        const press = useRef<{
            pointerId: number;
            x: number;
            y: number;
            time: number;
            bounds: DOMRect;
            dragging: boolean;
        } | null>(null);

        const renderSheet: BookViewerProps["renderPage"] = (
            page,
            width,
            height,
            cover,
        ) =>
            cover ? (
                <div
                    style={{
                        transform: `scale(${1 / coverScale})`,
                        transformOrigin: "top left",
                    }}
                >
                    {renderPage(
                        page,
                        width * coverScale,
                        height * coverScale,
                        cover,
                    )}
                </div>
            ) : (
                renderPage(page, width, height, cover)
            );

        const boardSx = {
            position: "absolute",
            top: 0,
            width: coverWidth,
            height: coverHeight,
        };
        return (
            <Box
                ref={containerRef}
                data-binding={binding}
                sx={{
                    flex: 1,
                    minWidth: 0,
                    minHeight: 0,
                    my: 3,
                    position: "relative",
                    "--book-spine-dip": "0.65px",
                    "& .book-preview-root, & .book-preview-mount": {
                        width: "100%",
                        height: "100%",
                    },
                    "& .book-preview-page[data-spine-edge]": {
                        bgcolor: uiColors.paper,
                    },
                }}
            >
                <Box
                    sx={{
                        position: "absolute",
                        width: "100%",
                        top: size.centerY,
                        transform: "translateY(-50%)",
                        display: "grid",
                        placeItems: "center",
                    }}
                >
                    <Box
                        sx={{
                            gridArea: "1 / 1",
                            position: "relative",
                            width: coverWidth * 2,
                            height: coverHeight,
                            padding: `${overhang}px`,
                            touchAction: "pan-y pinch-zoom",
                            transform: `scale(${scale}) translateX(${shift})`,
                            transition: animateTurn
                                ? "transform 300ms ease"
                                : "none",
                            "& .book-preview-mount": { pointerEvents: "none" },
                        }}
                        onPointerDown={(event) => {
                            if (
                                !event.isPrimary ||
                                event.button !== 0 ||
                                pageFlipRef.current?.getState() !== "read"
                            )
                                return;
                            event.preventDefault();
                            event.currentTarget.setPointerCapture(
                                event.pointerId,
                            );
                            press.current = {
                                pointerId: event.pointerId,
                                x: event.clientX,
                                y: event.clientY,
                                time: event.timeStamp,
                                bounds: mountRef.current!.getBoundingClientRect(),
                                dragging: false,
                            };
                        }}
                        onPointerMove={(event) => {
                            const start = press.current;
                            if (
                                start?.pointerId !== event.pointerId ||
                                front ||
                                back ||
                                reduceMotion
                            )
                                return;
                            const fold =
                                pageFlipRef.current?.getFlipController();
                            if (!fold) return;
                            if (!start.dragging) {
                                const dx = Math.abs(event.clientX - start.x);
                                if (
                                    dx < 5 ||
                                    dx <= Math.abs(event.clientY - start.y) ||
                                    (event.pointerType === "touch" &&
                                        event.timeStamp - start.time < 250)
                                )
                                    return;
                                start.dragging = true;
                                fold.fold({
                                    x: start.x - start.bounds.left,
                                    y: start.y - start.bounds.top,
                                });
                            }
                            fold.fold({
                                x: event.clientX - start.bounds.left,
                                y: event.clientY - start.bounds.top,
                            });
                        }}
                        onPointerCancel={(event) => {
                            const start = press.current;
                            if (start?.pointerId !== event.pointerId) return;
                            press.current = null;
                            if (start.dragging) {
                                const fold =
                                    pageFlipRef.current!.getFlipController();
                                fold.fold({
                                    x: start.x - start.bounds.left,
                                    y: start.y - start.bounds.top,
                                });
                                fold.stopMove();
                            }
                        }}
                        onPointerUp={(event) => {
                            const start = press.current;
                            if (start?.pointerId !== event.pointerId) return;
                            press.current = null;
                            if (start.dragging) {
                                pageFlipRef.current
                                    ?.getFlipController()
                                    .stopMove();
                                return;
                            }
                            const dx = event.clientX - start.x;
                            const dy = event.clientY - start.y;
                            if (
                                Math.abs(dx) > 45 &&
                                Math.abs(dx) > Math.abs(dy)
                            ) {
                                turnPage(dx < 0);
                            } else if (Math.hypot(dx, dy) < 8) {
                                turnPage(
                                    front ||
                                        (!back &&
                                            start.x >=
                                                start.bounds.left +
                                                    start.bounds.width / 2),
                                );
                            }
                        }}
                    >
                        {overhang > 0 && !closed && visibleSpread > 1 && (
                            <Box
                                data-preview-board="left"
                                sx={{ ...boardSx, left: 0 }}
                            />
                        )}
                        {overhang > 0 &&
                            !closed &&
                            visibleSpread < spreads.length - 2 && (
                                <Box
                                    data-preview-board="right"
                                    sx={{ ...boardSx, right: 0 }}
                                />
                            )}
                        <div ref={mountRef} className="book-preview-mount" />
                    </Box>
                </Box>
                <Box
                    sx={{
                        display: "flex",
                        justifyContent: "space-between",
                        position: "absolute",
                        insetInline: 0,
                        top: Math.min(
                            size.centerY + (coverHeight * scale) / 2 + 24,
                            size.height - 44,
                        ),
                        transition: animateTurn ? "top 300ms ease" : "none",
                    }}
                >
                    <IconButton
                        aria-label="Previous spread"
                        disableRipple
                        disabled={front}
                        onClick={() => turnPage(false)}
                        sx={arrowSx}
                    >
                        <HugeiconsIcon
                            icon={ArrowLeft01Icon}
                            size={24}
                            strokeWidth={1.8}
                        />
                    </IconButton>
                    <IconButton
                        aria-label="Next spread"
                        disableRipple
                        disabled={back || !flipPages.length}
                        onClick={() => turnPage(true)}
                        sx={arrowSx}
                    >
                        <HugeiconsIcon
                            icon={ArrowRight01Icon}
                            size={24}
                            strokeWidth={1.8}
                        />
                    </IconButton>
                </Box>
                {renderedPages.map(({ pageIndex, index }) => {
                    const element = pageElements[index];
                    if (!element || (pageIndex === null && !overhang))
                        return null;
                    return createPortal(
                        <BookPreviewSheet
                            index={index}
                            pageIndex={pageIndex}
                            pages={pages}
                            pageSize={pageSize}
                            overhang={overhang}
                            renderPage={renderSheet}
                        />,
                        element,
                        index,
                    );
                })}
            </Box>
        );
    },
);
export default MobileBookViewer;
