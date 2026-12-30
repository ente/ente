import { clearExtensionUnlock, isExtensionPopup } from "@/services/extension";
import { openMobileAppDownload } from "@/utils/mobile-app";
import {
    Cancel01Icon,
    Logout03Icon,
    MoreVerticalIcon,
    Search01Icon,
    SmartPhone01Icon,
    SquareLock01Icon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Box,
    Divider,
    IconButton,
    InputBase,
    Menu,
    MenuItem,
    Stack,
    type Theme,
    Typography,
} from "@mui/material";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { useBaseContext } from "ente-base/context";
import { t } from "i18next";
import React, { useEffect, useRef, useState } from "react";

export const islandSurfaceLight = "#fff";
const islandSurfaceDark = "#212121";
const controlDark = "#212121";
export const islandControlLight = "#f4f4f4";
export const islandControlDark = "#161616";
export const groundLight = "#f4f4f4";
export const groundDark = "#161616";

interface AuthLayoutProps extends React.PropsWithChildren {
    userEmail?: string;
    searchTerm: string;
    onSearchTermChange: (term: string) => void;
}

export const AuthLayout: React.FC<AuthLayoutProps> = ({
    userEmail,
    searchTerm,
    onSearchTermChange,
    children,
}) => (
    <Stack
        sx={(theme) => ({
            height: "100svh",
            backgroundColor: groundLight,
            ...theme.applyStyles("dark", { backgroundColor: groundDark }),
        })}
    >
        <TopBar {...{ userEmail, searchTerm, onSearchTermChange }} />
        <Stack
            component="main"
            sx={(theme) => ({
                flex: 1,
                minHeight: 0,
                overflowY: "auto",
                [theme.breakpoints.up("sm")]: {
                    mx: 3,
                    mb: 3,
                    borderRadius: "20px",
                    backgroundColor: islandSurfaceLight,
                    ...theme.applyStyles("dark", {
                        backgroundColor: islandSurfaceDark,
                    }),
                },
            })}
        >
            {children}
        </Stack>
    </Stack>
);

interface TopBarProps {
    userEmail?: string;
    searchTerm: string;
    onSearchTermChange: (term: string) => void;
}

const TopBar: React.FC<TopBarProps> = ({
    userEmail,
    searchTerm,
    onSearchTermChange,
}) => (
    <Stack
        component="header"
        direction="row"
        sx={{
            flexShrink: 0,
            alignItems: "center",
            gap: 1.5,
            px: { xs: 2, sm: 3 },
            py: { xs: 1.5, sm: 2 },
        }}
    >
        <Box
            component="img"
            src="/images/app-icons/auth.svg"
            alt="Ente Auth"
            draggable={false}
            sx={{ width: 30, height: 30, flexShrink: 0 }}
        />
        <Box sx={{ flex: 1, display: "flex", justifyContent: "flex-end" }}>
            <SearchField value={searchTerm} onChange={onSearchTermChange} />
        </Box>
        {isExtensionPopup() && <ExtensionLock />}
        <AccountMenu email={userEmail} />
    </Stack>
);

interface SearchFieldProps {
    value: string;
    onChange: (value: string) => void;
}

const SearchField: React.FC<SearchFieldProps> = ({ value, onChange }) => {
    const inputRef = useRef<HTMLInputElement>(null);

    useEffect(() => {
        const handleKeyDown = (e: KeyboardEvent) => {
            if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() == "k") {
                e.preventDefault();
                inputRef.current?.focus();
                inputRef.current?.select();
            }
        };
        document.addEventListener("keydown", handleKeyDown);
        return () => document.removeEventListener("keydown", handleKeyDown);
    }, []);

    return (
        <Stack
            direction="row"
            sx={(theme) => ({
                width: { xs: "100%", sm: 488 },
                height: 40,
                pl: 1.5,
                pr: 0.5,
                gap: 1,
                alignItems: "center",
                borderRadius: "12px",
                border: "1px solid transparent",
                transition: "border-color 150ms ease-in-out",
                backgroundColor: islandSurfaceLight,
                "&:focus-within": { borderColor: "stroke.muted" },
                ...theme.applyStyles("dark", { backgroundColor: controlDark }),
            })}
        >
            <Box sx={{ display: "flex", color: "text.muted" }}>
                <HugeiconsIcon
                    icon={Search01Icon}
                    size={18}
                    strokeWidth={1.8}
                />
            </Box>
            <InputBase
                inputRef={inputRef}
                autoFocus
                fullWidth
                placeholder={t("auth_search_codes")}
                value={value}
                onChange={(e) => onChange(e.target.value)}
                onKeyDown={(e) => {
                    if (e.key == "Escape") {
                        if (value) onChange("");
                        else inputRef.current?.blur();
                    }
                }}
                inputProps={{ "aria-label": t("auth_search_codes") }}
                sx={{ fontSize: 14, fontWeight: 500 }}
            />
            {value ? (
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
            ) : (
                <Box
                    component="kbd"
                    aria-hidden
                    sx={(theme) => ({
                        display: { xs: "none", sm: "flex" },
                        alignItems: "center",
                        flexShrink: 0,
                        height: 24,
                        mr: 0.5,
                        px: 0.75,
                        borderRadius: "6px",
                        fontFamily: "inherit",
                        fontSize: 12,
                        fontWeight: 600,
                        lineHeight: 1,
                        color: "text.muted",
                        backgroundColor: islandControlLight,
                        ...theme.applyStyles("dark", {
                            backgroundColor: islandControlDark,
                        }),
                    })}
                >
                    {searchShortcutLabel()}
                </Box>
            )}
        </Stack>
    );
};

const searchShortcutLabel = () =>
    /Mac|iPhone|iPad/.test(navigator.platform) ? "⌘K" : "Ctrl K";

const ExtensionLock = () => {
    const { onGenericError } = useBaseContext();

    const handleLock = () => {
        void clearExtensionUnlock().then(
            () => window.location.reload(),
            onGenericError,
        );
    };

    return (
        <FocusVisibleButton
            color="secondary"
            aria-label={t("lock")}
            title={t("lock")}
            onClick={handleLock}
            sx={toolbarButtonSx}
        >
            <HugeiconsIcon
                icon={SquareLock01Icon}
                size={18}
                strokeWidth={1.8}
            />
        </FocusVisibleButton>
    );
};

const AccountMenu = ({ email }: { email?: string }) => {
    const { logout, showMiniDialog } = useBaseContext();
    const [anchorEl, setAnchorEl] = useState<HTMLElement | null>(null);

    const close = () => setAnchorEl(null);

    const handleGetApp = () => {
        close();
        openMobileAppDownload();
    };

    const handleLogout = () => {
        close();
        showMiniDialog({
            message: t("logout_message"),
            kind: "info",
            continue: { text: t("logout"), color: "critical", action: logout },
            buttonDirection: "row",
        });
    };

    return (
        <>
            <FocusVisibleButton
                color="secondary"
                aria-label={t("more")}
                aria-haspopup="menu"
                aria-expanded={!!anchorEl}
                onClick={(e) => setAnchorEl(e.currentTarget)}
                sx={toolbarButtonSx}
            >
                <HugeiconsIcon
                    icon={MoreVerticalIcon}
                    size={18}
                    strokeWidth={2.2}
                />
            </FocusVisibleButton>
            <Menu
                anchorEl={anchorEl}
                open={!!anchorEl}
                onClose={close}
                anchorOrigin={{ vertical: "bottom", horizontal: "right" }}
                transformOrigin={{ vertical: "top", horizontal: "right" }}
                slotProps={{
                    paper: {
                        sx: (theme) => ({
                            mt: 1,
                            minWidth: 200,
                            borderRadius: "12px",
                            border: "1px solid",
                            borderColor: "stroke.faint",
                            boxShadow: "0 12px 32px rgba(0, 0, 0, 0.12)",
                            backgroundImage: "none",
                            backgroundColor: islandSurfaceLight,
                            ...theme.applyStyles("dark", {
                                backgroundColor: "#212121",
                            }),
                        }),
                    },
                    list: { sx: { py: 0.5 } },
                }}
            >
                {email && (
                    <Stack
                        component="li"
                        role="presentation"
                        sx={{
                            px: 2,
                            py: 1.25,
                            gap: 0.5,
                            maxWidth: 310,
                            overflowWrap: "anywhere",
                        }}
                    >
                        <Typography variant="mini" sx={{ color: "text.muted" }}>
                            {t("auth_signed_in_as")}
                        </Typography>
                        <Typography variant="small">{email}</Typography>
                    </Stack>
                )}
                {email && <Divider sx={{ my: "4px !important" }} />}
                <MenuItem onClick={handleGetApp} sx={menuItemSx}>
                    <HugeiconsIcon
                        icon={SmartPhone01Icon}
                        size={18}
                        strokeWidth={1.8}
                    />
                    {t("auth_get_mobile_app")}
                </MenuItem>
                <Divider sx={{ my: "4px !important" }} />
                <MenuItem
                    onClick={handleLogout}
                    sx={{ ...menuItemSx, color: "critical.main" }}
                >
                    <HugeiconsIcon
                        icon={Logout03Icon}
                        size={18}
                        strokeWidth={1.8}
                    />
                    {t("logout")}
                </MenuItem>
            </Menu>
        </>
    );
};

const toolbarButtonSx = (theme: Theme) => ({
    minWidth: 0,
    width: 36,
    height: 36,
    p: 0,
    flexShrink: 0,
    borderRadius: "10px",
    color: "text.base",
    backgroundColor: islandSurfaceLight,
    "&:hover": { backgroundColor: "#ececec" },
    ...theme.applyStyles("dark", {
        backgroundColor: controlDark,
        "&:hover": { backgroundColor: "#2b2b2b" },
    }),
});

const menuItemSx = {
    gap: 1.5,
    mx: 0.5,
    px: 1.5,
    py: 1.25,
    borderRadius: "8px",
    fontSize: 14,
    fontWeight: 600,
};
