import { Box } from "@mui/material";
import { fileCreationPhotoDate } from "ente-media/file-metadata";
import { type CSSProperties, useMemo, useRef, useState } from "react";
import { usePageHidden } from "../hooks/use-page-hidden";
import { PhotoImage } from "./PublicMemoryMedia";
import type { MemoryViewerProps } from "./PublicMemoryViewerShared";
import { SharedMemoryHeader, SharedMemoryLayout } from "./SharedMemoryLayout";
import { Frame, Retry, Stage } from "./SpecialMemory";

export default function ThenAndNowViewer({
    files,
    memoryName,
}: MemoryViewerProps) {
    const hidden = usePageHidden();
    const [split, setSplit] = useState(50);
    const [held, setHeld] = useState(false);
    const [attempt, setAttempt] = useState(0);
    const [thenReady, setThenReady] = useState<boolean>();
    const [nowReady, setNowReady] = useState<boolean>();
    const divider = useRef<HTMLDivElement>(null);
    const drag = useRef({ x: 0, split: 50, width: 1, moved: false, value: 50 });
    const transition = "360ms cubic-bezier(.22, .61, .36, 1)";
    const position = {
        left: "var(--split)",
        transition: held ? "none" : "left " + transition,
    };
    const dates = useMemo(
        () =>
            files.map((file) =>
                fileCreationPhotoDate(file).toLocaleDateString(undefined, {
                    month: "short",
                    day: "numeric",
                    year: "numeric",
                }),
            ),
        [files],
    );
    return (
        <SharedMemoryLayout
            compactLandscape
            header={
                <SharedMemoryHeader
                    key={attempt}
                    title={memoryName}
                    total={1}
                    current={0}
                    duration={11000}
                    paused={hidden || held || !thenReady || !nowReady}
                />
            }
        >
            <Stage>
                {thenReady === false || nowReady === false ? (
                    <Retry
                        onRetry={() => {
                            setThenReady(undefined);
                            setNowReady(undefined);
                            setAttempt(attempt + 1);
                        }}
                    />
                ) : (
                    <Box
                        key={attempt}
                        sx={{
                            width: "min(94cqw, calc(80cqh - 58px))",
                            marginBottom: "20px",
                        }}
                    >
                        <Box
                            sx={{
                                display: "flex",
                                justifyContent: "space-between",
                                mb: "12px",
                                position: "relative",
                                left: "50%",
                                transform: "translateX(-50%)",
                                width: "max(100%, min(250px, 95cqw))",
                                whiteSpace: "nowrap",
                                gap: 1,
                            }}
                        >
                            {dates.map((date, i) => (
                                <Box
                                    key={i}
                                    sx={{
                                        borderRadius: "32px",
                                        padding: "6px 12px",
                                        fontSize: "clamp(11px, 3.5cqw, 14px)",
                                        background: "rgba(255,255,255,.12)",
                                        opacity: (
                                            i === 0
                                                ? split === 0
                                                : split === 100
                                        )
                                            ? 0.5
                                            : 1,
                                    }}
                                >
                                    {date}
                                </Box>
                            ))}
                        </Box>
                        <Frame
                            role="slider"
                            tabIndex={0}
                            aria-label="Compare then and now"
                            aria-valuemin={0}
                            aria-valuemax={100}
                            aria-valuenow={Math.round(split)}
                            aria-valuetext={`${Math.round(split)}% then`}
                            style={{ "--split": `${split}%` } as CSSProperties}
                            sx={{ cursor: "ew-resize" }}
                            onKeyDown={(e) => {
                                const value = (
                                    {
                                        Home: 0,
                                        End: 100,
                                        ArrowLeft: split - 5,
                                        ArrowRight: split + 5,
                                        ArrowUp: split + 5,
                                        ArrowDown: split - 5,
                                    } as Record<string, number>
                                )[e.key];
                                if (value !== undefined) {
                                    e.preventDefault();
                                    setSplit(Math.max(0, Math.min(100, value)));
                                }
                            }}
                            onPointerDown={(e) => {
                                if (!e.isPrimary || e.button !== 0) return;
                                const slider = e.currentTarget;
                                const bounds = slider.getBoundingClientRect();
                                const line =
                                    divider.current!.getBoundingClientRect();
                                const visible =
                                    (100 *
                                        (line.left +
                                            line.width / 2 -
                                            bounds.left)) /
                                    bounds.width;
                                slider.setPointerCapture(e.pointerId);
                                drag.current = {
                                    x: e.clientX,
                                    split: visible,
                                    width: bounds.width,
                                    moved: false,
                                    value: visible,
                                };
                                slider.style.setProperty(
                                    "--split",
                                    `${visible}%`,
                                );
                                setHeld(true);
                            }}
                            onPointerMove={(e) => {
                                if (
                                    !e.currentTarget.hasPointerCapture(
                                        e.pointerId,
                                    )
                                )
                                    return;
                                const d = drag.current;
                                const dx = e.clientX - d.x;
                                if (Math.abs(dx) < 4 && !d.moved) return;
                                d.moved = true;
                                d.value = Math.max(
                                    0,
                                    Math.min(
                                        100,
                                        d.split + (100 * dx) / d.width,
                                    ),
                                );
                                e.currentTarget.style.setProperty(
                                    "--split",
                                    `${d.value}%`,
                                );
                            }}
                            onPointerUp={(e) => {
                                if (
                                    !e.currentTarget.hasPointerCapture(
                                        e.pointerId,
                                    )
                                )
                                    return;
                                const rect =
                                    e.currentTarget.getBoundingClientRect();
                                if (drag.current.moved) return;
                                drag.current.value =
                                    e.clientX < rect.left + rect.width / 2
                                        ? 100
                                        : 0;
                            }}
                            onLostPointerCapture={(e) => {
                                e.currentTarget.style.setProperty(
                                    "--split",
                                    `${drag.current.value}%`,
                                );
                                setSplit(drag.current.value);
                                setHeld(false);
                            }}
                        >
                            <Box
                                sx={{
                                    position: "absolute",
                                    inset: 0,
                                    overflow: "hidden",
                                    borderRadius: "inherit",
                                }}
                            >
                                <PhotoImage
                                    file={files[1]!}
                                    fillFrame
                                    objectFit="cover"
                                    onDisplay={setNowReady}
                                />
                                <div
                                    style={{
                                        position: "absolute",
                                        inset: 0,
                                        clipPath:
                                            "inset(0 calc(100% - var(--split)) 0 0)",
                                        transition: held
                                            ? "none"
                                            : "clip-path " + transition,
                                    }}
                                >
                                    <PhotoImage
                                        file={files[0]!}
                                        fillFrame
                                        objectFit="cover"
                                        onDisplay={setThenReady}
                                    />
                                </div>
                                <Box
                                    ref={divider}
                                    data-testid="comparison-divider"
                                    style={position}
                                    sx={{
                                        position: "absolute",
                                        insetBlock: 0,
                                        width: "3px",
                                        transform: "translateX(-50%)",
                                        background: "white",
                                        opacity:
                                            !held &&
                                            (split === 0 || split === 100)
                                                ? 0
                                                : 1,
                                        boxShadow: "0 0 6px #0005",
                                        pointerEvents: "none",
                                    }}
                                />
                            </Box>
                            <Box
                                style={{
                                    ...position,
                                    left: "clamp(25px, var(--split), 100% - 25px)",
                                }}
                                sx={{
                                    position: "absolute",
                                    bottom: "-10px",
                                    transform: "translateX(-50%)",
                                    width: 50,
                                    height: 22,
                                    background: "white",
                                    borderRadius: 20,
                                    boxShadow: "0 2px 10px #0005",
                                    display: "flex",
                                    gap: "3px",
                                    alignItems: "center",
                                    justifyContent: "center",
                                }}
                            >
                                {[0, 1, 2].map((i) => (
                                    <Box
                                        key={i}
                                        sx={{
                                            height: 10,
                                            width: 2,
                                            borderRadius: 2,
                                            background: "#777",
                                        }}
                                    />
                                ))}
                            </Box>
                        </Frame>
                    </Box>
                )}
            </Stage>
        </SharedMemoryLayout>
    );
}
