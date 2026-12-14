import {
    getMirrorVariant,
    getVariantPreview,
    getVariantsForCount,
    type LayoutVariant,
} from "@/lib/layouts";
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
    photoCount: number;
    currentVariant?: string;
    thumbnails: PhotoThumbnail[];
    onSelect: (variantKey: string) => void;
    isFrontCover?: boolean;
    allowFullSpread?: boolean;
    fullSpreadThumbnailWidth: number;
}

function VariantThumbnail({
    variant,
    isActive,
    thumbnails,
    onClick,
    width = THUMB_W,
}: {
    variant: Pick<LayoutVariant, "key">;
    isActive: boolean;
    thumbnails: PhotoThumbnail[];
    onClick: () => void;
    width?: number;
}) {
    const isFullSpread = variant.key === "1-spread";
    const slots = useMemo(
        () =>
            getVariantPreview(
                variant.key === "1-spread" ? "1-full" : variant.key,
            ),
        [variant.key],
    );
    const isFullBleed = variant.key === "1-full" || isFullSpread;
    const thumbWidth = width;

    return (
        <Box
            component="button"
            type="button"
            aria-label={
                isFullSpread ? "Fill both pages" : `Layout ${variant.key}`
            }
            aria-pressed={isActive}
            onClick={(e) => {
                e.stopPropagation();
                onClick();
            }}
            sx={{
                width: thumbWidth,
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
                const left = (slot.x / 100) * thumbWidth + GAP;
                const top = (slot.y / 100) * THUMB_W + GAP;
                const width = (slot.width / 100) * thumbWidth - GAP * 2;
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

export default function LayoutPicker({
    side,
    photoCount,
    currentVariant,
    thumbnails,
    onSelect,
    isFrontCover = false,
    allowFullSpread = false,
    fullSpreadThumbnailWidth,
}: LayoutPickerProps) {
    const variants = useMemo(
        () =>
            getVariantsForCount(photoCount, isFrontCover).filter(
                (variant) => !isFrontCover || variant.key !== "1-moderate",
            ),
        [photoCount, isFrontCover],
    );

    if (variants.length === 0) return null;

    return (
        <Box
            sx={{
                display: "flex",
                flexDirection: "column",
                gap: 1,
                width: THUMB_W,
                alignItems: side === "left" ? "flex-end" : "flex-start",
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
            {allowFullSpread && (
                <VariantThumbnail
                    variant={{ key: "1-spread" }}
                    isActive={currentVariant === "1-spread"}
                    thumbnails={thumbnails}
                    onClick={() => onSelect("1-spread")}
                    width={fullSpreadThumbnailWidth}
                />
            )}
        </Box>
    );
}
