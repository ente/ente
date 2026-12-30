import { useBook } from "@/context/book";
import { availablePhotoSpaces } from "@/lib/photoPlacement";
import { useCallback, useRef, useState } from "react";
import type { useAutoScroll } from "./useAutoScroll";

export interface DragInfo {
    pageId: string;
    slotId: string;
}

export type PhotoDragSource =
    ({ kind: "page" } & DragInfo) | { kind: "gallery"; photoId: string };

export type PhotoDropChoice = "add" | "swap" | "cancel";

export function usePhotoDrag(
    containerRef: React.RefObject<HTMLElement | null>,
    autoScroll: ReturnType<typeof useAutoScroll>,
    clearSelection: () => void,
) {
    const { thumbnailUrls, swapPhotos, movePhotoToPage, addPhotoToPage, book } =
        useBook(
            "thumbnailUrls",
            "swapPhotos",
            "movePhotoToPage",
            "addPhotoToPage",
            "book",
        );
    const pagesRef = useRef(book.pages);
    pagesRef.current = book.pages;

    const [dragSourceInfo, setDragSourceInfo] =
        useState<PhotoDragSource | null>(null);
    const dragSourceRef = useRef<PhotoDragSource | null>(null);
    const [dragOverInfo, setDragOverInfo] = useState<DragInfo | null>(null);
    const dragOverRef = useRef<DragInfo | null>(null);
    const [dragOverPageId, setDragOverPageId] = useState<string | null>(null);
    const dragOverPageRef = useRef<string | null>(null);
    const dragGhostRef = useRef<HTMLCanvasElement>(null);
    const [pendingDrop, setPendingDrop] = useState<{
        source: PhotoDragSource;
        target: DragInfo;
    } | null>(null);

    const startDrag = useCallback(
        (e: React.DragEvent, source: PhotoDragSource, photoId: string) => {
            dragSourceRef.current = source;
            setDragSourceInfo(source);
            e.dataTransfer.effectAllowed =
                source.kind === "gallery" ? "copy" : "move";
            e.dataTransfer.setData("text/plain", JSON.stringify(source));
            const thumbUrl = thumbnailUrls.get(photoId);
            if (thumbUrl && dragGhostRef.current) {
                const canvas = dragGhostRef.current;
                const ctx = canvas.getContext("2d");
                const img =
                    source.kind === "gallery"
                        ? e.currentTarget.querySelector("img")!
                        : new window.Image();
                img.src = thumbUrl;
                const size = source.kind === "gallery" ? 128 : 200;
                canvas.width = size;
                canvas.height = size;
                if (ctx && img.complete && img.naturalWidth > 0) {
                    const aspect = img.naturalWidth / img.naturalHeight || 1;
                    const dw = aspect >= 1 ? size : size * aspect;
                    const dh = aspect >= 1 ? size / aspect : size;
                    ctx.clearRect(0, 0, size, size);
                    if (source.kind === "gallery") {
                        ctx.globalAlpha = 0.9;
                        ctx.beginPath();
                        ctx.roundRect(
                            (size - dw) / 2,
                            (size - dh) / 2,
                            dw,
                            dh,
                            8,
                        );
                        ctx.clip();
                    }
                    ctx.drawImage(
                        img,
                        (size - dw) / 2,
                        (size - dh) / 2,
                        dw,
                        dh,
                    );
                    e.dataTransfer.setDragImage(canvas, size / 2, size / 2);
                }
            }

            const onGlobalEnd = () => {
                autoScroll.stop();
                dragSourceRef.current = null;
                dragOverRef.current = null;
                dragOverPageRef.current = null;
                setDragSourceInfo(null);
                setDragOverInfo(null);
                setDragOverPageId(null);
                window.removeEventListener("dragend", onGlobalEnd);
                window.removeEventListener("drop", onGlobalEnd);
            };
            window.addEventListener("dragend", onGlobalEnd);
            window.addEventListener("drop", onGlobalEnd);
        },
        [thumbnailUrls, autoScroll],
    );

    const handleDragStart = useCallback(
        (e: React.DragEvent, pageId: string, slotId: string, photoId: string) =>
            startDrag(e, { kind: "page", pageId, slotId }, photoId),
        [startDrag],
    );

    const handleGalleryDragStart = useCallback(
        (e: React.DragEvent, photoId: string) =>
            startDrag(e, { kind: "gallery", photoId }, photoId),
        [startDrag],
    );

    const handleSlotDragOver = useCallback(
        (e: React.DragEvent, pageId: string, slotId: string) => {
            const source = dragSourceRef.current;
            if (!source) return;
            e.preventDefault();
            e.dataTransfer.dropEffect =
                source.kind === "gallery" ? "copy" : "move";
            const cur = dragOverRef.current;
            if (cur?.pageId !== pageId || cur.slotId !== slotId) {
                const info = { pageId, slotId };
                dragOverRef.current = info;
                setDragOverInfo(info);
            }
            if (dragOverPageRef.current !== null) {
                dragOverPageRef.current = null;
                setDragOverPageId(null);
            }
        },
        [],
    );

    const handleSlotDragLeave = (slotId: string) => {
        if (dragOverRef.current?.slotId !== slotId) return;
        dragOverRef.current = null;
        setDragOverInfo(null);
    };

    const placePhoto = useCallback(
        (source: PhotoDragSource, pageId: string, slotId?: string) => {
            if (source.kind === "gallery")
                addPhotoToPage(source.photoId, pageId, slotId);
            else if (slotId)
                swapPhotos(source.pageId, source.slotId, pageId, slotId);
            else movePhotoToPage(source.pageId, source.slotId, pageId);
            clearSelection();
        },
        [swapPhotos, movePhotoToPage, addPhotoToPage, clearSelection],
    );

    const resolveDrop = (choice: PhotoDropChoice) => {
        if (pendingDrop && choice !== "cancel") {
            const { source, target } = pendingDrop;
            placePhoto(
                source,
                target.pageId,
                choice === "swap" ? target.slotId : undefined,
            );
        }
        setPendingDrop(null);
    };

    const handlePageDragOver = useCallback(
        (e: React.DragEvent, pageId: string) => {
            const source = dragSourceRef.current;
            if (!source) return;
            const pages = pagesRef.current;
            e.preventDefault();
            const isBackCover = pages.at(-1)?.id === pageId;
            const toPage = pages.find((p) => p.id === pageId);
            const hasRoom =
                !isBackCover &&
                toPage &&
                availablePhotoSpaces(toPage, pages[0]?.id === pageId) > 0;
            e.dataTransfer.dropEffect = hasRoom
                ? source.kind === "gallery"
                    ? "copy"
                    : "move"
                : "none";
            const cur = dragOverRef.current;
            if (cur !== null) {
                dragOverRef.current = null;
                setDragOverInfo(null);
            }
            if (
                (source.kind === "gallery" || source.pageId !== pageId) &&
                !isBackCover
            ) {
                if (hasRoom) {
                    if (dragOverPageRef.current !== pageId) {
                        dragOverPageRef.current = pageId;
                        setDragOverPageId(pageId);
                    }
                } else if (dragOverPageRef.current !== null) {
                    dragOverPageRef.current = null;
                    setDragOverPageId(null);
                }
            } else if (dragOverPageRef.current !== null) {
                dragOverPageRef.current = null;
                setDragOverPageId(null);
            }
        },
        [],
    );

    const handleDragEnd = useCallback(() => {
        autoScroll.stop();
        dragSourceRef.current = null;
        dragOverRef.current = null;
        dragOverPageRef.current = null;
        setDragSourceInfo(null);
        setDragOverInfo(null);
        setDragOverPageId(null);
    }, [autoScroll]);

    const handleDrop = useCallback(
        (e: React.DragEvent, pageId: string, slotId?: string) => {
            e.preventDefault();
            const source = dragSourceRef.current;
            handleDragEnd();
            if (!source) return;
            if (
                source.kind === "page" &&
                source.pageId === pageId &&
                (!slotId || source.slotId === slotId)
            )
                return;

            const pages = pagesRef.current;
            const page = pages.find((p) => p.id === pageId);
            if (!page || page === pages.at(-1)) return;
            const isFrontCover = page === pages[0];
            const slot = page.slots[0];
            if (slot?.spread) {
                placePhoto(source, pageId, slot.id);
                return;
            }
            if (
                !isFrontCover &&
                (source.kind === "gallery" || source.pageId !== pageId) &&
                page.slots.length === 1 &&
                slot?.photoId &&
                page.margin === "edge-to-edge"
            ) {
                setPendingDrop({ source, target: { pageId, slotId: slot.id } });
            } else if (slotId || availablePhotoSpaces(page, isFrontCover) > 0) {
                placePhoto(source, pageId, slotId);
            }
        },
        [handleDragEnd, placePhoto],
    );

    const handleContainerDragOver = useCallback(
        (e: React.DragEvent) => {
            if (!dragSourceRef.current) return;
            e.preventDefault();

            const el = containerRef.current;
            if (!el) return;
            const rect = el.getBoundingClientRect();
            const edgeZone = 120;
            const maxSpeed = 30;
            const distFromTop = e.clientY - rect.top;
            const distFromBottom = rect.bottom - e.clientY;

            if (distFromTop < edgeZone) {
                autoScroll.speed.current = -Math.round(
                    maxSpeed * (1 - distFromTop / edgeZone),
                );
                autoScroll.start();
            } else if (distFromBottom < edgeZone) {
                autoScroll.speed.current = Math.round(
                    maxSpeed * (1 - distFromBottom / edgeZone),
                );
                autoScroll.start();
            } else {
                autoScroll.speed.current = 0;
            }
        },
        [containerRef, autoScroll],
    );

    return {
        dragSourceInfo,
        dragOverInfo,
        dragOverPageId,
        handleDragStart,
        handleGalleryDragStart,
        handleSlotDragOver,
        handleSlotDragLeave,
        handleDrop,
        handlePageDragOver,
        awaitingDropChoice: !!pendingDrop,
        galleryDrop: pendingDrop?.source.kind === "gallery",
        resolveDrop,
        handleDragEnd,
        handleContainerDragOver,
        dragGhostRef,
    };
}
