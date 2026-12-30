import { pageMenuColors, toolbarShadow } from "./colors";

export const bookMenuShadowSx = {
    "& .MuiMenu-paper": { boxShadow: toolbarShadow },
} as const;

export const pageMenuPaperSx = {
    bgcolor: pageMenuColors.background,
    backgroundImage: "none",
    borderRadius: "14px",
    mt: "6px",
    minWidth: 0,
    p: "4px",
    width: "max-content",
} as const;

export const pageMenuItemSx = {
    alignItems: "center",
    borderRadius: "10px",
    color: pageMenuColors.text,
    display: "flex",
    gap: "8px",
    minHeight: 36,
    px: "9px",
    py: "4px",
    fontSize: 13,
    fontWeight: 500,
    lineHeight: "18px",
    whiteSpace: "nowrap",
    transition: "background-color 120ms ease, color 120ms ease",
    "& .MuiSvgIcon-root": { color: pageMenuColors.icon },
    "&:hover, &.Mui-focusVisible": {
        bgcolor: pageMenuColors.hover,
        "& .MuiSvgIcon-root": { color: pageMenuColors.text },
    },
    "&:active": { bgcolor: pageMenuColors.active },
} as const;

export const bookDropdownMenuProps = (width: number, label?: string) =>
    ({
        anchorOrigin: { vertical: "bottom", horizontal: "right" },
        transformOrigin: { vertical: "top", horizontal: "right" },
        sx: {
            ...bookMenuShadowSx,
            "& .MuiMenuItem-root": {
                ...pageMenuItemSx,
                borderRadius: "14px",
                minHeight: 44,
                px: "12px",
                py: "8px",
                fontSize: 14,
                lineHeight: "20px",
                "&.Mui-selected": { bgcolor: "transparent" },
                "&.Mui-selected:hover, &.Mui-selected.Mui-focusVisible": {
                    bgcolor: pageMenuColors.hover,
                },
                "&.Mui-selected:active": { bgcolor: pageMenuColors.active },
            },
        },
        slotProps: {
            paper: {
                sx: {
                    ...pageMenuPaperSx,
                    width,
                    borderRadius: "20px",
                    p: "6px",
                },
            },
            list: { "aria-label": label, sx: { p: 0 } },
        },
    }) as const;
