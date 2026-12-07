import { useBook } from "@/context/book";
import { getSpineTitle, MAX_SPINE_TITLE_LENGTH } from "@/lib/printProducts";
import { headerButtonSx } from "@/theme/buttons";
import { uiColors } from "@/theme/colors";
import { Box, Tooltip, useMediaQuery } from "@mui/material";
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
    const [focused, setFocused] = useState(false);
    const { book, setBook } = useBook("book", "setBook");
    const bookTitle = getSpineTitle(book.title);
    const [title, setTitle] = useState(bookTitle);
    const editingInline = useRef(false);

    useEffect(() => {
        if (!editingInline.current) setTitle(bookTitle);
    }, [bookTitle]);

    return (
        <>
            <Tooltip
                title="Printed on the book's spine"
                describeChild
                open={focused && !compact && !title.trim()}
                disableFocusListener
                disableHoverListener
                disableTouchListener
                disableInteractive
                placement="right"
                slotProps={{
                    tooltip: {
                        sx: {
                            bgcolor: uiColors.surface,
                            color: uiColors.muted,
                            fontSize: 14,
                            fontWeight: 400,
                            borderRadius: "8px",
                            px: "10px",
                            py: "8px",
                            "&.MuiTooltip-tooltipPlacementRight": { ml: "8px" },
                        },
                    },
                }}
            >
                <Box
                    component="input"
                    aria-label="Photobook title"
                    value={title}
                    placeholder="Book spine title (optional)"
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
                        setFocused(true);
                        editingInline.current = !compact;
                    }}
                    onBlur={() => {
                        setFocused(false);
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
            </Tooltip>
            {editing && (
                <MobileTextDialog
                    title="Add a spine title"
                    description="Enter the title to print on the spine. For example, “Italy Trip 2026”, “Family Photos”, or “Our Wedding”."
                    placeholder="Spine title (optional)"
                    value={bookTitle}
                    maxLength={MAX_SPINE_TITLE_LENGTH}
                    onSave={(value) =>
                        setBook((previous) => ({
                            ...previous,
                            title: getSpineTitle(value),
                        }))
                    }
                    onClose={() => setEditing(false)}
                />
            )}
        </>
    );
}
