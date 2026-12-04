import ArrowBackIcon from "@mui/icons-material/ArrowBack";
import {
    Drawer,
    IconButton,
    Stack,
    Typography,
    type DrawerProps,
    type Theme,
} from "@mui/material";
import type { ModalVisibilityProps } from "ente-base/components/utils/modal";
import { t } from "i18next";
import React, { useContext } from "react";
import {
    lockerBodyFont,
    lockerIslandControl,
    lockerIslandSurface,
} from "../../styles/tokens";
import {
    LockerSettingsDepthContext,
    LockerSettingsPanelContext,
} from "./locker-settings-context";
import { sidebarBackgroundSx, textBaseSx } from "./locker-sidebar-styles";

export const LockerSidebarDrawer: React.FC<
    DrawerProps & { island?: boolean }
> = ({ slotProps, children, island, ...rest }) => {
    const container = useContext(LockerSettingsPanelContext);
    const paperSlotProps =
        typeof slotProps?.paper === "function" ? undefined : slotProps?.paper;

    if (container) {
        return (
            <Drawer
                {...rest}
                container={container}
                closeAfterTransition={false}
                disableEnforceFocus
                disableScrollLock
                sx={{ position: "absolute", inset: 0 }}
                slotProps={{
                    ...(slotProps ?? {}),
                    backdrop: {
                        sx: {
                            position: "absolute",
                            "&&&": { backgroundColor: "transparent" },
                        },
                    },
                    paper: {
                        ...(paperSlotProps ?? {}),
                        sx: [
                            {
                                position: "absolute",
                                top: 0,
                                width: "100%",
                                height: "100%",
                                boxSizing: "border-box",
                                boxShadow: "none",
                                border: 0,
                                scrollbarWidth: "thin",
                                "&&": { padding: 0 },
                                backgroundColor: "background.paper2",
                            },
                            paperSlotProps?.sx as never,
                        ],
                    },
                }}
            >
                {children}
            </Drawer>
        );
    }

    return (
        <Drawer
            {...rest}
            closeAfterTransition={false}
            slotProps={{
                backdrop: {
                    sx: (theme) => ({
                        [theme.breakpoints.down("sm")]: {
                            "&&&": { backgroundColor: "transparent" },
                        },
                    }),
                },
                ...(slotProps ?? {}),
                paper: {
                    ...(paperSlotProps ?? {}),
                    sx: [
                        {
                            width: { xs: "100%", sm: 375 },
                            scrollbarWidth: "thin",
                            "&&": { padding: 0 },
                        },
                        sidebarBackgroundSx,
                        ...(island ? [islandPaperSx] : []),
                        paperSlotProps?.sx as never,
                    ],
                },
            }}
        >
            {children}
        </Drawer>
    );
};

const islandPaperSx = (theme: Theme) => ({
    [theme.breakpoints.up("sm")]: {
        top: "11px",
        right: "11px",
        bottom: "11px",
        height: "auto",
        borderRadius: "20px",
        border: 0,
    },
    "--locker-backgroundBase": lockerIslandSurface.light,
    "--locker-fillLight": lockerIslandControl.light,
    "--locker-row": lockerIslandControl.light,
    "--locker-row-hover": "#eaeaea",
    "--locker-row-active": "#dedede",
    backgroundColor: lockerIslandSurface.light,
    ...theme.applyStyles("dark", {
        "--locker-backgroundBase": lockerIslandSurface.dark,
        "--locker-fillLight": lockerIslandControl.dark,
        "--locker-row": lockerIslandControl.dark,
        "--locker-row-hover": "#292929",
        "--locker-row-active": "#141414",
        backgroundColor: lockerIslandSurface.dark,
    }),
});

export type LockerNestedSidebarDrawerVisibilityProps = ModalVisibilityProps & {
    onRootClose: () => void;
};

const LockerNestedSidebarDrawer: React.FC<
    LockerNestedSidebarDrawerVisibilityProps & DrawerProps
> = ({ onClose, onRootClose, ...rest }) => {
    const inPanel = !!useContext(LockerSettingsPanelContext);
    const depth = useContext(LockerSettingsDepthContext);
    const handleClose: DrawerProps["onClose"] = (_, reason) => {
        if (reason == "backdropClick" || (inPanel && depth == 0)) {
            onClose();
            onRootClose();
        } else {
            onClose();
        }
    };

    return (
        <LockerSidebarDrawer
            transitionDuration={0}
            slotProps={{
                backdrop: { sx: { "&&&": { backgroundColor: "transparent" } } },
            }}
            onClose={handleClose}
            {...rest}
        />
    );
};

interface LockerSidebarTitlebarProps {
    onClose: () => void;
    title: string;
    actionButton?: React.ReactNode;
    closeLabel?: string;
    tooltip?: string;
    hideBackButton?: boolean;
}

export const LockerSidebarTitlebar: React.FC<LockerSidebarTitlebarProps> = ({
    title,
    onClose,
    actionButton,
    closeLabel,
    tooltip,
    hideBackButton,
}) => (
    <Stack
        direction="row"
        sx={{
            alignItems: "center",
            gap: "4px",
            flexShrink: 0,
            minHeight: 48,
            px: "8px",
            pt: hideBackButton ? "24px" : "12px",
            pb: hideBackButton ? "26px" : "8px",
        }}
    >
        {!hideBackButton && (
            <IconButton
                aria-label={closeLabel ?? t("go_back")}
                onClick={onClose}
                color="primary"
            >
                <ArrowBackIcon />
            </IconButton>
        )}
        <Typography
            variant="h3"
            noWrap
            title={tooltip}
            sx={[
                textBaseSx,
                {
                    flex: 1,
                    minWidth: 0,
                    pl: hideBackButton ? "16px" : 0,
                    fontFamily: lockerBodyFont,
                    fontSize: "18px",
                    lineHeight: "24px",
                    fontWeight: 600,
                },
            ]}
        >
            {title}
        </Typography>
        {actionButton}
    </Stack>
);

type LockerTitledNestedSidebarDrawerProps = React.PropsWithChildren<
    LockerNestedSidebarDrawerVisibilityProps &
        Pick<DrawerProps, "anchor" | "slotProps"> &
        LockerSidebarTitlebarProps
>;

export const LockerTitledNestedSidebarDrawer: React.FC<
    LockerTitledNestedSidebarDrawerProps
> = ({ open, onClose, onRootClose, anchor, slotProps, children, ...rest }) => {
    const inPanel = !!useContext(LockerSettingsPanelContext);
    const depth = useContext(LockerSettingsDepthContext);
    return (
        <LockerNestedSidebarDrawer
            {...{ open, onClose, onRootClose, anchor, slotProps }}
        >
            <LockerSidebarTitlebar
                onClose={onClose}
                hideBackButton={inPanel && depth == 0}
                {...rest}
            />
            <Stack sx={{ flex: 1, px: 2, py: 1, pb: 2, gap: 1 }}>
                <LockerSettingsDepthContext.Provider value={depth + 1}>
                    {children}
                </LockerSettingsDepthContext.Provider>
            </Stack>
        </LockerNestedSidebarDrawer>
    );
};

export const LockerNestedSettingsLevel: React.FC<React.PropsWithChildren> = ({
    children,
}) => {
    const depth = useContext(LockerSettingsDepthContext);
    return (
        <LockerSettingsDepthContext.Provider value={depth + 1}>
            {children}
        </LockerSettingsDepthContext.Provider>
    );
};
