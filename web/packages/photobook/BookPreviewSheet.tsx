import { Box } from "@mui/material";
import type { BookViewerProps } from "./BookViewer";
import type { BookPage } from "./types";
import { uiColors } from "./viewerStyles";

export function BookPreviewSheet({
    index,
    pageIndex,
    pages,
    pageSize,
    overhang,
    singlePage = false,
    renderPage,
}: {
    index: number;
    pageIndex: number | null | undefined;
    pages: BookPage[];
    pageSize: number;
    overhang: number;
    singlePage?: boolean;
    renderPage: BookViewerProps["renderPage"];
}) {
    const page = pageIndex != null ? pages[pageIndex] : undefined;
    const coverWidth = pageSize + overhang;
    const coverHeight = pageSize + overhang * 2;

    const cover =
        pageIndex === 0
            ? "front"
            : pageIndex === pages.length - 1
              ? "back"
              : undefined;
    const width = cover ? coverWidth : pageSize;
    const height = cover ? coverHeight : pageSize;
    const paperStyle = {
        width,
        height,
        backgroundColor: cover ? undefined : uiColors.paper,
        boxShadow:
            !cover && overhang ? "0 1px 3px rgba(0,0,0,0.22)" : undefined,
    };
    const content = (
        <div style={paperStyle}>
            {page && renderPage(page, width, height, cover)}
        </div>
    );
    if (!cover && (!overhang || (!singlePage && page))) return content;
    const left = index % 2 === 1;
    const side = left ? "left" : "right";
    return (
        <Box
            data-preview-cover={cover}
            data-preview-board={cover || singlePage ? undefined : side}
            sx={{
                position: "absolute",
                width: coverWidth,
                height: coverHeight,
                ...(!cover &&
                    singlePage && {
                        borderRadius: left ? "2px 0 0 2px" : "0 2px 2px 0",
                        background: `linear-gradient(to ${side}, var(--book-spine-color) 1.2%, transparent 2.3%), var(--book-cover-board)`,
                        boxShadow: `inset 0 1px 0 rgba(0,0,0,0.06),
                                inset 0 -1px 0 rgba(0,0,0,0.21),
                                inset ${left ? 1 : -1}px 0 0 rgba(0,0,0,0.06)`,
                    }),
                top: singlePage ? 0 : -overhang,
                [left ? "right" : "left"]: 0,
                display: "flex",
                alignItems: "center",
                justifyContent: left ? "flex-end" : "flex-start",
            }}
        >
            {content}
        </Box>
    );
}
