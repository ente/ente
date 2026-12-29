import { useBook } from "@/context/book";
import { fullSpreadRange } from "@/lib/fullSpread";
import { accentGreen } from "@/theme/buttons";
import { useCallback, useRef, useState, type RefObject } from "react";

function setSpreadDragImage(e: React.DragEvent, canvas: HTMLCanvasElement) {
    const row = e.currentTarget.closest("[data-spread-index]")!;
    const [left, right] = row.querySelectorAll<HTMLCanvasElement>(
        "[data-book-page] canvas",
    );
    const size = 120;
    canvas.width = size * 2;
    canvas.height = size;
    const ctx = canvas.getContext("2d")!;
    ctx.drawImage(left!, 0, 0, size, size);
    ctx.drawImage(right!, size, 0, size, size);
    ctx.strokeStyle = accentGreen;
    ctx.lineWidth = 2;
    ctx.strokeRect(1, 1, canvas.width - 2, canvas.height - 2);
    const bounds = left!.getBoundingClientRect();
    const end = right!.getBoundingClientRect().right;
    e.dataTransfer.setDragImage(
        canvas,
        ((e.clientX - bounds.left) * canvas.width) / (end - bounds.left),
        ((e.clientY - bounds.top) * size) / bounds.height,
    );
}

export function usePageDrag(dragImage: RefObject<HTMLCanvasElement | null>) {
    const { book, reorderPages } = useBook("book", "reorderPages");
    const pageCount = book.pages.length;

    const [pageDragSource, setPageDragSource] = useState<number | null>(null);
    const [pageDragTarget, setPageDragTarget] = useState<number | null>(null);
    const pageDragSourceRef = useRef<number | null>(null);

    const handlePageDragStart = useCallback(
        (e: React.DragEvent, pageIndex: number) => {
            if (pageIndex === 0 || pageIndex === pageCount - 1) {
                e.preventDefault();
                return;
            }
            const range = fullSpreadRange(book.pages, pageIndex);
            pageDragSourceRef.current = range.start;
            setPageDragSource(range.start);
            e.dataTransfer.effectAllowed = "move";
            e.dataTransfer.setData(
                "application/x-page-drag",
                String(range.start),
            );
            if (range.start !== range.end)
                setSpreadDragImage(e, dragImage.current!);
        },
        [book.pages, dragImage, pageCount],
    );

    const handlePageDragOverPage = useCallback(
        (e: React.DragEvent, pageIndex: number) => {
            if (pageDragSourceRef.current === null) return;
            if (pageIndex === 0 || pageIndex === pageCount - 1) return;
            e.preventDefault();
            e.dataTransfer.dropEffect = "move";
            setPageDragTarget(fullSpreadRange(book.pages, pageIndex).start);
        },
        [book.pages, pageCount],
    );

    const handlePageDropOnPage = useCallback(
        (e: React.DragEvent, pageIndex: number) => {
            e.preventDefault();
            e.stopPropagation();
            const source = pageDragSourceRef.current;
            const target = fullSpreadRange(book.pages, pageIndex).start;
            if (
                source !== null &&
                source !== target &&
                pageIndex > 0 &&
                pageIndex < pageCount - 1
            ) {
                reorderPages(source, target);
            }
            pageDragSourceRef.current = null;
            setPageDragSource(null);
            setPageDragTarget(null);
        },
        [book.pages, reorderPages, pageCount],
    );

    const handlePageDragEndCleanup = useCallback(() => {
        pageDragSourceRef.current = null;
        setPageDragSource(null);
        setPageDragTarget(null);
    }, []);

    return {
        pageDragSource,
        pageDragTarget,
        pageDragSourceRef,
        handlePageDragStart,
        handlePageDragOverPage,
        handlePageDropOnPage,
        handlePageDragEndCleanup,
    };
}
