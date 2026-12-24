import { PageFlip } from "page-flip";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { MAX_DISPLAY_PAGE_SIZE, type PrintBinding } from "./bookFormats";
import {
    clipSoftcoverInsidePages,
    setPreviewPageDensity,
} from "./softcoverPreview";
import {
    getFlipPageIndex,
    getFlipPages,
    getSpreadPageIndices,
    getSpreads,
} from "./spreads";

interface BookPageFlipOptions {
    pageCount: number;
    binding: PrintBinding | undefined;
    onSpreadChange?: (index: number) => void;
    initialSpreadIndex?: number;
    singlePage?: boolean;
    flippingTime?: number;
    reduceMotion?: boolean;
}

export function useBookPageFlip({
    pageCount,
    binding,
    onSpreadChange,
    initialSpreadIndex = 0,
    singlePage = false,
    flippingTime = 450,
    reduceMotion = false,
}: BookPageFlipOptions) {
    const flipPages = useMemo(() => getFlipPages(pageCount), [pageCount]);
    const spreads = useMemo(() => getSpreads(pageCount), [pageCount]);
    const mountRef = useRef<HTMLDivElement>(null);
    const pageFlipRef = useRef<PageFlip | null>(null);
    const [pageElements, setPageElements] = useState<HTMLElement[]>([]);
    const [currentPage, setCurrentPage] = useState(() =>
        Math.max(
            0,
            flipPages.findIndex(
                (entry) => entry.spreadIndex === initialSpreadIndex,
            ),
        ),
    );
    const [targetSpread, setTargetSpread] = useState<number>();
    const [spreadOffset, setSpreadOffset] = useState(0);
    const onSpreadChangeRef = useRef(onSpreadChange);
    onSpreadChangeRef.current = onSpreadChange;
    const initialSpread = spreads[initialSpreadIndex];
    const startPageRef = useRef(
        initialSpread ? (getSpreadPageIndices(initialSpread)[0] ?? 0) : 0,
    );

    const currentSpread = flipPages[currentPage]?.spreadIndex ?? 0;
    const visibleSpread = currentSpread + spreadOffset;
    const renderedPages = useMemo(
        () =>
            flipPages
                .map((entry, index) => ({ ...entry, index }))
                .filter(
                    (entry) => Math.abs(entry.spreadIndex - currentSpread) <= 1,
                ),
        [flipPages, currentSpread],
    );
    const showMobilePage = useCallback(
        (index: number) => {
            const next = Math.max(0, Math.min(index, flipPages.length - 1));
            setCurrentPage(next);
            const pageIndex = flipPages[next]?.pageIndex;
            if (pageIndex !== null && pageIndex !== undefined)
                startPageRef.current = pageIndex;
            onSpreadChangeRef.current?.(flipPages[next]?.spreadIndex ?? 0);
        },
        [flipPages],
    );

    const flipNext = useCallback(() => {
        if (singlePage) {
            showMobilePage(currentPage + 1);
            return;
        }
        const book = pageFlipRef.current;
        if (!book || book.getState() === "user_fold") return;
        if (reduceMotion) book.turnToNextPage();
        else book.flipNext("bottom");
    }, [singlePage, showMobilePage, currentPage, reduceMotion]);
    const flipPrev = useCallback(() => {
        if (singlePage) {
            showMobilePage(currentPage - 1);
            return;
        }
        const book = pageFlipRef.current;
        if (!book || book.getState() === "user_fold") return;
        if (reduceMotion) book.turnToPrevPage();
        else book.flipPrev("bottom");
    }, [singlePage, showMobilePage, currentPage, reduceMotion]);
    const goToSpread = useCallback(
        (spreadIndex: number) => {
            const book = pageFlipRef.current;
            const physicalIndex = flipPages.findIndex(
                (page) =>
                    page.spreadIndex === spreadIndex &&
                    (!singlePage || page.pageIndex !== null),
            );
            if (physicalIndex < 0) return;
            if (singlePage) showMobilePage(physicalIndex);
            else if (book?.getState() === "read")
                book.turnToPage(physicalIndex);
        },
        [flipPages, singlePage, showMobilePage],
    );
    useEffect(() => {
        if (singlePage) {
            showMobilePage(
                getFlipPageIndex(
                    pageCount,
                    Math.min(startPageRef.current, pageCount - 1),
                ) ?? 0,
            );
            return;
        }
        const mount = mountRef.current;
        if (!mount || flipPages.length === 0) return;

        const root = document.createElement("div");
        root.className = "book-preview-root";
        const elements = flipPages.map(({ pageIndex }, index) => {
            const element = document.createElement("div");
            element.className = "book-preview-page";
            if (index > 0 && index < flipPages.length - 1) {
                element.dataset.spineEdge = index % 2 === 0 ? "left" : "right";
            }
            setPreviewPageDensity(element, binding);
            if (pageIndex === null)
                element.setAttribute("aria-label", "Blank page (required)");
            root.appendChild(element);
            return element;
        });
        mount.appendChild(root);

        const requestedPage = startPageRef.current;
        const book = new PageFlip(root, {
            width: 600,
            height: 600,
            size: "stretch",
            minWidth: 1,
            minHeight: 1,
            maxWidth: MAX_DISPLAY_PAGE_SIZE,
            maxHeight: MAX_DISPLAY_PAGE_SIZE,
            autoSize: false,
            showCover: true,
            mobileScrollSupport: true,
            flippingTime,
            useMouseEvents: true,
            swipeDistance: 30,
            startPage:
                getFlipPageIndex(
                    pageCount,
                    Math.min(startPageRef.current, pageCount - 1),
                ) ?? 0,
            drawShadow: false,
            showPageCorners: false,
            usePortrait: false,
        });
        book.on("flip", (event: { data: number }) => {
            const indices = getSpreadPageIndices(
                spreads[flipPages[event.data]?.spreadIndex ?? 0]!,
            );
            if (!indices.includes(startPageRef.current))
                startPageRef.current =
                    indices[0] ??
                    (event.data < flipPages.length / 2 ? 0 : pageCount - 1);
            setCurrentPage(event.data);
            onSpreadChangeRef.current?.(
                flipPages[event.data]?.spreadIndex ?? 0,
            );
        });
        let spreadFrame = 0;
        const updateSpread = () => {
            const fold = book.getFlipController().getCalculation();
            if (!fold) return;
            const pastSpine = fold.getFlippingProgress() >= 50;
            const direction = fold.getDirection() === 0 ? 1 : -1;
            setTargetSpread(
                flipPages[book.getCurrentPageIndex()]!.spreadIndex + direction,
            );
            setSpreadOffset(pastSpine ? direction : 0);
            if (!pastSpine || book.getState() === "user_fold")
                spreadFrame = requestAnimationFrame(updateSpread);
        };
        book.on("changeState", ({ data }) => {
            cancelAnimationFrame(spreadFrame);
            setTargetSpread(
                data === "read"
                    ? undefined
                    : flipPages[book.getCurrentPageIndex()]?.spreadIndex,
            );
            setSpreadOffset(0);
            if (data !== "read")
                spreadFrame = requestAnimationFrame(updateSpread);
        });
        book.loadFromHTML(elements);
        elements.forEach((element, index) =>
            book
                .getPage(index)
                .setDensity(element.dataset.density as "hard" | "soft"),
        );
        const restoreCoverDrawing = clipSoftcoverInsidePages(book);
        book.update();
        startPageRef.current = requestedPage;
        pageFlipRef.current = book;
        setPageElements(elements);
        setCurrentPage(book.getCurrentPageIndex());
        setTargetSpread(undefined);
        setSpreadOffset(0);

        return () => {
            cancelAnimationFrame(spreadFrame);
            const index = book.getCurrentPageIndex();
            const indices = getSpreadPageIndices(
                spreads[flipPages[index]?.spreadIndex ?? 0]!,
            );
            if (!indices.includes(startPageRef.current))
                startPageRef.current =
                    indices[0] ??
                    (index < flipPages.length / 2 ? 0 : pageCount - 1);
            pageFlipRef.current = null;
            restoreCoverDrawing();
            book.destroy();
        };
    }, [
        flipPages,
        spreads,
        binding,
        flippingTime,
        pageCount,
        singlePage,
        showMobilePage,
    ]);

    return {
        flipPages,
        spreads,
        mountRef,
        pageFlipRef,
        pageElements,
        currentPage,
        turning: targetSpread !== undefined,
        targetSpread: targetSpread ?? currentSpread,
        spreadOffset,
        visibleSpread,
        renderedPages,
        flipNext,
        flipPrev,
        goToSpread,
        showMobilePage,
    };
}
