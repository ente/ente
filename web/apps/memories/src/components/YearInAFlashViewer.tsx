import { PauseIcon, PlayIcon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, CircularProgress, IconButton } from "@mui/material";
import { fileCreationPhotoDate } from "ente-media/file-metadata";
import { useEffect, useEffectEvent, useMemo, useRef, useState } from "react";
import { usePageHidden } from "../hooks/use-page-hidden";
import { MemoryThumbnailReel } from "./MemoryThumbnailReel";
import { PhotoImage } from "./PublicMemoryMedia";
import type { MemoryViewerProps } from "./PublicMemoryViewerShared";
import { SharedMemoryHeader, SharedMemoryLayout } from "./SharedMemoryLayout";
import { Frame, Retry, Stage } from "./SpecialMemory";

function pace(index: number, count: number) {
    const progress = index / Math.max(1, count - 1);
    return Math.round(380 + 520 * (1 - Math.sin(Math.PI * progress)) ** 2);
}

function monthProgress(dates: Date[]) {
    const totals = Array<number>(12).fill(0);
    const seen = Array<number>(12).fill(0);
    for (const date of dates) totals[date.getMonth()]!++;
    return dates.map((date) => {
        const month = date.getMonth();
        seen[month]!++;
        return totals.map((count, i) =>
            count ? seen[i]! / count : Number(i < month),
        );
    });
}

type Status = "original" | "ready" | "fallback" | "failed";

const isReady = (status: Status | undefined) =>
    status === "ready" || status === "original";

export default function YearInAFlashViewer({
    files,
    currentIndex,
    memoryName,
    onSeek,
}: MemoryViewerProps) {
    const [status, setStatus] = useState<Record<number, Status>>({});
    const [attempt, setAttempt] = useState(0);
    const [paused, setPaused] = useState(false);
    const [held, setHeld] = useState(false);
    const [finished, setFinished] = useState(false);
    const [started, setStarted] = useState(false);
    const [elapsedIndex, setElapsedIndex] = useState<number>();
    const trail = useRef({ at: currentIndex, back: false });
    const downAt = useRef(0);
    const hidden = usePageHidden();

    const dates = useMemo(() => files.map(fileCreationPhotoDate), [files]);
    const progress = useMemo(() => monthProgress(dates), [dates]);

    const count = files.length;
    const first = Math.max(0, currentIndex - 7);
    let nextIndex = currentIndex + 1;
    while (status[nextIndex] === "failed") nextIndex++;
    const end = Math.min(count, Math.max(currentIndex + 11, nextIndex + 1));
    const ready = isReady(status[currentIndex]);
    const failed = status[currentIndex] === "failed";
    const allFailed = files.every((_, i) => status[i] === "failed");
    const isLast = nextIndex === count;
    const nextReady = isReady(status[nextIndex]);
    const playing =
        ready && started && !paused && !held && !hidden && !finished;

    const sourceFor = (index: number) => {
        const state = status[index];
        if (state === "failed") return;
        return state === "fallback" || state === "original"
            ? "original"
            : "thumbnail";
    };

    const duration = pace(currentIndex, count);
    const fade = Math.min(420, Math.round(duration * 0.75));
    const date = dates[currentIndex]!;
    const month = date.toLocaleDateString(undefined, { month: "long" });

    useEffect(() => {
        if (started) return;
        const frames = Object.values(status);
        const loaded = frames.filter(isReady).length;
        const available = end - frames.filter((s) => s === "failed").length;
        if (loaded >= Math.min(6, available)) setStarted(true);
    }, [started, status, end]);

    useEffect(() => {
        const { at } = trail.current;
        if (at !== currentIndex)
            trail.current = { at: currentIndex, back: currentIndex < at };
        if (!failed) return;
        const previousIndex = trail.current.back
            ? files
                  .slice(0, currentIndex)
                  .findLastIndex((_, i) => status[i] !== "failed")
            : -1;
        if (previousIndex !== -1) onSeek(previousIndex);
        else if (!isLast) onSeek(nextIndex);
        else {
            const lastReady = files.findLastIndex((_, i) => isReady(status[i]));
            if (lastReady >= 0) {
                onSeek(lastReady);
                setFinished(true);
            }
        }
    }, [currentIndex, failed, files, isLast, nextIndex, onSeek, status]);

    useEffect(() => {
        if (!playing) return;
        const timer = window.setTimeout(
            () => setElapsedIndex(currentIndex),
            isLast ? 4200 : duration,
        );
        return () => {
            window.clearTimeout(timer);
            setElapsedIndex(undefined);
        };
    }, [playing, currentIndex, isLast, duration]);

    useEffect(() => {
        if (!playing || elapsedIndex !== currentIndex) return;
        if (isLast) setFinished(true);
        else if (nextReady) onSeek(nextIndex);
    }, [
        playing,
        elapsedIndex,
        currentIndex,
        isLast,
        nextReady,
        nextIndex,
        onSeek,
    ]);

    const seek = (i: number) => {
        setFinished(false);
        setStarted(true);
        onSeek(i);
    };

    const toggle = () => {
        if (finished) {
            seek(0);
            setPaused(false);
        } else setPaused((p) => !p);
    };

    const handleRetry = () => {
        setAttempt(attempt + 1);
        setStatus({});
        setStarted(false);
        onSeek(0);
    };

    const handleDisplay = (
        index: number,
        source: "thumbnail" | "original",
        available: boolean,
    ) => {
        const success = source === "original" ? "original" : "ready";
        const failure = source === "original" ? "failed" : "fallback";
        const value = available ? success : failure;
        setStatus((prev) => {
            if (prev[index] === value || prev[index] === "failed") return prev;
            return { ...prev, [index]: value };
        });
    };

    const handleKey = useEffectEvent((event: KeyboardEvent) => {
        if (
            event.altKey ||
            event.metaKey ||
            event.ctrlKey ||
            event.target instanceof HTMLAnchorElement
        )
            return;
        switch (event.key) {
            case "ArrowRight":
            case "ArrowUp":
                seek(currentIndex + 1);
                break;
            case "ArrowLeft":
            case "ArrowDown":
                seek(currentIndex - 1);
                break;
            case "Home":
                seek(0);
                break;
            case "End":
                seek(count - 1);
                break;
            case " ":
                if (event.target instanceof HTMLButtonElement) return;
                toggle();
                break;
            default:
                return;
        }
        event.preventDefault();
    });

    useEffect(() => {
        const onKey = (event: KeyboardEvent) => handleKey(event);
        window.addEventListener("keydown", onKey);
        return () => window.removeEventListener("keydown", onKey);
    }, []);

    return (
        <SharedMemoryLayout
            compactLandscape
            header={
                <SharedMemoryHeader
                    title={memoryName}
                    date={date.toLocaleDateString(undefined, {
                        month: "long",
                        day: "numeric",
                    })}
                    total={12}
                    current={date.getMonth()}
                    fills={progress[currentIndex]}
                    paused={paused}
                    duration={duration}
                />
            }
        >
            <Stage
                sx={{
                    "--reel-gap": { xs: "28px", sm: "12px" },
                    "--reel-height": {
                        xs: "clamp(64px, 25cqh, 128px)",
                        md: "clamp(64px, 28cqh, 144px)",
                    },
                }}
            >
                {allFailed ? (
                    <Retry onRetry={handleRetry} />
                ) : (
                    <>
                        <Frame
                            key={attempt}
                            sx={{
                                width: "min(100cqw - 40px, calc((100cqh - var(--reel-height) - var(--reel-gap)) * 0.8))",
                                borderRadius: "14px",
                                overflow: "hidden",
                                cursor: "pointer",
                            }}
                            onPointerDown={(e) => {
                                if (
                                    e.button !== 0 ||
                                    !e.isPrimary ||
                                    (e.target instanceof Element &&
                                        e.target.closest("button"))
                                )
                                    return;
                                e.currentTarget.setPointerCapture(e.pointerId);
                                downAt.current = performance.now();
                                setHeld(true);
                            }}
                            onPointerUp={(e) => {
                                if (
                                    e.currentTarget.hasPointerCapture(
                                        e.pointerId,
                                    ) &&
                                    performance.now() - downAt.current < 300
                                )
                                    toggle();
                            }}
                            onLostPointerCapture={() => setHeld(false)}
                        >
                            {files.slice(first, end).map((file, i) => {
                                const index = first + i;
                                const source = sourceFor(index);
                                if (!source) return null;
                                const active = index === currentIndex;
                                return (
                                    <Box
                                        key={file.id}
                                        aria-hidden={!active}
                                        sx={{
                                            position: "absolute",
                                            inset: 0,
                                            pointerEvents: "none",
                                        }}
                                        style={{
                                            opacity: active ? 1 : 0,
                                            transition: held
                                                ? "none"
                                                : `opacity ${fade}ms ease-in-out`,
                                        }}
                                    >
                                        <PhotoImage
                                            file={file}
                                            fillFrame
                                            objectFit="cover"
                                            thumbnailOnly={
                                                source === "thumbnail"
                                            }
                                            originalOnly={source === "original"}
                                            showLoadingOverlay={false}
                                            onDisplay={(available) =>
                                                handleDisplay(
                                                    index,
                                                    source,
                                                    available,
                                                )
                                            }
                                        />
                                    </Box>
                                );
                            })}
                            {(!started || !ready) && (
                                <CircularProgress
                                    color="inherit"
                                    sx={{
                                        position: "absolute",
                                        top: "45%",
                                        left: "45%",
                                    }}
                                />
                            )}
                            <Box
                                sx={{
                                    position: "absolute",
                                    inset: "auto 0 0",
                                    background:
                                        "linear-gradient(transparent,#0009)",
                                    pt: "18%",
                                    pb: "8%",
                                    textAlign: "center",
                                    fontSize: "clamp(10px, 4cqh, 16px)",
                                    fontWeight: 700,
                                    letterSpacing: 3,
                                    textTransform: "uppercase",
                                    pointerEvents: "none",
                                }}
                            >
                                <Box
                                    key={month}
                                    sx={{
                                        "@keyframes roll": {
                                            from: {
                                                opacity: 0,
                                                transform: "translateY(8px)",
                                            },
                                            to: {
                                                opacity: 1,
                                                transform: "translateY(0)",
                                            },
                                        },
                                        animation: held
                                            ? "none"
                                            : "roll 280ms ease-out",
                                    }}
                                >
                                    {month}
                                </Box>
                            </Box>
                            <IconButton
                                aria-label={
                                    finished
                                        ? "Restart memories"
                                        : paused
                                          ? "Resume playback"
                                          : "Pause playback"
                                }
                                onClick={toggle}
                                sx={{
                                    position: "absolute",
                                    backgroundColor: "#0006",
                                    width: 44,
                                    height: 44,
                                    top: 12,
                                    right: 12,
                                    "&:hover": { backgroundColor: "#0009" },
                                }}
                            >
                                <HugeiconsIcon
                                    icon={
                                        paused || finished
                                            ? PlayIcon
                                            : PauseIcon
                                    }
                                    size={24}
                                    color="white"
                                    strokeWidth={2}
                                />
                            </IconButton>
                        </Frame>
                        <Box
                            sx={{
                                width: "min(100%, calc(var(--reel-height) * 380 / 128))",
                                mt: "var(--reel-gap)",
                                display: "flex",
                                justifyContent: "center",
                            }}
                        >
                            <MemoryThumbnailReel
                                files={files}
                                currentIndex={currentIndex}
                                onSeek={seek}
                                onHold={setHeld}
                                sourceFor={sourceFor}
                            />
                        </Box>
                    </>
                )}
            </Stage>
        </SharedMemoryLayout>
    );
}
