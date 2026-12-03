import { navigationRailTopPadding } from "@/components/gallery/header-styles";
import { SearchBar } from "@/components/SearchBar";
import { EntePhotosIcon } from "@/components/sidebar/EnteAppIcon";
import { Sidebar } from "@/components/sidebar/Sidebar";
import { useIsOffline } from "@/components/utils/use-is-offline";
import { uploadManager } from "@/services/upload-manager";
import {
    Home01Icon,
    Settings01Icon,
    Upload01Icon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, Stack, Tooltip, useMediaQuery, useTheme } from "@mui/material";
import { TranslucentLoadingOverlay } from "ente-base/components/loaders";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { useModalVisibility } from "ente-base/components/utils/modal";
import { ut } from "ente-base/i18n";
import { PseudoCollectionID } from "ente-new/photos/services/collection-summary";
import type { SidebarActionID } from "ente-new/photos/services/search/types";
import { t } from "i18next";
import {
    useCallback,
    useEffect,
    useImperativeHandle,
    useState,
    type ReactNode,
} from "react";
import {
    gallerySections,
    sectionDefinition,
    selectRailSection,
    type GallerySectionID,
} from "../sections/registry";
import {
    activeSectionID,
    type GalleryNavigationState,
} from "./navigation-state";

import type { GallerySectionPresentation } from "./GallerySectionLayout";
import { NavigationSlide } from "./NavigationSlide";
import {
    GalleryCornerControlsContext,
    usePhotosNavigation,
} from "./PhotosNavigationContext";

interface PhotosNavigationShellProps {
    onUpload: () => void;
    navigation: GalleryNavigationState;
}

export interface PhotosNavigationShellHandle {
    showSettings: (action?: SidebarActionID) => void;
}

export const PhotosNavigationShell: React.FC<
    PhotosNavigationShellProps & {
        ref?: React.Ref<PhotosNavigationShellHandle>;
        isFirstLoad: boolean;
        children: (presentation: GallerySectionPresentation) => ReactNode;
        collectionNameByID: Map<number, string>;
        onAuthenticateUser: () => Promise<boolean>;
    }
> = ({
    ref,
    isFirstLoad,
    navigation,
    collectionNameByID,
    onAuthenticateUser,
    children,
    onUpload,
}) => {
    const actions = usePhotosNavigation();
    const { showCleanupView } = actions;
    const sectionID = activeSectionID(navigation);
    const hasNavigation = sectionDefinition(sectionID).hasNavigation;
    const isHome =
        !navigation.overlay &&
        navigation.destination.section === "albums" &&
        navigation.destination.collectionID === PseudoCollectionID.all;

    const { show: showSidebar, props: sidebarVisibilityProps } =
        useModalVisibility();
    const [pendingSidebarAction, setPendingSidebarAction] =
        useState<SidebarActionID>();
    const [settingsLoading, setSettingsLoading] = useState(false);
    const [cornerControls, setCornerControls] = useState<HTMLDivElement | null>(
        null,
    );
    const showSettings = useCallback(
        (action?: SidebarActionID) => {
            setPendingSidebarAction(action);
            showSidebar();
        },
        [showSidebar],
    );
    const handleSidebarActionHandled = useCallback(
        () => setPendingSidebarAction(undefined),
        [],
    );
    useImperativeHandle(ref, () => ({ showSettings }), [showSettings]);
    const isOffline = useIsOffline();
    const reduceMotion = useMediaQuery("(prefers-reduced-motion: reduce)");
    const [navigationCollapsed, setNavigationCollapsed] = useState(isHome);
    const mobile = useMediaQuery(useTheme().breakpoints.down("md"));
    const panelOpen = hasNavigation && !navigationCollapsed;
    const { show: showMobileNavigation, props: mobileDrawerProps } =
        useModalVisibility();
    const { onClose: closeMobileNavigation } = mobileDrawerProps;
    const navigationOpen =
        hasNavigation && (mobile ? mobileDrawerProps.open : panelOpen);
    const toggleNavigation = () => {
        if (mobile) {
            if (mobileDrawerProps.open) closeMobileNavigation();
            else showMobileNavigation();
        } else {
            setNavigationCollapsed((collapsed) => !collapsed);
        }
    };
    const panelMode =
        navigation.destination.albumMode ?? navigation.destination.section;
    useEffect(() => {
        setNavigationCollapsed(isHome);
    }, [panelMode, isHome, sectionID, navigation.destination.section]);
    useEffect(() => {
        if (!mobile) closeMobileNavigation();
    }, [mobile, closeMobileNavigation]);
    return (
        <Stack
            sx={(theme) => ({
                flex: 1,
                minWidth: 0,
                minHeight: 0,
                "--photos-gallery-frame": "#F4F4F4",
                bgcolor: "var(--photos-gallery-frame)",
                ...theme.applyStyles("dark", {
                    "--photos-gallery-frame": "#161616",
                }),
            })}
        >
            <Stack
                direction="row"
                sx={{
                    flex: 1,
                    minWidth: 0,
                    minHeight: 0,
                    overflow: "clip",
                    p: { xs: "16px 8px 8px 0", sm: "20px 11px 11px 0" },
                }}
            >
                <NavigationSlide
                    open
                    width={{ xs: 56, sm: 72 }}
                    reduceMotion={reduceMotion}
                    rail
                >
                    <Box
                        component="nav"
                        sx={{
                            display: "flex",
                            height: "100%",
                            flexDirection: "column",
                            alignItems: "center",
                            flexShrink: 0,
                            width: "100%",
                            pt: `${navigationRailTopPadding}px`,
                            gap: "12px",
                            "& .MuiButton-colorSecondary": {
                                bgcolor: "transparent",
                                "&:hover": { bgcolor: "fill.fainter" },
                                '&[aria-pressed="true"]': {
                                    color: "accent.main",
                                },
                                "& > svg": { width: 24, height: 24 },
                            },
                        }}
                    >
                        <FocusVisibleButton
                            color="secondary"
                            aria-label={ut("Go to Home")}
                            onClick={actions.goHome}
                            sx={{
                                minWidth: 0,
                                flexShrink: 0,
                                mb: "14px",
                                p: 0,
                                borderRadius: "8px",
                            }}
                        >
                            <EntePhotosIcon size={30} />
                        </FocusVisibleButton>
                        <NormalNavigationRail
                            navigation={navigation}
                            isHome={isHome}
                            isSettingsOpen={sidebarVisibilityProps.open}
                            onSidebar={() => showSettings()}
                            mobile={mobile}
                            navigationOpen={navigationOpen}
                            onSelect={(id) =>
                                selectRailSection(sectionDefinition(id), id, {
                                    navigation,
                                    mobile,
                                    open: () => actions.openSection(id),
                                    togglePanel: toggleNavigation,
                                    closeDrawer: closeMobileNavigation,
                                    openPanel: () => {
                                        setNavigationCollapsed(false);
                                        if (mobile) showMobileNavigation();
                                    },
                                })
                            }
                        />
                    </Box>
                </NavigationSlide>
                <Stack
                    sx={{
                        position: "relative",
                        flex: 1,
                        minWidth: 0,
                        minHeight: 0,
                    }}
                >
                    <GalleryCornerControlsContext value={cornerControls}>
                        {children({
                            collapsed: !panelOpen,
                            mobile,
                            mobileDrawerProps,
                            reduceMotion,
                            isFirstLoad,
                            isOffline,
                        })}
                    </GalleryCornerControlsContext>
                    <Box
                        sx={{
                            position: "absolute",
                            right: {
                                xs: "calc(16px + env(safe-area-inset-right, 0px))",
                                sm: "calc(24px + env(safe-area-inset-right, 0px))",
                            },
                            bottom: {
                                xs: "calc(16px + env(safe-area-inset-bottom, 0px))",
                                sm: "calc(13px + env(safe-area-inset-bottom, 0px))",
                            },
                            zIndex: "appBar",
                            display: "flex",
                            alignItems: "center",
                            pointerEvents: "none",
                        }}
                    >
                        <Box
                            ref={setCornerControls}
                            sx={{
                                position: "absolute",
                                right: "calc(100% + 8px)",
                                top: "50%",
                                transform: "translateY(-50%)",
                                display: "flex",
                                pointerEvents: "auto",
                            }}
                        />
                        <UploadButton onClick={onUpload} />
                    </Box>
                </Stack>
            </Stack>
            <Sidebar
                {...sidebarVisibilityProps}
                pendingAction={pendingSidebarAction}
                onActionHandled={handleSidebarActionHandled}
                onShowLargeFiles={() => showCleanupView("large-files")}
                onShowDuplicates={() => showCleanupView("duplicates")}
                collectionNameByID={collectionNameByID}
                onAuthenticateUser={onAuthenticateUser}
                setLoading={setSettingsLoading}
            />
            {settingsLoading && <TranslucentLoadingOverlay />}
        </Stack>
    );
};

const NormalNavigationRail = ({
    navigation,
    isHome,
    isSettingsOpen,
    onSidebar,
    mobile,
    navigationOpen,
    onSelect,
}: {
    navigation: GalleryNavigationState;
    isHome: boolean;
    isSettingsOpen: boolean;
    onSidebar: () => void;
    mobile: boolean;
    navigationOpen: boolean;
    onSelect: (id: GallerySectionID) => void;
}) => (
    <>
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
            <HomeButton selected={isHome} />
            <SearchBar
                isInSearchMode={navigation.overlay?.section === "search"}
                isSettingsOpen={isSettingsOpen}
            />
            {(Object.keys(gallerySections) as GallerySectionID[]).map((id) => {
                const definition = sectionDefinition(id);
                const rail = definition.rail;
                if (!rail || (rail.available && !rail.available())) return null;
                const SelectedIcon = rail.selectedIcon;
                const selected = rail.selected
                    ? rail.selected(navigation, navigationOpen)
                    : navigationOpen &&
                      !isHome &&
                      navigation.overlay?.section !== "search" &&
                      navigation.destination.section === id;
                return (
                    <Tooltip
                        key={id}
                        title={rail.label()}
                        placement="right"
                        disableInteractive
                    >
                        <FocusVisibleButton
                            color="secondary"
                            aria-label={rail.label()}
                            aria-pressed={selected}
                            aria-haspopup={
                                mobile && definition.hasNavigation
                                    ? "dialog"
                                    : undefined
                            }
                            onClick={() => onSelect(id)}
                            sx={{
                                minWidth: 0,
                                width: 38,
                                height: 38,
                                flexShrink: 0,
                                p: 0,
                                borderRadius: "12px",
                                color: "text.base",
                            }}
                        >
                            {selected && SelectedIcon ? (
                                <SelectedIcon />
                            ) : (
                                <HugeiconsIcon
                                    icon={rail.icon}
                                    strokeWidth={1.8}
                                    fill={selected ? "currentColor" : "none"}
                                />
                            )}
                        </FocusVisibleButton>
                    </Tooltip>
                );
            })}
        </Stack>
        <Tooltip title={t("settings")} placement="right" disableInteractive>
            <FocusVisibleButton
                color="secondary"
                aria-label={t("settings")}
                aria-haspopup="dialog"
                onClick={onSidebar}
                sx={{
                    minWidth: 0,
                    width: 38,
                    height: 38,
                    flexShrink: 0,
                    mb: "13px",
                    p: 0,
                    borderRadius: "12px",
                }}
            >
                <HugeiconsIcon icon={Settings01Icon} strokeWidth={1.8} />
            </FocusVisibleButton>
        </Tooltip>
    </>
);

const HomeButton: React.FC<{ selected: boolean }> = ({ selected }) => {
    const { goHome } = usePhotosNavigation();
    return (
        <Tooltip title={ut("Home")} placement="right" disableInteractive>
            <FocusVisibleButton
                color="secondary"
                aria-label={ut("Home")}
                aria-pressed={selected}
                onClick={goHome}
                sx={{
                    minWidth: 0,
                    width: 38,
                    height: 38,
                    flexShrink: 0,
                    p: 0,
                    borderRadius: "12px",
                    color: "text.base",
                }}
            >
                <HugeiconsIcon
                    icon={Home01Icon}
                    strokeWidth={1.8}
                    fill={selected ? "currentColor" : "none"}
                />
            </FocusVisibleButton>
        </Tooltip>
    );
};

const UploadButton: React.FC<{ onClick: () => void }> = ({ onClick }) => (
    <FocusVisibleButton
        color="secondary"
        onClick={onClick}
        disabled={uploadManager.isUploadInProgress()}
        sx={(theme) => ({
            minWidth: 0,
            height: 50,
            pl: "20px",
            pr: "24px",
            gap: "10px",
            pointerEvents: "auto",
            borderRadius: "999px",
            textTransform: "none",
            fontSize: "16px",
            fontWeight: 500,
            letterSpacing: "0.01em",
            color: "#000",
            bgcolor: "#fff",
            border: "1px solid rgba(0, 0, 0, 0.08)",
            boxShadow: "0 8px 24px rgba(0, 0, 0, 0.12)",
            "&:hover": { bgcolor: "#F4F4F4" },
            // Stay solid when disabled; only grey out the label.
            "&.Mui-disabled": {
                opacity: 1,
                bgcolor: "#fff",
                color: "rgba(0, 0, 0, 0.38)",
            },
            ...theme.applyStyles("dark", {
                color: "#fff",
                bgcolor: "#2B2B2B",
                border: "1px solid rgba(255, 255, 255, 0.12)",
                boxShadow: "0 8px 24px rgba(0, 0, 0, 0.5)",
                "&:hover": { bgcolor: "#353535" },
                "&.Mui-disabled": {
                    opacity: 1,
                    bgcolor: "#2B2B2B",
                    color: "rgba(255, 255, 255, 0.38)",
                },
            }),
        })}
    >
        <Box
            sx={{
                width: 28,
                height: 28,
                borderRadius: "50%",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
                bgcolor: "accent.main",
                color: "accent.contrastText",
                ".Mui-disabled &": {
                    bgcolor: "action.disabledBackground",
                    color: "action.disabled",
                },
            }}
        >
            <HugeiconsIcon icon={Upload01Icon} size={15} strokeWidth={2} />
        </Box>
        {t("upload")}
    </FocusVisibleButton>
);
