import {
    COVER_TITLE_WEIGHT,
    getCoverTitleLayout,
    getOutfitFont,
} from "./printLayout";
import type { BookPage } from "./types";

export const usesCoverTitle = (page: BookPage) =>
    (!page.layoutVariant || page.layoutVariant === "1-full") &&
    !page.topCaption &&
    !page.bottomCaption &&
    !page.centerText &&
    !page.textBlocks.length;

export const COVER_TITLE_COLOR = "#ffffff";
export const COVER_TITLE_SHADE = "rgba(0,0,0,0.44)";

export function drawCoverTitle(
    ctx: CanvasRenderingContext2D,
    width: number,
    height: number,
    layout: ReturnType<typeof getCoverTitleLayout>,
) {
    ctx.save();
    ctx.fillStyle = COVER_TITLE_SHADE;
    ctx.fillRect(0, 0, width, height);
    ctx.fillStyle = COVER_TITLE_COLOR;
    ctx.font = `${COVER_TITLE_WEIGHT} ${(layout.fontSize * height) / 100}px ${getOutfitFont()}, sans-serif`;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    const lineHeight = layout.fontSize * layout.lineHeight;
    layout.lines.forEach((line, i) =>
        ctx.fillText(
            line,
            width / 2,
            ((layout.y + (i + 0.5) * lineHeight) * height) / 100,
        ),
    );
    ctx.restore();
}
