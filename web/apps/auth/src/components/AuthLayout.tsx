import {
    Cancel01Icon,
    Logout03Icon,
    Search01Icon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Box,
    Dialog,
    IconButton,
    InputBase,
    Stack,
    Tooltip,
    Typography,
} from "@mui/material";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { useBaseContext } from "ente-base/context";
import { t } from "i18next";
import React, { useEffect, useRef, useState } from "react";

export const islandSurfaceLight = "#fff";
export const islandSurfaceDark = "#212121";
export const islandControlLight = "#f4f4f4";
export const islandControlDark = "#2b2b2b";
const groundLight = "#f4f4f4";
const groundDark = "#161616";

interface AuthLayoutProps extends React.PropsWithChildren {
    searchTerm: string;
    onSearchTermChange: (term: string) => void;
}

export const AuthLayout: React.FC<AuthLayoutProps> = ({
    searchTerm,
    onSearchTermChange,
    children,
}) => {
    const [isSearchOpen, setIsSearchOpen] = useState(false);

    useEffect(() => {
        const handleKeyDown = (e: KeyboardEvent) => {
            if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() == "k") {
                e.preventDefault();
                setIsSearchOpen(true);
            }
        };
        document.addEventListener("keydown", handleKeyDown);
        return () => document.removeEventListener("keydown", handleKeyDown);
    }, []);

    return (
        <Stack
            direction="row"
            sx={(theme) => ({
                height: "100svh",
                p: { xs: "16px 8px 8px 0", sm: "20px 11px 11px 0" },
                backgroundColor: groundLight,
                ...theme.applyStyles("dark", { backgroundColor: groundDark }),
            })}
        >
            <NavigationRail
                isSearchActive={!!searchTerm}
                onSearch={() => setIsSearchOpen(true)}
            />
            <Stack
                component="main"
                sx={(theme) => ({
                    flex: 1,
                    minWidth: 0,
                    borderRadius: "20px",
                    overflowY: "auto",
                    pt: { xs: 2, md: 3 },
                    backgroundColor: islandSurfaceLight,
                    ...theme.applyStyles("dark", {
                        backgroundColor: islandSurfaceDark,
                    }),
                })}
            >
                {searchTerm && (
                    <ActiveSearch
                        searchTerm={searchTerm}
                        onEdit={() => setIsSearchOpen(true)}
                        onClear={() => onSearchTermChange("")}
                    />
                )}
                {children}
            </Stack>
            <SearchDialog
                open={isSearchOpen}
                onClose={() => setIsSearchOpen(false)}
                value={searchTerm}
                onChange={onSearchTermChange}
            />
        </Stack>
    );
};

const searchShortcut = () =>
    typeof navigator != "undefined" &&
    /Mac|iPhone|iPad/.test(navigator.platform)
        ? "⌘K"
        : "Ctrl+K";

const railButtonSx = {
    minWidth: 0,
    width: 38,
    height: 38,
    flexShrink: 0,
    p: 0,
    borderRadius: "12px",
    color: "text.base",
    bgcolor: "transparent",
    "&:hover": { bgcolor: "fill.fainter" },
};

interface NavigationRailProps {
    isSearchActive: boolean;
    onSearch: () => void;
}

const NavigationRail: React.FC<NavigationRailProps> = ({
    isSearchActive,
    onSearch,
}) => {
    const { logout, showMiniDialog } = useBaseContext();

    const handleLogout = () =>
        showMiniDialog({
            message: t("logout_message"),
            kind: "info",
            continue: { text: t("logout"), color: "critical", action: logout },
            buttonDirection: "row",
        });

    return (
        <Stack
            component="nav"
            sx={{
                width: { xs: 56, sm: 72 },
                flexShrink: 0,
                alignItems: "center",
                gap: "12px",
                pt: "4px",
            }}
        >
            <Box
                component="img"
                src="/images/app-icons/auth.svg"
                width={34}
                height={34}
                alt="Ente Auth"
                draggable={false}
                sx={{ mb: "14px" }}
            />
            <Tooltip
                title={`${t("search")} (${searchShortcut()})`}
                placement="right"
                disableInteractive
            >
                <FocusVisibleButton
                    color="secondary"
                    aria-label={t("search")}
                    aria-haspopup="dialog"
                    aria-pressed={isSearchActive}
                    onClick={onSearch}
                    sx={{
                        ...railButtonSx,
                        ...(isSearchActive && { color: "accent.main" }),
                    }}
                >
                    <HugeiconsIcon icon={Search01Icon} strokeWidth={1.8} />
                </FocusVisibleButton>
            </Tooltip>
            <Box sx={{ flex: 1 }} />
            <Tooltip title={t("logout")} placement="right" disableInteractive>
                <FocusVisibleButton
                    color="secondary"
                    aria-label={t("logout")}
                    onClick={handleLogout}
                    sx={{ ...railButtonSx, mb: "13px", color: "critical.main" }}
                >
                    <HugeiconsIcon icon={Logout03Icon} strokeWidth={1.8} />
                </FocusVisibleButton>
            </Tooltip>
        </Stack>
    );
};

interface ActiveSearchProps {
    searchTerm: string;
    onEdit: () => void;
    onClear: () => void;
}

const ActiveSearch: React.FC<ActiveSearchProps> = ({
    searchTerm,
    onEdit,
    onClear,
}) => (
    <Stack
        direction="row"
        sx={{ px: { xs: 2, md: 3 }, pb: 3, gap: 1, alignItems: "center" }}
    >
        <Typography
            component="button"
            onClick={onEdit}
            noWrap
            sx={{
                all: "unset",
                cursor: "pointer",
                fontFamily: '"Outfit Variable", Outfit, sans-serif',
                fontSize: { xs: 28, sm: 36 },
                fontWeight: 700,
                lineHeight: 1.2,
                minWidth: 0,
                overflow: "hidden",
                textOverflow: "ellipsis",
            }}
        >
            “{searchTerm}”
        </Typography>
        <IconButton
            aria-label={t("clear_search")}
            onClick={onClear}
            sx={{ color: "text.muted" }}
        >
            <HugeiconsIcon icon={Cancel01Icon} size={24} strokeWidth={2} />
        </IconButton>
    </Stack>
);

interface SearchDialogProps {
    open: boolean;
    onClose: () => void;
    value: string;
    onChange: (value: string) => void;
}

const SearchDialog: React.FC<SearchDialogProps> = ({
    open,
    onClose,
    value,
    onChange,
}) => {
    const inputRef = useRef<HTMLInputElement>(null);

    return (
        <Dialog
            open={open}
            onClose={onClose}
            fullWidth
            maxWidth={false}
            disableRestoreFocus
            slotProps={{
                backdrop: { sx: { backgroundColor: "rgba(0, 0, 0, 0.55)" } },
                paper: {
                    sx: (theme) => ({
                        width: 621,
                        maxWidth: "calc(100% - 24px)",
                        m: "12px",
                        p: "20px",
                        alignSelf: "flex-start",
                        mt: { xs: "12px", sm: "15vh" },
                        borderRadius: "20px",
                        border: "1px solid",
                        borderColor: "stroke.faint",
                        boxShadow: "0 24px 60px rgba(0, 0, 0, 0.25)",
                        backgroundImage: "none",
                        backgroundColor: islandSurfaceLight,
                        ...theme.applyStyles("dark", {
                            backgroundColor: islandSurfaceDark,
                        }),
                    }),
                },
            }}
        >
            <Stack
                direction="row"
                sx={(theme) => ({
                    minHeight: 52,
                    px: 2,
                    gap: 1.5,
                    alignItems: "center",
                    borderRadius: "12px",
                    border: "1px solid",
                    borderColor: "stroke.faint",
                    backgroundColor: islandControlLight,
                    ...theme.applyStyles("dark", {
                        backgroundColor: islandControlDark,
                    }),
                })}
            >
                <Box sx={{ display: "flex", color: "text.muted" }}>
                    <HugeiconsIcon
                        icon={Search01Icon}
                        size={20}
                        strokeWidth={1.8}
                    />
                </Box>
                <InputBase
                    inputRef={inputRef}
                    autoFocus
                    fullWidth
                    placeholder={t("search")}
                    value={value}
                    onChange={(e) => onChange(e.target.value)}
                    onKeyDown={(e) => {
                        if (e.key == "Enter") onClose();
                    }}
                    inputProps={{ "aria-label": t("search") }}
                    sx={{
                        fontSize: 14,
                        fontWeight: 500,
                        letterSpacing: "-0.011em",
                    }}
                />
                {value && (
                    <IconButton
                        size="small"
                        aria-label={t("clear_search")}
                        onClick={() => {
                            onChange("");
                            inputRef.current?.focus();
                        }}
                        sx={{ color: "text.muted" }}
                    >
                        <HugeiconsIcon icon={Cancel01Icon} size={16} />
                    </IconButton>
                )}
            </Stack>
        </Dialog>
    );
};
