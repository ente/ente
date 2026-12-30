import {
    COVER_TITLE_COLOR,
    COVER_TITLE_SHADE,
    drawCoverTitle,
} from "@/lib/coverTitle";
import {
    COVER_TITLE_WEIGHT,
    getCoverTitleLayout,
    getOutfitFont,
} from "@/lib/printLayout";
import { Box } from "@mui/material";
import { useEffect, useState, type CSSProperties } from "react";
import { Shape } from "react-konva";

const prompt = "Add title…";

function useCoverTitleLayout(text: string) {
    const [, refreshFont] = useState(0);
    useEffect(() => {
        const font = `${COVER_TITLE_WEIGHT} 32px ${getOutfitFont()}`;
        if (document.fonts.check(font, text)) return;
        let active = true;
        void document.fonts.load(font, text).then(() => {
            if (active) refreshFont((n) => n + 1);
        });
        return () => {
            active = false;
        };
    }, [text]);
    return getCoverTitleLayout(text);
}

export function CoverTitlePreview({
    title,
    width,
    height,
}: {
    title: string;
    width: number;
    height: number;
}) {
    const layout = useCoverTitleLayout(title);
    return (
        <Shape
            listening={false}
            sceneFunc={(ctx) =>
                drawCoverTitle(ctx._context, width, height, layout)
            }
        />
    );
}

export function CoverTitleEditor({
    title,
    height,
    photoActive,
    suppressHover,
    onEdit,
    onSave,
}: {
    title: string;
    height: number;
    photoActive: boolean;
    suppressHover: boolean;
    onEdit: () => void;
    onSave: (value: string) => void;
}) {
    const [draft, setDraft] = useState<string | null>(null);
    const value = draft ?? title;
    const layout = useCoverTitleLayout(value || prompt);
    const placeholder = !title && draft === null;
    if (placeholder && photoActive) return null;
    const style: CSSProperties = {
        position: "absolute",
        zIndex: 4,
        top: `${layout.y}%`,
        left: "50%",
        transform: "translateX(-50%)",
        margin: 0,
        padding: 0,
        border: 0,
        boxSizing: "border-box",
        background: "transparent",
        color: COVER_TITLE_COLOR,
        fontFamily: getOutfitFont(),
        fontSize: (height * layout.fontSize) / 100,
        fontWeight: COVER_TITLE_WEIGHT,
        lineHeight: layout.lineHeight,
        textAlign: "center",
    };
    return (
        <Box
            data-cover-title-editor
            data-page-placeholder={placeholder || undefined}
            inert={photoActive}
            sx={{
                position: "absolute",
                inset: 0,
                zIndex: 4,
                pointerEvents: "none",
                borderRadius: "inherit",
                "& > button, & > textarea": {
                    pointerEvents: photoActive ? "none" : "auto",
                },
                ...(placeholder &&
                    suppressHover && {
                        "@media (hover: hover)": {
                            "&:not(:focus-within)": {
                                opacity: 0,
                                "& > button": { pointerEvents: "none" },
                            },
                        },
                    }),
            }}
        >
            <div
                aria-hidden
                style={{
                    position: "absolute",
                    pointerEvents: "none",
                    zIndex: 3,
                    inset: 0,
                    borderRadius: "inherit",
                    backgroundColor: COVER_TITLE_SHADE,
                }}
            />
            {draft !== null ? (
                <textarea
                    aria-label="Cover title"
                    autoFocus
                    value={draft}
                    onChange={(event) => setDraft(event.target.value)}
                    onBlur={(event) => {
                        const text = event.currentTarget.value;
                        const next = text.trim() ? text : "";
                        if (next !== title) onSave(next);
                        setDraft(null);
                    }}
                    onKeyDown={(event) => {
                        if (
                            !event.nativeEvent.isComposing &&
                            (event.key === "Escape" ||
                                (event.key === "Enter" &&
                                    (event.metaKey || event.ctrlKey)))
                        ) {
                            event.preventDefault();
                            event.currentTarget.blur();
                        }
                    }}
                    style={{
                        ...style,
                        width: `${layout.width}%`,
                        height: `calc(${layout.height}% + 0.25em)`,
                        paddingInline: `${layout.padding}%`,
                        resize: "none",
                        overflow: "hidden",
                        outline: "none",
                        overflowWrap: "anywhere",
                    }}
                />
            ) : (
                <button
                    type="button"
                    aria-label={title ? "Edit cover title" : prompt}
                    onClick={(event) => {
                        event.stopPropagation();
                        onEdit();
                        setDraft(title);
                    }}
                    style={{
                        ...style,
                        cursor: "text",
                        whiteSpace: "pre",
                        maxWidth: `${layout.width}%`,
                    }}
                >
                    {layout.lines.join("\n")}
                </button>
            )}
        </Box>
    );
}
