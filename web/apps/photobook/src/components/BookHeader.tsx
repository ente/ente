import { headerButtonSx } from "@/theme/buttons";
import { toolbarColors } from "@/theme/colors";
import { Box, IconButton } from "@mui/material";
import type { ReactNode } from "react";
import BookTitleInput from "./BookTitleInput";
import { EDITOR_HEADER_HEIGHT } from "./editorLayout";
import { CloseSidebarIcon, OpenSidebarIcon } from "./icons";

export default function BookHeader({
    children,
    center,
    wrapToolbar = false,
    showBookControls = true,
    titleDisabled = false,
    sidebarOpen,
    onToggleSidebar,
}: {
    children: ReactNode;
    center?: ReactNode;
    wrapToolbar?: boolean;
    showBookControls?: boolean;
    titleDisabled?: boolean;
    sidebarOpen?: boolean;
    onToggleSidebar?: () => void;
}) {
    return (
        <Box
            component="header"
            sx={{
                display: "grid",
                gridTemplateAreas: center
                    ? '"title center actions"'
                    : '"title actions"',
                gridTemplateColumns: {
                    xs: "minmax(0, 1fr) minmax(0, max-content)",
                    md: center
                        ? "minmax(max-content, 1fr) minmax(0, auto) minmax(max-content, 1fr)"
                        : "minmax(0, 1fr) auto",
                },
                alignItems: "center",
                minHeight: showBookControls
                    ? { xs: 104, sm: 116, md: 76 }
                    : EDITOR_HEADER_HEIGHT,
                gap: 1,
                px: 1,
                flexShrink: 0,
                ...(wrapToolbar &&
                    showBookControls && {
                        "@media (max-width: 1439px)": {
                            gridTemplateAreas:
                                '"title actions" "center center"',
                            gridTemplateColumns: "1fr auto",
                            rowGap: 0.5,
                            py: 1,
                        },
                    }),
            }}
        >
            {showBookControls && (
                <Box
                    sx={{
                        gridArea: "title",
                        display: "flex",
                        alignItems: "center",
                        gap: 1,
                        minWidth: 0,
                    }}
                >
                    {onToggleSidebar && (
                        <IconButton
                            aria-label={
                                sidebarOpen ? "Close sidebar" : "Open sidebar"
                            }
                            aria-expanded={sidebarOpen}
                            aria-controls="book-pages-sidebar"
                            onClick={onToggleSidebar}
                            sx={{
                                height: headerButtonSx.height,
                                width: headerButtonSx.height,
                                borderRadius: headerButtonSx.borderRadius,
                                mr: 0.5,
                                flexShrink: 0,
                                color: toolbarColors.text,
                                bgcolor: toolbarColors.control,
                                boxShadow: "none",
                                transition: "background-color 120ms ease",
                                "& .MuiSvgIcon-root": { fontSize: 22 },
                                "&:hover, &.Mui-focusVisible": {
                                    bgcolor: toolbarColors.hover,
                                },
                                "&:active": { bgcolor: toolbarColors.active },
                            }}
                        >
                            {sidebarOpen ? (
                                <OpenSidebarIcon />
                            ) : (
                                <CloseSidebarIcon />
                            )}
                        </IconButton>
                    )}
                    <BookTitleInput disabled={titleDisabled} />
                </Box>
            )}
            {showBookControls && center && (
                <Box
                    sx={{
                        gridArea: "center",
                        justifySelf: "center",
                        maxWidth: "100%",
                        minWidth: 0,
                    }}
                >
                    {center}
                </Box>
            )}
            <Box
                sx={{
                    gridArea: "actions",
                    justifySelf: "end",
                    display: showBookControls ? "flex" : "none",
                    alignItems: "center",
                    gap: 1,
                }}
            >
                {children}
            </Box>
        </Box>
    );
}
