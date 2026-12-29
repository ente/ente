import {
    defaultVariantKeyForCount,
    getMirrorVariant,
    getVariantPreview,
    getVariantsForCount,
    marginLabels,
    pageMargins,
    type LayoutVariant,
    type PageMargin,
} from "@/lib/layouts";
import type { BookPage } from "@/lib/types";
import { editorToolbarButtonSx } from "@/theme/buttons";
import { thumbnailShadow, uiColors } from "@/theme/colors";
import { Box } from "@mui/material";
import { useMemo } from "react";

const THUMB_W = 44;

interface PhotoThumbnail {
    url: string;
    rotation: number;
}

interface LayoutPickerProps {
    side: "left" | "right";
    page: BookPage;
    thumbnails: PhotoThumbnail[];
    onSelect: (variantKey: string, margin?: PageMargin) => void;
    allowFullSpread?: boolean;
}

function VariantThumbnail({
    variant,
    isActive,
    thumbnails,
    onClick,
    margin,
}: {
    variant: Pick<LayoutVariant, "key">;
    isActive: boolean;
    thumbnails: PhotoThumbnail[];
    onClick: () => void;
    margin?: PageMargin;
}) {
    const slots = useMemo(
        () => getVariantPreview(variant.key, margin),
        [variant.key, margin],
    );
    const isFullBleed = variant.key === "1-full" || margin === "edge-to-edge";

    return (
        <Box
            component="button"
            type="button"
            aria-label={`Layout ${variant.key}`}
            aria-pressed={isActive}
            onClick={(e) => {
                e.stopPropagation();
                onClick();
            }}
            sx={{
                width: THUMB_W,
                height: THUMB_W,
                p: 0,
                border: 0,
                bgcolor: uiColors.paper,
                borderRadius: 0.5,
                position: "relative",
                overflow: "hidden",
                cursor: "pointer",
                flexShrink: 0,
                boxShadow: thumbnailShadow,
                outline: isActive
                    ? "2px solid #08C225"
                    : "2px solid transparent",
                transition: "outline-color 0.15s",
                "&:hover": {
                    outline: isActive
                        ? "2px solid #08C225"
                        : `2px solid ${uiColors.muted}`,
                },
            }}
        >
            {slots.map((slot, i) => {
                const thumbnail = thumbnails[i];
                const rotation = thumbnail?.rotation ?? 0;
                const sideways = rotation % 180 !== 0;
                const GAP = isFullBleed ? 0 : 1.5;
                const left = (slot.x / 100) * THUMB_W + GAP;
                const top = (slot.y / 100) * THUMB_W + GAP;
                const width = (slot.width / 100) * THUMB_W - GAP * 2;
                const height = (slot.height / 100) * THUMB_W - GAP * 2;
                return (
                    <Box
                        key={i}
                        sx={{
                            position: "absolute",
                            left: `${left}px`,
                            top: `${top}px`,
                            width: `${width}px`,
                            height: `${height}px`,
                            bgcolor: thumbnail?.url ? undefined : "#b0b0b0",
                            borderRadius: isFullBleed ? 0 : "1px",
                            overflow: "hidden",
                        }}
                    >
                        {thumbnail?.url && (
                            <img
                                src={thumbnail.url}
                                alt=""
                                style={{
                                    position: "absolute",
                                    left: "50%",
                                    top: "50%",
                                    width: sideways ? height : width,
                                    height: sideways ? width : height,
                                    transform: `translate(-50%, -50%) rotate(${rotation}deg)`,
                                    objectFit: "cover",
                                    display: "block",
                                }}
                            />
                        )}
                    </Box>
                );
            })}
        </Box>
    );
}

type MarginMode = PageMargin | "two-page";

function MarginButton({
    mode,
    allowFullSpread,
    onChange,
}: {
    mode: MarginMode;
    allowFullSpread: boolean;
    onChange: (mode: MarginMode) => void;
}) {
    const modes: readonly MarginMode[] = allowFullSpread
        ? [...pageMargins, "two-page"]
        : pageMargins;
    const nextMode = modes[(modes.indexOf(mode) + 1) % modes.length]!;
    return (
        <Box
            component="button"
            type="button"
            aria-label={`Margins: ${marginLabels[mode]}. Switch to ${marginLabels[nextMode]}`}
            onClick={(event) => {
                event.stopPropagation();
                onChange(nextMode);
            }}
            sx={{
                ...editorToolbarButtonSx,
                width: THUMB_W,
                flexShrink: 0,
                border: 0,
                borderRadius: "12px",
                p: 0,
                display: "grid",
                placeContent: "center",
                justifyItems: "center",
                gap: "4px",
                cursor: "pointer",
            }}
        >
            <Box
                aria-hidden
                sx={{
                    width: mode === "two-page" ? 28 : 20,
                    height: 20,
                    boxSizing: "border-box",
                    border: "1.5px solid currentColor",
                    borderRadius: "3px",
                    overflow: "hidden",
                    padding:
                        mode === "standard"
                            ? "4px"
                            : mode === "narrow"
                              ? "2px"
                              : 0,
                    display: "flex",
                    gap: "2px",
                }}
            >
                <Box
                    sx={{
                        flex: 1,
                        bgcolor: "currentColor",
                        borderRadius: mode === "two-page" ? 0 : "1.5px",
                    }}
                />
                {mode === "two-page" && (
                    <Box sx={{ flex: 1, bgcolor: "currentColor" }} />
                )}
            </Box>
            <Box aria-hidden sx={{ display: "flex", gap: "3px" }}>
                {modes.map((item) => (
                    <Box
                        key={item}
                        sx={{
                            width: 3,
                            height: 3,
                            borderRadius: "50%",
                            bgcolor: "currentColor",
                            opacity: item === mode ? 1 : 0.35,
                        }}
                    />
                ))}
            </Box>
        </Box>
    );
}

export default function LayoutPicker({
    side,
    page,
    thumbnails,
    onSelect,
    allowFullSpread = false,
}: LayoutPickerProps) {
    const photoCount = thumbnails.length;
    const margin = page.margin ?? "standard";
    const mode = page.slots[0]?.spread ? "two-page" : margin;
    const currentVariant = photoCount === 1 ? "1-moderate" : page.layoutVariant;
    const variants = useMemo(
        () =>
            getVariantsForCount(photoCount).filter(
                (variant) => variant.key !== "1-full",
            ),
        [photoCount],
    );

    if (variants.length === 0) return null;

    return (
        <Box
            data-page-control
            sx={{
                minHeight: 0,
                display: "flex",
                flexDirection: "column",
                gap: 1,
                width: THUMB_W,
                alignItems: side === "left" ? "flex-end" : "flex-start",
            }}
        >
            <Box
                sx={{
                    display: "flex",
                    flexDirection: "column",
                    gap: 1,
                    minHeight: 0,
                    overflowY: "auto",
                    p: "2px",
                    m: "-2px",
                }}
            >
                {variants.map((v) => {
                    const mirrorOfCurrent = currentVariant
                        ? getMirrorVariant(currentVariant)
                        : undefined;
                    const isActive =
                        v.key === currentVariant || v.key === mirrorOfCurrent;
                    return (
                        <VariantThumbnail
                            key={v.key}
                            variant={v}
                            isActive={isActive}
                            thumbnails={thumbnails}
                            margin={
                                mode === "two-page" ? "edge-to-edge" : margin
                            }
                            onClick={() => {
                                if (isActive) {
                                    const mirror = getMirrorVariant(
                                        currentVariant!,
                                    );
                                    if (mirror) onSelect(mirror);
                                } else {
                                    onSelect(v.key);
                                }
                            }}
                        />
                    );
                })}
            </Box>
            <MarginButton
                mode={mode}
                allowFullSpread={allowFullSpread}
                onChange={(next) => {
                    if (next === "two-page") onSelect("1-spread");
                    else
                        onSelect(
                            currentVariant ??
                                defaultVariantKeyForCount(photoCount),
                            next,
                        );
                }}
            />
        </Box>
    );
}
