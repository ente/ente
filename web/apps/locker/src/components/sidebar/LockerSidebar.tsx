import type { LockerCollection } from "@/types";
import { Cancel01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Box,
    Dialog,
    Divider,
    IconButton,
    Stack,
    ThemeProvider,
    Typography,
    useMediaQuery,
    type Theme,
} from "@mui/material";
import { RowCard } from "ente-base/components/v2/RowCard";
import { useBaseContext } from "ente-base/context";
import {
    mergeLegacySuggestedUsers,
    type LegacySuggestedUser,
} from "ente-contacts/legacy";
import { t } from "i18next";
import dynamic from "next/dynamic";
import React, { useCallback, useEffect, useMemo, useState } from "react";
import { LockerAuthenticateUser } from "../auth/LockerAuthenticateUser";
import { LockerAboutDrawer } from "./LockerAboutDrawer";
import { LockerAccountDrawer } from "./LockerAccountDrawer";
import { LockerSidebarDrawer } from "./LockerSidebarShell";
import { LockerSupportDrawer } from "./LockerSupportDrawer";
import { LockerThemeDrawer } from "./LockerThemeDrawer";
import { LockerSettingsPanelContext } from "./locker-settings-context";
import { lockerSettingsTheme } from "./locker-settings-theme";

import { LockerSecurityDrawer } from "./LockerSecurityDrawer";
import {
    familyColor,
    h1Sx,
    largeSx,
    usageBarSx,
    usageCardSx,
    usageMutedSx,
} from "./locker-sidebar-styles";

const legendItems = [
    { key: "usageYou", color: "accent.main" },
    { key: "usageFamily", color: familyColor },
];

const LockerLegacyDrawer = dynamic(
    () =>
        import("./LockerLegacyDrawer").then(
            ({ LockerLegacyDrawer }) => LockerLegacyDrawer,
        ),
    { ssr: false },
);

interface LockerSidebarProps {
    open: boolean;
    onClose: () => void;
    collections: LockerCollection[];
    userDetails?: {
        email: string;
        usage: number;
        storageLimit: number;
        fileCount: number;
        lockerFileLimit: number;
        isPartOfFamily: boolean;
        lockerFamilyFileCount?: number;
    };
}

export const LockerSidebar: React.FC<LockerSidebarProps> = (props) => (
    <ThemeProvider theme={lockerSettingsTheme}>
        <LockerSidebarContent {...props} />
    </ThemeProvider>
);

const LockerSidebarContent: React.FC<LockerSidebarProps> = ({
    open,
    onClose,
    collections,
    userDetails,
}) => {
    const { logout, showMiniDialog } = useBaseContext();
    const handleLogout = () =>
        showMiniDialog({
            message: t("logout_message"),
            kind: "info",
            continue: { text: t("logout"), color: "critical", action: logout },
            buttonDirection: "row",
        });
    const [isThemeOpen, setIsThemeOpen] = useState(false);
    const [isAccountOpen, setIsAccountOpen] = useState(false);
    const [isLegacyAuthenticateOpen, setIsLegacyAuthenticateOpen] =
        useState(false);
    const [isLegacyOpen, setIsLegacyOpen] = useState(false);
    const [isSupportOpen, setIsSupportOpen] = useState(false);
    const [isSecurityOpen, setIsSecurityOpen] = useState(false);
    const [isAboutOpen, setIsAboutOpen] = useState(false);
    const legacySuggestedUsers = useMemo(() => {
        const participants: LegacySuggestedUser[] = collections.flatMap(
            (collection) =>
                [collection.owner, ...collection.sharees]
                    .filter(
                        (
                            participant,
                        ): participant is { id: number; email: string } =>
                            !!participant.email?.trim(),
                    )
                    .map((participant) => ({
                        id: participant.id,
                        email: participant.email,
                    })),
        );
        return mergeLegacySuggestedUsers(participants);
    }, [collections]);

    const maxFileCount = userDetails
        ? Math.max(userDetails.lockerFileLimit, 1)
        : 1;
    const userProgress = userDetails
        ? Math.min(userDetails.fileCount / maxFileCount, 1)
        : 0;
    const showFamilyBreakup =
        !!userDetails &&
        userDetails.isPartOfFamily &&
        typeof userDetails.lockerFamilyFileCount === "number";
    const familyProgress = showFamilyBreakup
        ? Math.min((userDetails.lockerFamilyFileCount ?? 0) / maxFileCount, 1)
        : 0;
    const formattedUsed = new Intl.NumberFormat().format(
        userDetails?.fileCount ?? 0,
    );
    const formattedMax = new Intl.NumberFormat().format(maxFileCount);

    const wide = useMediaQuery((theme: Theme) => theme.breakpoints.up("md"));
    const [panel, setPanel] = useState<HTMLDivElement | null>(null);
    const panelContainer = useCallback(() => panel, [panel]);

    const closeSections = () => {
        setIsAccountOpen(false);
        setIsLegacyOpen(false);
        setIsSupportOpen(false);
        setIsAboutOpen(false);
        setIsSecurityOpen(false);
        setIsThemeOpen(false);
    };

    const openSection = (show: (open: boolean) => void) => () => {
        if (wide) closeSections();
        show(true);
    };

    const hasOpenSection =
        isAccountOpen ||
        isLegacyOpen ||
        isSupportOpen ||
        isAboutOpen ||
        isSecurityOpen ||
        isThemeOpen;

    useEffect(() => {
        if (open && wide && !hasOpenSection) setIsAccountOpen(true);
    }, [open, wide, hasOpenSection]);

    useEffect(() => {
        if (!open) {
            setIsAccountOpen(false);
            setIsLegacyAuthenticateOpen(false);
            setIsLegacyOpen(false);
            setIsSupportOpen(false);
            setIsAboutOpen(false);
            setIsSecurityOpen(false);
            setIsThemeOpen(false);
        }
    }, [open]);

    const header = (
        <Stack
            direction="row"
            sx={{
                flexShrink: 0,
                alignItems: "center",
                justifyContent: "space-between",
                gap: 1,
                p: wide ? "4px 4px 0 8px" : "20px 16px 12px 20px",
            }}
        >
            <Box sx={{ minWidth: 0 }}>
                <Typography variant="h2" component="h2">
                    {t("settings")}
                </Typography>
            </Box>
            <IconButton
                aria-label={t("close")}
                onClick={onClose}
                sx={{
                    flexShrink: 0,
                    width: 40,
                    height: 40,
                    bgcolor: "fill.muted",
                }}
                color="primary"
            >
                <HugeiconsIcon icon={Cancel01Icon} size={18} strokeWidth={2} />
            </IconButton>
        </Stack>
    );

    const menu = (
        <Box
            sx={{
                flex: 1,
                minHeight: 0,
                overflowY: "auto",
                overscrollBehavior: "contain",
                p: "0 12px 24px",
                "&&& .MuiButton-root:hover": { bgcolor: activeRowColor },
            }}
        >
            {userDetails && (
                <Box sx={usageCardSx}>
                    <Typography sx={[largeSx, usageMutedSx]}>
                        {t("itemsStored")}
                    </Typography>
                    <Typography sx={{ ...h1Sx, mt: 0.5 }}>
                        {formattedUsed}
                        <Box
                            component="span"
                            sx={usageMutedSx}
                        >{` ${t("of_")} `}</Box>
                        {formattedMax}
                    </Typography>
                    <Box sx={usageBarSx}>
                        {showFamilyBreakup && (
                            <Box
                                sx={{
                                    width: `${familyProgress * 100}%`,
                                    bgcolor: familyColor,
                                }}
                            />
                        )}
                        <Box
                            sx={{
                                width: `${userProgress * 100}%`,
                                bgcolor: "accent.main",
                            }}
                        />
                    </Box>
                    {showFamilyBreakup ? (
                        <Stack
                            direction="row"
                            sx={{ gap: 2, mt: 1.5, alignItems: "center" }}
                        >
                            {legendItems.map(({ key, color }) => (
                                <Stack
                                    key={key}
                                    direction="row"
                                    sx={{ gap: 0.75, alignItems: "center" }}
                                >
                                    <Box
                                        sx={{
                                            width: 8,
                                            height: 8,
                                            borderRadius: "50%",
                                            bgcolor: color,
                                        }}
                                    />
                                    <Typography
                                        variant="mini"
                                        sx={{
                                            color: familyColor,
                                            fontWeight: "bold",
                                        }}
                                    >
                                        {t(key)}
                                    </Typography>
                                </Stack>
                            ))}
                        </Stack>
                    ) : (
                        <Box sx={{ height: 16 }} />
                    )}
                </Box>
            )}
            <Stack sx={{ mt: 2 }}>
                <Box sx={activeRowSx(wide && isLegacyOpen)}>
                    <RowCard
                        variant="parent"
                        title={t("legacy")}
                        onClick={() => setIsLegacyAuthenticateOpen(true)}
                    />
                </Box>
                <Box sx={activeRowSx(wide && isAccountOpen)}>
                    <RowCard
                        variant="parent"
                        title={t("account")}
                        onClick={openSection(setIsAccountOpen)}
                    />
                </Box>
                <Box sx={activeRowSx(wide && isSecurityOpen)}>
                    <RowCard
                        variant="parent"
                        title={t("security")}
                        onClick={openSection(setIsSecurityOpen)}
                    />
                </Box>
                <Box sx={activeRowSx(wide && isThemeOpen)}>
                    <RowCard
                        variant="parent"
                        title={t("appearance")}
                        onClick={openSection(setIsThemeOpen)}
                    />
                </Box>
                <Box sx={activeRowSx(wide && isSupportOpen)}>
                    <RowCard
                        variant="parent"
                        title={t("help_and_support")}
                        onClick={openSection(setIsSupportOpen)}
                    />
                </Box>
                <Box sx={activeRowSx(wide && isAboutOpen)}>
                    <RowCard
                        variant="parent"
                        title={t("about")}
                        onClick={openSection(setIsAboutOpen)}
                    />
                </Box>
                <Divider sx={{ mx: 2.5, my: 1 }} />
                <RowCard
                    variant="parent"
                    title={
                        <Box component="span" sx={{ color: "critical.main" }}>
                            {t("logout")}
                        </Box>
                    }
                    endIcon={null}
                    onClick={handleLogout}
                />
            </Stack>
        </Box>
    );

    const sections = (
        <>
            <LockerSecurityDrawer
                open={isSecurityOpen}
                onClose={() => setIsSecurityOpen(false)}
                onRootClose={onClose}
            />

            <LockerAccountDrawer
                open={isAccountOpen}
                onClose={() => setIsAccountOpen(false)}
                onRootClose={onClose}
                email={userDetails?.email}
            />
            <LockerLegacyDrawer
                open={isLegacyOpen}
                onClose={() => setIsLegacyOpen(false)}
                onRootClose={onClose}
                suggestedUsers={legacySuggestedUsers}
            />
            <LockerAuthenticateUser
                open={isLegacyAuthenticateOpen}
                onClose={() => setIsLegacyAuthenticateOpen(false)}
                onAuthenticate={openSection(setIsLegacyOpen)}
            />
            <LockerSupportDrawer
                open={isSupportOpen}
                onClose={() => setIsSupportOpen(false)}
                onRootClose={onClose}
            />
            <LockerAboutDrawer
                open={isAboutOpen}
                onClose={() => setIsAboutOpen(false)}
                onRootClose={onClose}
            />
            <LockerThemeDrawer
                open={isThemeOpen}
                onClose={() => setIsThemeOpen(false)}
                onRootClose={onClose}
            />
        </>
    );

    if (!wide) {
        return (
            <>
                <LockerSidebarDrawer
                    open={open}
                    onClose={onClose}
                    anchor="left"
                >
                    <Stack
                        sx={{
                            height: "100dvh",
                            minHeight: 0,
                            overflow: "hidden",
                        }}
                    >
                        {header}
                        {menu}
                    </Stack>
                </LockerSidebarDrawer>
                {sections}
            </>
        );
    }

    return (
        <Dialog
            open={open}
            onClose={onClose}
            maxWidth={false}
            aria-label={t("settings")}
            slotProps={{
                paper: {
                    sx: {
                        width: "min(1200px, calc(100vw - 48px))",
                        maxWidth: "calc(100vw - 48px)",
                        height: "min(900px, calc(100% - 48px))",
                        maxHeight: "calc(100% - 48px)",
                        m: 3,
                        p: 2,
                        gap: 2,
                        boxSizing: "border-box",
                        borderRadius: "24px",
                        backgroundImage: "none",
                        overflow: "hidden",
                        bgcolor: "background.default",
                    },
                },
            }}
        >
            {header}
            <Box
                sx={{
                    display: "grid",
                    gridTemplateColumns: "360px minmax(0, 1fr)",
                    gap: 3,
                    flex: 1,
                    minHeight: 0,
                }}
            >
                <Box
                    sx={{
                        display: "flex",
                        flexDirection: "column",
                        minHeight: 0,
                        overflow: "hidden",
                    }}
                >
                    {menu}
                </Box>
                <Box
                    ref={setPanel}
                    sx={{
                        position: "relative",
                        minWidth: 0,
                        minHeight: 0,
                        borderRadius: "20px",
                        overflow: "hidden",
                        bgcolor: "background.paper2",
                    }}
                >
                    <LockerSettingsPanelContext.Provider value={panelContainer}>
                        {panel && sections}
                    </LockerSettingsPanelContext.Provider>
                </Box>
            </Box>
        </Dialog>
    );
};

const activeRowColor =
    "color-mix(in srgb, var(--mui-palette-text-base) 8%, var(--mui-palette-background-paper))";

const activeRowSx = (active: boolean) => ({
    "&&&& > *": active ? { bgcolor: activeRowColor } : {},
});
