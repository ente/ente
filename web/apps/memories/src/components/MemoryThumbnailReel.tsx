import { Box, useMediaQuery } from "@mui/material";
import { memo, useLayoutEffect, useRef, useState } from "react";
import { PhotoImage } from "./PublicMemoryMedia";
import type { MemoryViewerProps } from "./PublicMemoryViewerShared";

const Thumbnail = memo(PhotoImage);
const slots = 8;

interface ReelProps extends Pick<
    MemoryViewerProps,
    "files" | "currentIndex" | "onSeek"
> {
    onHold: (held: boolean) => void;
    onDragStart: () => void;
}

export function MemoryThumbnailReel({
    files,
    currentIndex,
    onSeek,
    onHold,
    onDragStart,
}: ReelProps) {
    const drag = useRef<{
        pointerId: number;
        x: number;
        step: number;
        moved: boolean;
    } | null>(null);
    const [position, setPosition] = useState(currentIndex);
    const focus = useRef(currentIndex);
    const [dragging, setDragging] = useState(false);
    const reducedMotion = useMediaQuery("(prefers-reduced-motion: reduce)");
    const first = Math.max(0, Math.round(position) - 5);

    useLayoutEffect(() => {
        if (dragging) return;
        const from = focus.current;
        const distance = currentIndex - from;
        if (!distance) return;
        if (reducedMotion || Math.abs(distance) > 1) {
            focus.current = currentIndex;
            setPosition(currentIndex);
            return;
        }
        const start = performance.now();
        let frame: number;
        const settle = (now: number) => {
            const t = Math.min(1, Math.max(0, (now - start) / 160));
            focus.current = currentIndex - distance * (1 - t) ** 3;
            setPosition(focus.current);
            if (t < 1) frame = requestAnimationFrame(settle);
        };
        frame = requestAnimationFrame(settle);
        return () => cancelAnimationFrame(frame);
    }, [currentIndex, dragging, reducedMotion]);

    const move = (x: number) => {
        const gesture = drag.current;
        if (!gesture) return;
        const dx = gesture.x - x;
        if (!gesture.moved && Math.abs(dx) < 4) return;
        if (!gesture.moved) onDragStart();
        gesture.moved = true;
        gesture.x = x;
        const next = Math.max(
            0,
            Math.min(files.length - 1, focus.current + dx / gesture.step),
        );
        if (Math.round(next) !== Math.round(focus.current))
            onSeek(Math.round(next));
        focus.current = next;
        setPosition(next);
    };
    return (
        <Box
            role="slider"
            tabIndex={0}
            aria-label="Seek through photos"
            aria-valuemin={1}
            aria-valuemax={files.length}
            aria-valuenow={currentIndex + 1}
            sx={{
                position: "relative",
                height: "100%",
                width: "min(100%, 620px)",
                touchAction: "none",
                cursor: "grab",
                overflow: "hidden",
                maskImage:
                    "linear-gradient(to right, transparent, black 14%, black 86%, transparent)",
                "&:active": { cursor: "grabbing" },
            }}
            onPointerDown={(e) => {
                if (!e.isPrimary || e.button !== 0 || drag.current) return;
                const reel = e.currentTarget;
                reel.setPointerCapture(e.pointerId);
                drag.current = {
                    pointerId: e.pointerId,
                    x: e.clientX,
                    step: reel.getBoundingClientRect().width / slots,
                    moved: false,
                };
                setDragging(true);
                onHold(true);
            }}
            onPointerMove={(e) => {
                if (drag.current?.pointerId === e.pointerId) move(e.clientX);
            }}
            onPointerUp={(e) => {
                const gesture = drag.current;
                if (gesture?.pointerId !== e.pointerId) return;
                move(e.clientX);
                if (!gesture.moved) {
                    const rect = e.currentTarget.getBoundingClientRect();
                    const offset =
                        (e.clientX - rect.left - rect.width / 2) / gesture.step;
                    const target = Math.max(
                        0,
                        Math.min(
                            files.length - 1,
                            Math.round(focus.current + offset),
                        ),
                    );
                    focus.current = target;
                    setPosition(target);
                    onSeek(target);
                } else onSeek(Math.round(focus.current));
            }}
            onLostPointerCapture={(e) => {
                if (drag.current?.pointerId !== e.pointerId) return;
                drag.current = null;
                setDragging(false);
                onHold(false);
            }}
        >
            {files.slice(first, Math.round(position) + 6).map((file, i) => {
                const offset = i + first - position;
                const emphasis = Math.max(0, 1 - Math.abs(offset));
                return (
                    <Box
                        key={file.id}
                        sx={{
                            position: "absolute",
                            top: "41%",
                            left: "50%",
                            height: "64%",
                            aspectRatio: "4 / 5",
                            maxWidth: "11%",
                            borderRadius: "14%",
                            overflow: "hidden",
                            pointerEvents: "none",
                            boxShadow: "0 3px 9px #0005",
                        }}
                        style={{
                            left: `${50 + (offset * 100) / slots}%`,
                            transform: `translate(-50%, ${-50 + offset * offset * 5}%) rotate(${offset * 5}deg) scale(${0.94 + 0.19 * emphasis})`,
                            opacity: 0.74 + 0.26 * emphasis,
                            outline:
                                Math.round(position) === i + first
                                    ? "2px solid white"
                                    : undefined,
                        }}
                    >
                        <Thumbnail
                            file={file}
                            thumbnailOnly
                            fillFrame
                            objectFit="cover"
                            showLoadingOverlay={false}
                        />
                    </Box>
                );
            })}
        </Box>
    );
}
