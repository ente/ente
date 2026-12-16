import { Box } from "@mui/material";
import { useRef } from "react";
import { PhotoImage } from "./PublicMemoryMedia";
import type { MemoryViewerProps } from "./PublicMemoryViewerShared";

interface ReelProps extends Pick<
    MemoryViewerProps,
    "files" | "currentIndex" | "onSeek"
> {
    onHold: (held: boolean) => void;
}

export function MemoryThumbnailReel({
    files,
    currentIndex,
    onSeek,
    onHold,
}: ReelProps) {
    const start = useRef({ x: 0, index: 0, moved: false });
    const first = Math.max(0, currentIndex - 5);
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
                if (!e.isPrimary || e.button !== 0) return;
                e.currentTarget.setPointerCapture(e.pointerId);
                start.current = {
                    x: e.clientX,
                    index: currentIndex,
                    moved: false,
                };
                onHold(true);
            }}
            onPointerMove={(e) => {
                const reel = e.currentTarget;
                if (!reel.hasPointerCapture(e.pointerId)) return;
                const delta =
                    (start.current.x - e.clientX) / (reel.clientWidth / 8);
                if (Math.abs(delta) > 0.1) start.current.moved = true;
                if (start.current.moved)
                    onSeek(start.current.index + Math.round(delta));
            }}
            onPointerUp={(e) => {
                if (!e.currentTarget.hasPointerCapture(e.pointerId)) return;
                const rect = e.currentTarget.getBoundingClientRect();
                if (!start.current.moved)
                    onSeek(
                        start.current.index +
                            Math.round(
                                8 *
                                    ((e.clientX - rect.left) / rect.width -
                                        0.5),
                            ),
                    );
            }}
            onLostPointerCapture={() => onHold(false)}
        >
            {files.slice(first, currentIndex + 6).map((file, i) => {
                const offset = i + first - currentIndex;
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
                            transition:
                                "left 240ms ease-out, transform 240ms ease-out, opacity 240ms",
                            boxShadow: "0 3px 9px #0005",
                        }}
                        style={{
                            left: `${50 + offset * 12.5}%`,
                            transform: `translate(-50%, ${-50 + offset * offset * 5}%) rotate(${offset * 5}deg) scale(${offset === 0 ? 1.13 : 0.94})`,
                            opacity: offset === 0 ? 1 : 0.74,
                            outline:
                                offset === 0 ? "2px solid white" : undefined,
                        }}
                    >
                        <PhotoImage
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
