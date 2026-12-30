import { useBook } from "@/context/book";
import {
    getSpineTitle,
    getSpineTitleError,
    MAX_SPINE_TITLE_LENGTH,
    SPINE_TITLE_ENABLED,
} from "@/lib/spineTitle";
import { headerButtonSx } from "@/theme/buttons";
import { uiColors } from "@/theme/colors";
import { Box, Tooltip, useMediaQuery } from "@mui/material";
import { PhotobookWordmark } from "ente-photobook/PhotobookLogo";
import { useState } from "react";
import { MOBILE_QUERY } from "./editorLayout";

interface BookTitleInputProps {
    disabled?: boolean;
    onValidate?: (valid: boolean) => void;
}

export default function BookTitleInput(props: BookTitleInputProps) {
    return SPINE_TITLE_ENABLED ? (
        <SpineTitleInput {...props} />
    ) : (
        <PhotobookWordmark />
    );
}

function SpineTitleInput({
    disabled = false,
    onValidate,
}: BookTitleInputProps) {
    const compact = useMediaQuery(MOBILE_QUERY);
    const { book, setBook } = useBook("book", "setBook");
    const bookTitle = getSpineTitle(book.title);
    const [draft, setDraft] = useState<string>();
    const title = draft ?? bookTitle;
    const titleError = getSpineTitleError(title);

    return (
        <Tooltip
            title={titleError ?? "Printed on the book's spine"}
            describeChild
            open={
                draft !== undefined &&
                !compact &&
                (!!titleError || !title.trim())
            }
            disableFocusListener
            disableHoverListener
            disableTouchListener
            disableInteractive
            placement="right"
            slotProps={{
                tooltip: {
                    sx: {
                        bgcolor: titleError ? "#B71C1C" : uiColors.surface,
                        color: titleError ? "#FFFFFF" : uiColors.muted,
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
                aria-invalid={!!titleError}
                value={title}
                placeholder="Book spine title (optional)"
                autoComplete="off"
                enterKeyHint={compact ? "done" : undefined}
                disabled={disabled}
                onMouseDown={(event) => {
                    if (
                        !compact ||
                        document.activeElement === event.currentTarget
                    )
                        return;
                    const { userAgent, maxTouchPoints } = navigator;
                    const isIOS =
                        /iPad|iPhone|iPod/.test(userAgent) ||
                        (userAgent.includes("Macintosh") && maxTouchPoints > 1);
                    if (!isIOS) return;
                    event.preventDefault();
                    event.currentTarget.focus({ preventScroll: true });
                }}
                onChange={(event) =>
                    setDraft(
                        Array.from(event.target.value)
                            .slice(0, MAX_SPINE_TITLE_LENGTH)
                            .join(""),
                    )
                }
                onFocus={() => setDraft(bookTitle)}
                onBlur={() => {
                    setDraft(undefined);
                    onValidate?.(!titleError);
                    const nextTitle = getSpineTitle(title);
                    if (nextTitle !== bookTitle)
                        setBook((previous) => ({
                            ...previous,
                            title: nextTitle,
                        }));
                }}
                onKeyDown={(event) => {
                    if (
                        event.key === "Enter" &&
                        (!compact || !event.nativeEvent.isComposing)
                    )
                        event.currentTarget.blur();
                }}
                sx={{
                    width: { xs: 198, sm: 206 },
                    fieldSizing: "content",
                    maxWidth: "max-content",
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
                    borderColor: titleError ? uiColors.danger : undefined,
                    borderRadius: headerButtonSx.borderRadius,
                    outline: "none",
                    transition: "border-color 120ms ease",
                    "&:enabled:focus, &:enabled:active": {
                        borderColor: titleError ? uiColors.danger : "#707070",
                    },
                    "&:disabled": { opacity: 0.45 },
                }}
            />
        </Tooltip>
    );
}
