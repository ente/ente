import { Tick02Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, styled } from "@mui/material";
import log from "ente-base/log";
import { downloadManager } from "ente-gallery/services/download";
import type { EnteFile } from "ente-media/file";
import {
    LoadingThumbnail,
    StaticThumbnail,
} from "ente-new/photos/components/PlaceholderThumbnails";
import { BaseTileButton } from "ente-new/photos/components/Tiles";
import { memo, useEffect, useId, useState } from "react";
import { FixedSizeList, type ListChildComponentProps } from "react-window";

interface PhotoSelectionGridProps {
    width: number;
    height: number;
    photos: EnteFile[];
    selectedFileIDs: ReadonlySet<number>;
    badge?: { fileID: number; label: string };
    disabled?: boolean;
    onSelect: (fileID: number) => void;
}

const tileSize = 148;
const gap = 10;
const padding = 24;

// A virtualized selection grid without the gallery's interactions.
export const PhotoSelectionGrid = ({
    width,
    height,
    ...selection
}: PhotoSelectionGridProps) => {
    const availableWidth = Math.max(1, width - 2 * padding);
    const columns = Math.min(
        4,
        Math.max(1, Math.floor((availableWidth + gap) / (tileSize + gap))),
    );
    const size = Math.min(tileSize, availableWidth);

    return (
        <FixedSizeList
            width={width}
            height={height}
            itemCount={Math.ceil(selection.photos.length / columns)}
            itemSize={size + gap}
            itemData={{ ...selection, columns, size }}
            overscanCount={2}
            useIsScrolling
        >
            {PhotoRow}
        </FixedSizeList>
    );
};

type RowData = Omit<PhotoSelectionGridProps, "width" | "height"> & {
    columns: number;
    size: number;
};

const PhotoRow = ({
    index,
    style,
    isScrolling,
    data,
}: ListChildComponentProps<RowData>) => {
    const {
        photos,
        columns,
        size,
        selectedFileIDs,
        badge,
        disabled,
        onSelect,
    } = data;
    return (
        <Box
            style={style}
            sx={{
                display: "flex",
                gap: `${gap}px`,
                px: `${padding}px`,
                boxSizing: "border-box",
            }}
        >
            {photos
                .slice(index * columns, (index + 1) * columns)
                .map((file) => (
                    <PhotoCard
                        key={file.id}
                        file={file}
                        size={size}
                        isScrolling={Boolean(isScrolling)}
                        selected={selectedFileIDs.has(file.id)}
                        badgeLabel={
                            file.id === badge?.fileID ? badge.label : undefined
                        }
                        disabled={!!disabled}
                        onSelect={onSelect}
                    />
                ))}
        </Box>
    );
};

interface PhotoCardProps {
    file: EnteFile;
    size: number;
    isScrolling: boolean;
    selected: boolean;
    badgeLabel: string | undefined;
    disabled: boolean;
    onSelect: (fileID: number) => void;
}

const PhotoCard = memo(
    ({
        file,
        size,
        isScrolling,
        selected,
        badgeLabel,
        disabled,
        onSelect,
    }: PhotoCardProps) => {
        const badgeID = useId();
        // The row keys each card by file ID, so its thumbnail state cannot cross files.
        const [imageURL, setImageURL] = useState<string | null>();

        useEffect(() => {
            if (file.metadata.hasStaticThumbnail) return;
            let cancelled = false;
            void downloadManager
                .renderableThumbnailURL(file, isScrolling)
                .then((url) => {
                    if (!cancelled && url) {
                        setImageURL(url);
                    }
                })
                .catch((error: unknown) => {
                    if (!cancelled) {
                        setImageURL(null);
                        log.warn("Failed to fetch thumbnail", error);
                    }
                });
            return () => {
                cancelled = true;
            };
        }, [file, isScrolling]);

        return (
            <PhotoButton
                type="button"
                aria-label={file.metadata.title}
                aria-pressed={selected}
                aria-describedby={badgeLabel ? badgeID : undefined}
                disabled={disabled}
                onClick={() => onSelect(file.id)}
                sx={{ width: size, height: size }}
            >
                {file.metadata.hasStaticThumbnail || imageURL === null ? (
                    <StaticThumbnail fileType={file.metadata.fileType} />
                ) : imageURL ? (
                    <img src={imageURL} alt="" />
                ) : (
                    <LoadingThumbnail />
                )}
                {selected && (
                    <Box
                        sx={{
                            position: "absolute",
                            inset: 0,
                            border: "3px solid #08c225",
                            borderRadius: "inherit",
                            pointerEvents: "none",
                        }}
                    >
                        <Box
                            sx={{
                                position: "absolute",
                                top: 7,
                                right: 7,
                                width: 26,
                                height: 26,
                                boxSizing: "border-box",
                                borderRadius: "50%",
                                bgcolor: "#08c225",
                                border: "2px solid #fff",
                                display: "grid",
                                placeItems: "center",
                            }}
                        >
                            <HugeiconsIcon
                                icon={Tick02Icon}
                                size={13}
                                strokeWidth={3}
                                color="#fff"
                                aria-hidden
                            />
                        </Box>
                    </Box>
                )}
                {badgeLabel && (
                    <Box
                        id={badgeID}
                        sx={{
                            position: "absolute",
                            bottom: 10,
                            left: 10,
                            px: "11px",
                            py: "4px",
                            borderRadius: "10px",
                            bgcolor: "rgba(0 0 0 / 0.55)",
                            color: "#fff",
                            fontSize: 10,
                            fontWeight: 500,
                            lineHeight: "12px",
                            pointerEvents: "none",
                        }}
                    >
                        {badgeLabel}
                    </Box>
                )}
            </PhotoButton>
        );
    },
);

const PhotoButton = styled(BaseTileButton)({
    flexShrink: 0,
    borderRadius: "12px",
    "& > div": { borderRadius: "inherit" },
    "&:focus-visible": {
        outline: "2px solid currentColor",
        outlineOffset: "-5px",
    },
    "&:disabled": { cursor: "default" },
});
