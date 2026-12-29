import { useBookSelector } from "@/context/book";
import { pageDeleteRange } from "@/lib/bookPageEdits";
import { canDeletePage, canInsertPage } from "@/lib/printProducts";
import { pageMenuColors, uiColors } from "@/theme/colors";
import {
    bookMenuShadowSx,
    pageMenuItemSx,
    pageMenuPaperSx,
} from "@/theme/menus";
import { IconButton, Menu, MenuItem } from "@mui/material";
import { useState } from "react";
import { AddPageIcon, DeleteIcon, MoreIcon } from "./icons";
import RequiredPageDialog from "./RequiredPageDialog";

export type PageInsertPosition = "before" | "after";

interface PageMenuProps {
    pageId: string;
    pageIndex: number;
    totalPages: number;
    side: "left" | "right";
    requiredBlank: boolean;
    fullSpread: boolean;
    onInsert: (position: PageInsertPosition) => void;
    onDelete: () => void;
}

export default function PageMenu({
    pageId,
    pageIndex,
    totalPages,
    side,
    requiredBlank,
    fullSpread,
    onInsert,
    onDelete,
}: PageMenuProps) {
    const [anchorEl, setAnchorEl] = useState<HTMLButtonElement | null>(null);
    const [restoreFocus, setRestoreFocus] = useState(true);
    const [requiredPageDialogOpen, setRequiredPageDialogOpen] = useState(false);
    const pairStart = useBookSelector(({ book }) => {
        if (!anchorEl) return undefined;
        const { start, end } = pageDeleteRange(book.pages, pageIndex);
        return start < end ? start : undefined;
    });
    const isFrontCover = pageIndex === 0;
    const isBackCover = pageIndex === totalPages - 1;
    const isInterior = !isFrontCover && !isBackCover;
    const insertDisabled = !canInsertPage(totalPages);
    const label = isFrontCover
        ? "Front cover"
        : isBackCover
          ? "Back cover"
          : `Page ${pageIndex}`;
    const buttonId = `page-menu-button-${pageId}`;
    const menuId = `page-menu-${pageId}`;
    const open = Boolean(anchorEl);

    const runAction = (action: () => void) => {
        setRestoreFocus(false);
        setAnchorEl(null);
        action();
    };

    return (
        <>
            <IconButton
                id={buttonId}
                data-page-control
                data-open={open ? "true" : undefined}
                aria-label={`${label} options`}
                aria-haspopup="menu"
                aria-controls={open ? menuId : undefined}
                aria-expanded={open ? true : undefined}
                onClick={(event) => {
                    event.stopPropagation();
                    setRestoreFocus(true);
                    setAnchorEl(event.currentTarget);
                }}
                sx={{
                    bgcolor: open
                        ? pageMenuColors.active
                        : pageMenuColors.hover,
                    borderRadius: "14px",
                    color: open ? pageMenuColors.text : uiColors.muted,
                    width: 44,
                    height: 44,
                    flexShrink: 0,
                    mt: "auto",
                    p: 0,
                    "&:hover": {
                        bgcolor: pageMenuColors.active,
                        color: pageMenuColors.text,
                    },
                    "&.Mui-focusVisible": { opacity: 1, pointerEvents: "auto" },
                }}
            >
                <MoreIcon sx={{ fontSize: 20 }} />
            </IconButton>
            <Menu
                id={menuId}
                anchorEl={anchorEl}
                open={open}
                onClose={() => setAnchorEl(null)}
                onClick={(event) => event.stopPropagation()}
                disableRestoreFocus={!restoreFocus}
                sx={bookMenuShadowSx}
                anchorOrigin={{ vertical: "bottom", horizontal: side }}
                transformOrigin={{ vertical: "top", horizontal: side }}
                slotProps={{
                    paper: { sx: pageMenuPaperSx },
                    list: { "aria-labelledby": buttonId, sx: { p: 0 } },
                }}
            >
                {!isFrontCover && (
                    <MenuItem
                        dense
                        disableRipple
                        disabled={insertDisabled}
                        onClick={() => runAction(() => onInsert("before"))}
                        sx={pageMenuItemSx}
                    >
                        <AddPageIcon sx={{ fontSize: 18, flexShrink: 0 }} />
                        {fullSpread
                            ? "Insert page before spread"
                            : "Insert page before"}
                    </MenuItem>
                )}
                {!isBackCover && (
                    <MenuItem
                        dense
                        disableRipple
                        disabled={insertDisabled}
                        onClick={() => runAction(() => onInsert("after"))}
                        sx={pageMenuItemSx}
                    >
                        <AddPageIcon sx={{ fontSize: 18, flexShrink: 0 }} />
                        {fullSpread
                            ? "Insert page after spread"
                            : "Insert page after"}
                    </MenuItem>
                )}
                {isInterior && (
                    <MenuItem
                        dense
                        disableRipple
                        disabled={
                            !canDeletePage(
                                totalPages,
                                pairStart === undefined ? 1 : 2,
                            )
                        }
                        onClick={() =>
                            runAction(() => {
                                if (requiredBlank)
                                    setRequiredPageDialogOpen(true);
                                else onDelete();
                            })
                        }
                        sx={{
                            ...pageMenuItemSx,
                            color: pageMenuColors.danger,
                            "& .MuiSvgIcon-root": {
                                color: pageMenuColors.danger,
                            },
                            "&:hover, &.Mui-focusVisible": {
                                bgcolor: pageMenuColors.dangerHover,
                                "& .MuiSvgIcon-root": {
                                    color: pageMenuColors.danger,
                                },
                            },
                            "&:active": {
                                bgcolor: pageMenuColors.dangerActive,
                            },
                        }}
                    >
                        <DeleteIcon sx={{ fontSize: 18, flexShrink: 0 }} />
                        {fullSpread
                            ? "Delete spread"
                            : pairStart === undefined
                              ? "Delete page"
                              : `Delete pages ${pairStart}–${pairStart + 1}`}
                    </MenuItem>
                )}
            </Menu>
            {requiredPageDialogOpen && (
                <RequiredPageDialog
                    onClose={() => setRequiredPageDialogOpen(false)}
                />
            )}
        </>
    );
}
