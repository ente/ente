import { useBook } from "@/context/book";
import { getSpineTitle, MAX_SPINE_TITLE_LENGTH } from "@/lib/printProducts";
import { headerButtonSx } from "@/theme/buttons";
import { uiColors } from "@/theme/colors";
import { Box, useMediaQuery } from "@mui/material";
import { useEffect, useRef, useState } from "react";
import { MOBILE_QUERY } from "./editorLayout";
import MobileTextDialog from "./MobileTextDialog";

export default function BookTitleInput({
    disabled = false,
}: {
    disabled?: boolean;
}) {
    const compact = useMediaQuery(MOBILE_QUERY);
    const [editing, setEditing] = useState(false);
    const { book, setBook } = useBook("book", "setBook");
    const bookTitle = getSpineTitle(book.title);
    const [title, setTitle] = useState(bookTitle);
    const editingInline = useRef(false);

    useEffect(() => {
        if (!editingInline.current) setTitle(bookTitle);
    }, [bookTitle]);

    return (
        <>
            <Box
                component="input"
                aria-label="Photobook title"
                title={`Maximum ${MAX_SPINE_TITLE_LENGTH} characters`}
                value={title}
                placeholder="Untitled photobook (for the spine)"
                autoComplete="off"
                disabled={disabled}
                readOnly={compact}
                onClick={compact ? () => setEditing(true) : undefined}
                onChange={(event) =>
                    setTitle(
                        Array.from(event.target.value)
                            .slice(0, MAX_SPINE_TITLE_LENGTH)
                            .join(""),
                    )
                }
                onFocus={() => {
                    editingInline.current = !compact;
                }}
                onBlur={() => {
                    if (!editingInline.current) return;
                    editingInline.current = false;
                    const nextTitle = getSpineTitle(title);
                    setTitle(nextTitle);
                    if (nextTitle !== bookTitle)
                        setBook((previous) => ({
                            ...previous,
                            title: nextTitle,
                        }));
                }}
                onKeyDown={(event) => {
                    if (event.key === "Enter") {
                        if (compact) setEditing(true);
                        else event.currentTarget.blur();
                    }
                }}
                sx={{
                    width: "auto",
                    fieldSizing: "content",
                    maxWidth: "100%",
                    minWidth: 0,
                    height: headerButtonSx.height,
                    p: { xs: "8px 12px", sm: "9px 16px" },
                    fontFamily: "var(--font-inter), sans-serif",
                    fontSize: 14,
                    fontWeight: 600,
                    lineHeight: "20px",
                    color: uiColors.text,
                    textAlign: "left",
                    bgcolor: "transparent",
                    border: "1px solid #484848",
                    borderRadius: headerButtonSx.borderRadius,
                    outline: "none",
                    transition: "border-color 120ms ease",
                    "&:enabled:focus, &:enabled:active": {
                        borderColor: "#707070",
                    },
                    "&:disabled": { opacity: 0.45 },
                }}
            />
            {editing && (
                <MobileTextDialog
                    title="Book title"
                    description="Shown on the spine of your photobook."
                    value={bookTitle}
                    maxLength={MAX_SPINE_TITLE_LENGTH}
                    onSave={(value) =>
                        setBook((previous) => ({ ...previous, title: value }))
                    }
                    onClose={() => setEditing(false)}
                />
            )}
        </>
    );
}
