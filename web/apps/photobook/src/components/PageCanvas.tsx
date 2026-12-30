import { useBookSelector } from "@/context/book";
import { usesCoverTitle } from "@/lib/coverTitle";
import { getCachedImage, loadImageCached } from "@/lib/imageCache";
import { getPhotoDrawLayout } from "@/lib/photoCrop";
import {
    CAPTION_FONT_WEIGHT,
    CAPTION_TEXT_COLOR,
    CENTER_TEXT_FONT_WEIGHT,
    getBrandingLayout,
    getCaptionLayout,
    getCenterTextLayout,
    getInterFont,
    getOutfitFont,
    getTextBlockLayout,
    SAFE_AREA,
    TEXT_LINE_HEIGHT,
    type CaptionLayout,
} from "@/lib/printLayout";
import type { BookPage, PhotoSlot, TextBlock } from "@/lib/types";
import { memo, useEffect, useMemo, useState } from "react";
import { Group, Image as KonvaImage, Rect, Text } from "react-konva";

import { CoverTitlePreview } from "./CoverTitle";

export type CaptionPosition = "top" | "bottom";

interface PageCanvasProps {
    page: BookPage;
    pageWidth: number;
    pageHeight: number;
    isBackCover?: boolean;
    isFrontCover?: boolean;
    preview?: boolean;
    onSlotClick?: (slotId: string) => void;
    selectedSlotId?: string | null;
    selectedTextId?: string | null;
    editingTextId?: string | null;
    editingCaption?: CaptionPosition | null;
    hideCaptions?: boolean;
    hideCenterText?: boolean;
    dragOverSlotId?: string | null;
    dragSourceSlotId?: string | null;
}

function PhotoSlotRenderer({
    slot,
    pageWidth,
    pageHeight,
    photoUrl,
    isSelected,
    isDragOver,
    isDragSource,
    onClick,
}: {
    slot: PhotoSlot;
    pageWidth: number;
    pageHeight: number;
    photoUrl?: string;
    isSelected: boolean;
    isDragOver: boolean;
    isDragSource: boolean;
    onClick: () => void;
}) {
    const photoId = slot.photoId;
    const [image, setImage] = useState<HTMLImageElement | null>(() =>
        photoUrl ? getCachedImage(photoUrl) : null,
    );

    const sx = (slot.x / 100) * pageWidth;
    const sy = (slot.y / 100) * pageHeight;
    const sw = (slot.width / 100) * pageWidth;
    const sh = (slot.height / 100) * pageHeight;

    useEffect(() => {
        if (!photoId || !photoUrl) {
            setImage(null);
            return;
        }
        const cached = getCachedImage(photoUrl);
        if (cached) setImage(cached);

        if (cached) return;

        let cancelled = false;
        loadImageCached(photoUrl)
            .then((img) => {
                if (!cancelled) setImage(img);
            })
            .catch(() => {
                if (!cancelled) setImage(null);
            });
        return () => {
            cancelled = true;
        };
    }, [photoId, photoUrl]);

    const drawProps = useMemo(() => {
        if (!image) return null;
        return getPhotoDrawLayout(
            slot,
            image.naturalWidth,
            image.naturalHeight,
            pageWidth,
            pageHeight,
        );
    }, [image, slot, pageWidth, pageHeight]);

    return (
        <Group clipX={sx} clipY={sy} clipWidth={sw} clipHeight={sh}>
            <Rect
                x={sx}
                y={sy}
                width={sw}
                height={sh}
                fill="#EEEEF0"
                onClick={onClick}
                onTap={onClick}
            />
            {image && drawProps && (
                <KonvaImage
                    image={image}
                    x={drawProps.x}
                    y={drawProps.y}
                    width={drawProps.width}
                    height={drawProps.height}
                    offsetX={drawProps.width / 2}
                    offsetY={drawProps.height / 2}
                    rotation={drawProps.rotation}
                    listening={false}
                />
            )}
            {isDragSource && (
                <Rect
                    x={sx}
                    y={sy}
                    width={sw}
                    height={sh}
                    fill="rgba(255, 255, 255, 0.5)"
                    listening={false}
                />
            )}
            {isDragOver && !isDragSource && (
                <Rect
                    x={sx}
                    y={sy}
                    width={sw}
                    height={sh}
                    stroke="#08C225"
                    strokeWidth={2}
                    dash={[6, 3]}
                    fill="rgba(8, 194, 37, 0.1)"
                    listening={false}
                />
            )}
            {isSelected && !isDragSource && (
                <Rect
                    x={sx}
                    y={sy}
                    width={sw}
                    height={sh}
                    stroke="#08C225"
                    strokeWidth={4}
                    listening={false}
                />
            )}
            {!image && !slot.photoId && (
                <Text
                    x={sx}
                    y={sy + sh / 2 - 8}
                    width={sw}
                    text={isDragOver ? "Drop here" : "Empty slot"}
                    fontSize={12}
                    fontFamily={getInterFont()}
                    fill={isDragOver ? "#08C225" : "#999"}
                    fontStyle={isDragOver ? "bold" : "normal"}
                    align="center"
                />
            )}
        </Group>
    );
}

function TextBlockRenderer({
    block,
    pageWidth,
    pageHeight,
    isSelected,
    isEditing,
}: {
    block: TextBlock;
    pageWidth: number;
    pageHeight: number;
    isSelected: boolean;
    isEditing: boolean;
}) {
    const layout = getTextBlockLayout(block);
    const bx = (layout.x / 100) * pageWidth;
    const by = (layout.y / 100) * pageHeight;
    const bw = (layout.width / 100) * pageWidth;
    const bh = (layout.height / 100) * pageHeight;

    const fontSize = pageHeight * (layout.fontSize / 100);
    const color = block.color ?? "#555555";
    const rotation = layout.rotation;

    if (isEditing) return null;

    const displayText = block.text || (isSelected ? "" : "Type here");
    const displayColor = block.text ? color : "#bbb";

    return (
        <Group x={bx} y={by} rotation={rotation}>
            <Text
                x={(layout.padding / 100) * pageWidth}
                y={0}
                text={displayText}
                fontSize={fontSize}
                fontFamily={getInterFont()}
                fontStyle="bold"
                fill={displayColor}
                lineHeight={TEXT_LINE_HEIGHT}
                verticalAlign="middle"
                wrap="none"
                listening={false}
            />
            {isSelected && (
                <Rect
                    x={-3}
                    y={-3}
                    width={bw + 6}
                    height={bh + 6}
                    stroke="#08C225"
                    strokeWidth={3}
                    listening={false}
                />
            )}
        </Group>
    );
}

function EnteBranding({
    pageWidth,
    pageHeight,
}: {
    pageWidth: number;
    pageHeight: number;
}) {
    const [logo, setLogo] = useState<HTMLCanvasElement | null>(null);

    useEffect(() => {
        const img = new window.Image();
        img.onload = () => {
            const targetH = Math.round(
                pageHeight * 0.031 * (window.devicePixelRatio || 1),
            );
            const targetW = Math.round(
                (img.naturalWidth / img.naturalHeight) * targetH,
            );
            const offscreen = document.createElement("canvas");
            offscreen.width = targetW;
            offscreen.height = targetH;
            const ctx = offscreen.getContext("2d")!;
            ctx.imageSmoothingEnabled = true;
            ctx.imageSmoothingQuality = "high";
            ctx.drawImage(img, 0, 0, targetW, targetH);
            setLogo(offscreen);
        };
        img.src = "/ente-branding.svg";
    }, [pageHeight]);

    const layout = getBrandingLayout();

    return (
        <>
            {logo && (
                <KonvaImage
                    image={logo}
                    x={(layout.x / 100) * pageWidth}
                    y={(layout.y / 100) * pageHeight}
                    width={(layout.width / 100) * pageWidth}
                    height={(layout.height / 100) * pageHeight}
                    listening={false}
                />
            )}
        </>
    );
}

function CaptionText({
    text,
    layout,
    pageWidth,
    pageHeight,
    isEditing,
    lineHeight = TEXT_LINE_HEIGHT,
    fontFamily = getInterFont(),
    fontWeight = CAPTION_FONT_WEIGHT,
    color = "#2a2a2a",
}: {
    text: string;
    layout: CaptionLayout | null;
    pageWidth: number;
    pageHeight: number;
    isEditing?: boolean;
    lineHeight?: number;
    fontFamily?: string;
    fontWeight?: number;
    color?: string;
}) {
    if (isEditing) return null;
    if (!text) return null;
    if (!layout) return null;
    const x = (layout.x / 100) * pageWidth;
    const y = (layout.y / 100) * pageHeight;
    const width = (layout.width / 100) * pageWidth;
    const height = (layout.height / 100) * pageHeight;
    return (
        <Group clipX={x} clipY={y} clipWidth={width} clipHeight={height}>
            <Text
                x={x}
                y={y}
                width={width}
                height={height}
                text={text}
                fontSize={(layout.fontSize / 100) * pageHeight}
                lineHeight={lineHeight}
                wrap="none"
                fontFamily={fontFamily}
                fontStyle={String(fontWeight)}
                fill={color}
                align="center"
                verticalAlign="middle"
            />
        </Group>
    );
}

export default function PageCanvas(props: PageCanvasProps) {
    const photoUrls = useBookSelector(
        (state) =>
            props.page.slots.map(({ photoId }) =>
                photoId
                    ? (props.preview
                          ? state.photoUrls
                          : state.thumbnailUrls
                      ).get(photoId)
                    : undefined,
            ),
        (a, b) =>
            a.length === b.length && a.every((url, index) => url === b[index]),
    );
    return <PageCanvasContent {...props} photoUrls={photoUrls} />;
}

const PageCanvasContent = memo(function PageCanvasContent({
    page,
    pageWidth,
    pageHeight,
    isBackCover = false,
    isFrontCover = false,
    selectedSlotId,
    selectedTextId,
    dragOverSlotId,
    dragSourceSlotId,
    onSlotClick,
    editingTextId,
    editingCaption,
    hideCaptions = false,
    hideCenterText = false,
    photoUrls: urls,
}: PageCanvasProps & { photoUrls: (string | undefined)[] }) {
    const [, setFontsReady] = useState(false);
    useEffect(() => {
        let active = true;
        void document.fonts.ready.then(() => {
            if (active) setFontsReady(true);
        });
        return () => {
            active = false;
        };
    }, []);
    const topCaption = getCaptionLayout(page, "top", isFrontCover);
    const bottomCaption = getCaptionLayout(page, "bottom", isFrontCover);
    const centerText = getCenterTextLayout(page);
    const captionColor =
        isFrontCover || isBackCover ? "#2a2a2a" : CAPTION_TEXT_COLOR;

    return (
        <>
            {page.slots.map((slot, index) => (
                <PhotoSlotRenderer
                    key={slot.id}
                    slot={slot}
                    pageWidth={pageWidth}
                    pageHeight={pageHeight}
                    photoUrl={urls[index]}
                    isSelected={selectedSlotId === slot.id}
                    isDragOver={dragOverSlotId === slot.id}
                    isDragSource={dragSourceSlotId === slot.id}
                    onClick={() => onSlotClick?.(slot.id)}
                />
            ))}

            {isFrontCover &&
                !hideCenterText &&
                page.coverTitle &&
                usesCoverTitle(page) && (
                    <CoverTitlePreview
                        title={page.coverTitle}
                        width={pageWidth}
                        height={pageHeight}
                    />
                )}
            {!hideCenterText && page.centerText && (
                <CaptionText
                    text={centerText?.lines.join("\n") ?? ""}
                    layout={centerText}
                    pageWidth={pageWidth}
                    pageHeight={pageHeight}
                    lineHeight={centerText?.lineHeight}
                    fontFamily={getOutfitFont()}
                    fontWeight={CENTER_TEXT_FONT_WEIGHT}
                />
            )}
            {!hideCaptions && (
                <CaptionText
                    text={page.topCaption}
                    layout={topCaption}
                    pageWidth={pageWidth}
                    pageHeight={pageHeight}
                    isEditing={editingCaption === "top"}
                    color={captionColor}
                    fontFamily={isFrontCover ? getOutfitFont() : getInterFont()}
                    fontWeight={
                        isFrontCover
                            ? CENTER_TEXT_FONT_WEIGHT
                            : CAPTION_FONT_WEIGHT
                    }
                />
            )}
            {isBackCover ? (
                <EnteBranding pageWidth={pageWidth} pageHeight={pageHeight} />
            ) : (
                !hideCaptions && (
                    <CaptionText
                        text={page.bottomCaption}
                        layout={bottomCaption}
                        pageWidth={pageWidth}
                        pageHeight={pageHeight}
                        isEditing={editingCaption === "bottom"}
                        color={captionColor}
                        fontFamily={
                            isFrontCover ? getOutfitFont() : getInterFont()
                        }
                        fontWeight={
                            isFrontCover
                                ? CENTER_TEXT_FONT_WEIGHT
                                : CAPTION_FONT_WEIGHT
                        }
                    />
                )
            )}

            <Group
                clipX={(SAFE_AREA.x / 100) * pageWidth}
                clipY={(SAFE_AREA.y / 100) * pageHeight}
                clipWidth={(SAFE_AREA.width / 100) * pageWidth}
                clipHeight={(SAFE_AREA.height / 100) * pageHeight}
            >
                {page.textBlocks.map((block) => (
                    <TextBlockRenderer
                        key={block.id}
                        block={block}
                        pageWidth={pageWidth}
                        pageHeight={pageHeight}
                        isSelected={selectedTextId === block.id}
                        isEditing={editingTextId === block.id}
                    />
                ))}
            </Group>

            <Text
                x={pageWidth - 30}
                y={pageHeight - 18}
                text=""
                fontSize={8}
                fill="#ccc"
                fontFamily={getInterFont()}
            />
        </>
    );
});
