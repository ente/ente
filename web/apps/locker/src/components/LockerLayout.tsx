import {
    DashboardSquare01Icon,
    Search01Icon,
    Settings01Icon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, Stack, Tooltip } from "@mui/material";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { t } from "i18next";
import React from "react";

import { lockerColors, lockerGround } from "../styles/tokens";

export type LockerRailSection = "home" | "collections";

interface LockerLayoutProps extends React.PropsWithChildren {
    activeSection: LockerRailSection;
    onSelectSection: (section: LockerRailSection) => void;
    onOpenSettings: () => void;
    onOpenSearch?: () => void;
    containerProps?: React.HTMLAttributes<HTMLDivElement>;
}

export const LockerLayout: React.FC<LockerLayoutProps> = ({
    activeSection,
    onSelectSection,
    onOpenSettings,
    onOpenSearch,
    containerProps,
    children,
}) => (
    <Stack
        {...containerProps}
        direction="row"
        sx={(theme) => ({
            height: "100dvh",
            overflow: "clip",
            position: "relative",
            p: { xs: "16px 8px 8px 0", sm: "20px 11px 11px 0" },
            backgroundColor: lockerGround.dark,
            ...theme.applyStyles("light", {
                backgroundColor: lockerGround.light,
            }),
        })}
    >
        <NavigationRail
            {...{
                activeSection,
                onSelectSection,
                onOpenSettings,
                onOpenSearch,
            }}
        />
        <Stack component="main" sx={{ flex: 1, minWidth: 0, minHeight: 0 }}>
            {children}
        </Stack>
    </Stack>
);

interface NavigationRailProps {
    activeSection: LockerRailSection;
    onSelectSection: (section: LockerRailSection) => void;
    onOpenSettings: () => void;
    onOpenSearch?: () => void;
}

const NavigationRail: React.FC<NavigationRailProps> = ({
    activeSection,
    onSelectSection,
    onOpenSettings,
    onOpenSearch,
}) => (
    <Box
        component="nav"
        sx={{
            display: "flex",
            flexDirection: "column",
            alignItems: "center",
            flexShrink: 0,
            width: { xs: 56, sm: 72 },
            pt: "16px",
            gap: "12px",
            "& .MuiButton-colorSecondary": {
                bgcolor: "transparent",
                color: "text.base",
                "&:hover": { bgcolor: "fill.fainter" },
                '&[aria-pressed="true"]': { color: lockerColors.primary.light },
                "& > svg": { width: 24, height: 24 },
            },
        }}
    >
        <FocusVisibleButton
            color="secondary"
            aria-label={t("home")}
            onClick={() => onSelectSection("home")}
            sx={{
                minWidth: 0,
                flexShrink: 0,
                mb: "14px",
                p: 0,
                borderRadius: "8px",
                "& > img": { width: 30, height: 30 },
            }}
        >
            <Box
                component="img"
                src="/images/app-icons/locker.png"
                alt="Ente Locker"
                draggable={false}
            />
        </FocusVisibleButton>
        <Stack
            sx={{
                flex: 1,
                minHeight: 0,
                width: "100%",
                alignItems: "center",
                gap: "20px",
                overflowY: "auto",
                scrollbarWidth: "none",
                mt: "-4px",
                p: "4px 0",
            }}
        >
            {onOpenSearch && (
                <Tooltip
                    title={`${t("search")} (${searchShortcutLabel()})`}
                    placement="right"
                    disableInteractive
                >
                    <FocusVisibleButton
                        color="secondary"
                        aria-label={t("search")}
                        aria-haspopup="dialog"
                        onClick={onOpenSearch}
                        sx={railButtonSx}
                    >
                        <HugeiconsIcon icon={Search01Icon} strokeWidth={1.8} />
                    </FocusVisibleButton>
                </Tooltip>
            )}
            <Tooltip
                title={t("collections")}
                placement="right"
                disableInteractive
            >
                <FocusVisibleButton
                    color="secondary"
                    aria-label={t("collections")}
                    aria-pressed={activeSection == "collections"}
                    onClick={() => onSelectSection("collections")}
                    sx={railButtonSx}
                >
                    <HugeiconsIcon
                        icon={DashboardSquare01Icon}
                        strokeWidth={1.8}
                        fill={
                            activeSection == "collections"
                                ? "currentColor"
                                : "none"
                        }
                    />
                </FocusVisibleButton>
            </Tooltip>
        </Stack>
        <Tooltip title={t("settings")} placement="right" disableInteractive>
            <FocusVisibleButton
                color="secondary"
                aria-label={t("settings")}
                aria-haspopup="dialog"
                onClick={onOpenSettings}
                sx={{ ...railButtonSx, mb: "13px" }}
            >
                <HugeiconsIcon icon={Settings01Icon} strokeWidth={1.8} />
            </FocusVisibleButton>
        </Tooltip>
    </Box>
);

const railButtonSx = {
    minWidth: 0,
    width: 38,
    height: 38,
    flexShrink: 0,
    p: 0,
    borderRadius: "12px",
};

const searchShortcutLabel = () =>
    typeof navigator != "undefined" &&
    /Mac|iPhone|iPad/.test(navigator.platform)
        ? "⌘K"
        : "Ctrl K";
