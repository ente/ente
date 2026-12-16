import { Box, useMediaQuery } from "@mui/material";
import { memo, useLayoutEffect, useRef, useState } from "react";
import { PhotoImage } from "./PublicMemoryMedia";
import type { MemoryViewerProps } from "./PublicMemoryViewerShared";

const Thumbnail = memo(PhotoImage);
const radius = 190;
const perspective = 460;
const angleStep = 0.36;
const maxAngle = 1.5;
const reelWidth = radius * 2;
const units = (px: number) => `${(100 * px) / reelWidth}cqw`;

function nearestFrame(position: number, count: number, x: number) {
    let nearest = Math.round(position);
    let distance = Infinity;
    for (
        let i = Math.max(0, nearest - 4);
        i <= Math.min(count - 1, Math.round(position) + 4);
        i++
    ) {
        const angle = (i - position) * angleStep;
        if (Math.abs(angle) > maxAngle) continue;
        const depth = (1 - Math.cos(angle)) * radius;
        const projected =
            (Math.sin(angle) * radius * perspective) / (perspective + depth);
        if (Math.abs(x - projected) < distance) {
            nearest = i;
            distance = Math.abs(x - projected);
        }
    }
    return nearest;
}

interface ReelProps extends Pick<
    MemoryViewerProps,
    "files" | "currentIndex" | "onSeek"
> {
    onHold: (held: boolean) => void;
    sourceFor: (index: number) => "original" | "thumbnail" | undefined;
}

export function MemoryThumbnailReel({
    files,
    currentIndex,
    onSeek,
    onHold,
    sourceFor,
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
    const first = Math.max(0, Math.ceil(position - maxAngle / angleStep));
    const end = Math.floor(position + maxAngle / angleStep) + 1;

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
                width: "100%",
                aspectRatio: `${reelWidth} / 128`,
                containerType: "inline-size",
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
                    step: (reel.getBoundingClientRect().width * 84) / reelWidth,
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
                    const x =
                        ((e.clientX - rect.left - rect.width / 2) * reelWidth) /
                        rect.width;
                    const target = nearestFrame(focus.current, files.length, x);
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
            {files.slice(first, end).map((file, i) => {
                const source = sourceFor(i + first);
                if (!source) return null;
                const offset = i + first - position;
                const angle = offset * angleStep;
                const facing = Math.cos(angle);
                const proximity = Math.max(0, 1 - Math.abs(offset));
                const scale = 1 + 0.16 * proximity ** 2 * (3 - 2 * proximity);
                const x = Math.sin(angle) * radius;
                const z = (facing - 1) * radius;
                return (
                    <Box
                        key={file.id}
                        aria-current={i + first === currentIndex}
                        sx={{
                            position: "absolute",
                            top: "40%",
                            left: "50%",
                            width: units(60),
                            aspectRatio: "4 / 5",
                            borderRadius: units(9),
                            overflow: "hidden",
                            pointerEvents: "none",
                            background: "#1a1a1a",
                            WebkitBoxReflect: `below ${units(6)} linear-gradient(transparent 55%, rgba(0,0,0,.18))`,
                            outline: "0.5px solid #ffffff26",
                            "&[aria-current=true]": {
                                outline: "2px solid white",
                            },
                        }}
                        style={{
                            transform: `translate(-50%, -50%) perspective(${units(perspective)}) translate3d(${units(x)},${units(4.3)},${units(z)}) rotateY(${angle}rad) scale(${scale})`,
                            opacity: 0.15 + 0.85 * facing ** 1.6,
                            filter: `brightness(${0.45 + 0.55 * facing ** 2})`,
                            zIndex: Math.round(100 * facing),
                        }}
                    >
                        <Thumbnail
                            file={file}
                            thumbnailOnly={source === "thumbnail"}
                            originalOnly={source === "original"}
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
