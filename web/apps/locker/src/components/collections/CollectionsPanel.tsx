import type { LockerCollection } from "@/types";
import {
    canEditCollection,
    canLeaveCollection,
    canOpenCollectionSharing,
    isImportantCollection,
    isUncategorizedCollection,
} from "@/types";
import {
    Cancel01Icon,
    Link01Icon,
    PlusSignIcon,
    Search01Icon,
    StarIcon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import FilterListRoundedIcon from "@mui/icons-material/FilterListRounded";
import {
    Box,
    ButtonBase,
    Divider,
    Drawer,
    IconButton,
    InputBase,
    Stack,
    Tooltip,
    Typography,
    useMediaQuery,
    type Theme,
} from "@mui/material";
import { savedLocalUser } from "ente-accounts/services/accounts-db";
import { t } from "i18next";
import React, { useId, useRef, useState } from "react";
import { collectionInitial } from "./collection-initial";
import { CollectionContextMenu } from "./CollectionContextMenu";
import { CollectionFilterMenu } from "./CollectionFilters";

const panelWidth = 328;

interface CollectionsPanelProps {
    open: boolean;
    onClose: () => void;
    collections: LockerCollection[];
    selectedCollectionID: number | null;
    onSelectCollection: (collectionID: number) => void;
    onCreateCollection?: () => void;
    onShareCollection?: (collection: LockerCollection) => void;
    onLeaveCollection?: (collection: LockerCollection) => void;
    onRenameCollection?: (collection: LockerCollection) => void;
    onDeleteCollection?: (collectionID: number) => void;
    filterCollectionIDs?: number[];
    onToggleFilter?: (collectionID: number) => void;
    onClearFilter?: () => void;
    trashActive?: boolean;
    onSelectTrash?: () => void;
}

export const CollectionsPanel: React.FC<CollectionsPanelProps> = (props) => {
    const { open, onClose } = props;
    const mobile = useMediaQuery((theme: Theme) =>
        theme.breakpoints.down("md"),
    );

    if (mobile) {
        return (
            <Drawer
                open={open}
                onClose={onClose}
                anchor="left"
                slotProps={{
                    backdrop: { sx: { bgcolor: "rgba(0,0,0,0.4)" } },
                    paper: {
                        sx: (theme) => ({
                            width: "100%",
                            borderRadius: 0,
                            boxShadow: "none",
                            bgcolor: "#F4F4F4",
                            ...theme.applyStyles("dark", {
                                bgcolor: "#161616",
                            }),
                        }),
                    },
                }}
            >
                <PanelContent {...props} mobile />
            </Drawer>
        );
    }

    return (
        <Box
            inert={!open}
            sx={{
                position: "relative",
                flexShrink: 0,
                width: open ? panelWidth : 0,
                height: "100%",
                transition: "width 220ms cubic-bezier(0.2, 0, 0, 1)",
                pointerEvents: open ? undefined : "none",
            }}
        >
            <Box
                sx={{
                    position: "absolute",
                    inset: "0 auto 0 0",
                    width: panelWidth,
                    overflow: "clip",
                }}
            >
                <Box
                    sx={{
                        height: "100%",
                        transform: open ? "translateX(0)" : "translateX(-100%)",
                        opacity: open ? 1 : 0,
                        transition:
                            "transform 220ms cubic-bezier(0.2, 0, 0, 1), opacity 160ms cubic-bezier(0.2, 0, 0, 1)",
                    }}
                >
                    <PanelContent {...props} mobile={false} />
                </Box>
            </Box>
        </Box>
    );
};

const PanelContent: React.FC<CollectionsPanelProps & { mobile: boolean }> = ({
    mobile,
    onClose,
    collections,
    selectedCollectionID,
    onSelectCollection,
    onCreateCollection,
    onShareCollection,
    onLeaveCollection,
    onRenameCollection,
    onDeleteCollection,
    filterCollectionIDs = [],
    onToggleFilter,
    onClearFilter,
    trashActive = false,
    onSelectTrash,
}) => {
    const titleID = useId();
    const [filterAnchorEl, setFilterAnchorEl] = useState<HTMLElement | null>(
        null,
    );
    const filterActive = filterCollectionIDs.length > 0;
    const currentUserID = savedLocalUser()?.id;
    const searchInputRef = useRef<HTMLInputElement>(null);
    const [query, setQuery] = useState("");
    const normalizedQuery = query.trim().toLowerCase();
    const matchesQuery = (label: string) =>
        label.toLowerCase().includes(normalizedQuery);

    const handleSelect = (collectionID: number) => {
        onSelectCollection(collectionID);
        if (mobile) onClose();
    };

    const isShortcut = (collection: LockerCollection) =>
        isImportantCollection(collection) ||
        isUncategorizedCollection(collection);
    const listed = collections.filter(
        (c) => !isShortcut(c) && matchesQuery(c.name),
    );
    const shortcuts = [
        ...collections
            .filter(isShortcut)
            .map((collection) => ({
                key: `collection-${collection.id}`,
                label: collection.name,
                active: collection.id == selectedCollectionID,
                onClick: () => handleSelect(collection.id),
            })),
        ...(onSelectTrash
            ? [
                  {
                      key: "trash",
                      label: t("trash"),
                      active: trashActive,
                      onClick: () => {
                          onSelectTrash();
                          if (mobile) onClose();
                      },
                  },
              ]
            : []),
    ].filter(({ label }) => matchesQuery(label));

    return (
        <Stack
            component="nav"
            aria-labelledby={titleID}
            sx={(theme) => ({
                "--panel-surface": "#FFFFFF",
                "--panel-hover":
                    "color-mix(in srgb, var(--mui-palette-text-base) 8%, var(--panel-surface))",
                "--panel-row-hover":
                    "color-mix(in srgb, var(--mui-palette-text-base) 4%, transparent)",
                height: "100%",
                minHeight: 0,
                px: mobile ? "12px" : "16px",
                pt: mobile ? "14px" : "13px",
                pb: mobile ? "14px" : 0,
                gap: "16px",
                borderLeft: mobile ? 0 : "2.5px solid",
                borderLeftColor: "rgba(0 0 0 / 0.06)",
                ...theme.applyStyles("dark", {
                    "--panel-surface": "#212121",
                    borderLeftColor: "rgba(255 255 255 / 0.06)",
                }),
            })}
        >
            <Stack
                direction="row"
                sx={{
                    alignItems: "center",
                    flexShrink: 0,
                    height: 38,
                    gap: 0.5,
                    "& .MuiIconButton-root": {
                        width: 38,
                        height: 38,
                        borderRadius: "12px",
                        color: "text.base",
                        bgcolor: "var(--panel-surface)",
                        "&:hover": { bgcolor: "var(--panel-hover)" },
                    },
                }}
            >
                <Typography
                    component="h2"
                    id={titleID}
                    sx={{
                        flex: 1,
                        minWidth: 0,
                        fontFamily: '"Outfit Variable", Outfit, sans-serif',
                        fontSize: mobile ? 20 : 24,
                        fontWeight: 600,
                        lineHeight: mobile ? "26px" : "32px",
                    }}
                >
                    {t("collections")}
                </Typography>
                {onToggleFilter && collections.length > 0 && (
                    <Tooltip title={t("seeAllCollections")}>
                        <IconButton
                            aria-label={t("seeAllCollections")}
                            aria-pressed={filterActive}
                            onClick={(event) =>
                                setFilterAnchorEl(event.currentTarget)
                            }
                            sx={
                                filterActive
                                    ? {
                                          "&&": {
                                              color: "#fff",
                                              bgcolor: "#1071ff",
                                          },
                                          "&&:hover": { bgcolor: "#0e5fd9" },
                                      }
                                    : undefined
                            }
                        >
                            <FilterListRoundedIcon sx={{ fontSize: 18 }} />
                        </IconButton>
                    </Tooltip>
                )}
                {onCreateCollection && (
                    <Tooltip title={t("createCollectionButton")}>
                        <IconButton
                            aria-label={t("createCollectionButton")}
                            onClick={onCreateCollection}
                        >
                            <HugeiconsIcon
                                icon={PlusSignIcon}
                                size={18}
                                strokeWidth={1.8}
                            />
                        </IconButton>
                    </Tooltip>
                )}
                {mobile && (
                    <IconButton aria-label={t("close")} onClick={onClose}>
                        <HugeiconsIcon
                            icon={Cancel01Icon}
                            size={18}
                            strokeWidth={1.8}
                        />
                    </IconButton>
                )}
            </Stack>
            <Stack
                direction="row"
                sx={{
                    alignItems: "center",
                    flexShrink: 0,
                    height: 52,
                    gap: "10px",
                    px: "16px",
                    borderRadius: "12px",
                    border: "1px solid",
                    borderColor: "stroke.faint",
                    "&:focus-within": {
                        outline: "1px solid",
                        outlineColor: "stroke.muted",
                        outlineOffset: -1,
                    },
                }}
            >
                <Box sx={{ display: "flex", color: "text.muted" }}>
                    <HugeiconsIcon
                        icon={Search01Icon}
                        size={18}
                        strokeWidth={1.8}
                    />
                </Box>
                <InputBase
                    inputRef={searchInputRef}
                    fullWidth
                    placeholder={t("searchCollections")}
                    inputProps={{ "aria-label": t("searchCollections") }}
                    value={query}
                    onChange={(event) => setQuery(event.target.value)}
                    onKeyDown={(event) => {
                        if (event.key == "Escape" && query) {
                            event.stopPropagation();
                            setQuery("");
                        }
                    }}
                    sx={{
                        fontSize: mobile ? 13 : 14,
                        fontWeight: 500,
                        color: "text.base",
                        "& input::placeholder": {
                            color: "text.muted",
                            opacity: 1,
                        },
                    }}
                />
                {query && (
                    <IconButton
                        size="small"
                        aria-label={t("clear_search")}
                        onClick={() => {
                            setQuery("");
                            searchInputRef.current?.focus();
                        }}
                        sx={{
                            "&&": {
                                width: 28,
                                height: 28,
                                bgcolor: "transparent",
                            },
                            color: "text.muted",
                        }}
                    >
                        <HugeiconsIcon icon={Cancel01Icon} size={16} />
                    </IconButton>
                )}
            </Stack>
            {onToggleFilter && (
                <CollectionFilterMenu
                    anchorEl={filterAnchorEl}
                    onClose={() => setFilterAnchorEl(null)}
                    collections={collections}
                    selectedCollectionIDs={filterCollectionIDs}
                    onToggleCollection={onToggleFilter}
                    onClearSelection={() => onClearFilter?.()}
                />
            )}
            <Stack
                sx={{
                    flex: 1,
                    minHeight: 0,
                    overflowY: "auto",
                    overscrollBehavior: "contain",
                    scrollbarWidth: "thin",
                    gap: "2px",
                    pb: 2,
                }}
            >
                {listed.length == 0 && shortcuts.length == 0 ? (
                    <Typography
                        role="status"
                        variant="small"
                        sx={{ color: "text.muted", textAlign: "center", py: 4 }}
                    >
                        {normalizedQuery
                            ? t("searchEmptyTitle")
                            : t("noCollections")}
                    </Typography>
                ) : (
                    listed.map((collection) => (
                        <CollectionRow
                            key={collection.id}
                            collection={collection}
                            active={collection.id == selectedCollectionID}
                            mobile={mobile}
                            onClick={() => handleSelect(collection.id)}
                            onShare={
                                onShareCollection &&
                                canOpenCollectionSharing(collection)
                                    ? () => onShareCollection(collection)
                                    : undefined
                            }
                            onLeave={
                                onLeaveCollection &&
                                canLeaveCollection(collection, currentUserID)
                                    ? () => onLeaveCollection(collection)
                                    : undefined
                            }
                            onRename={
                                onRenameCollection &&
                                canEditCollection(collection, currentUserID)
                                    ? () => onRenameCollection(collection)
                                    : undefined
                            }
                            onDelete={
                                onDeleteCollection &&
                                canEditCollection(collection, currentUserID)
                                    ? () => onDeleteCollection(collection.id)
                                    : undefined
                            }
                        />
                    ))
                )}
                {listed.length > 0 && shortcuts.length > 0 && (
                    <Divider
                        sx={{
                            flexShrink: 0,
                            my: "8px",
                            height: "2px",
                            border: 0,
                            bgcolor: "divider",
                            opacity: 0.5,
                        }}
                    />
                )}
                {shortcuts.map(({ key, label, active, onClick }) => (
                    <ButtonBase
                        key={key}
                        aria-current={active ? "true" : undefined}
                        onClick={onClick}
                        sx={(theme) => ({
                            display: "flex",
                            flexShrink: 0,
                            justifyContent: "flex-start",
                            width: "100%",
                            height: mobile ? 44 : 48,
                            px: "16px",
                            borderRadius: "12px",
                            color: "text.base",
                            textAlign: "left",
                            '&[aria-current="true"]': {
                                bgcolor: "var(--panel-surface)",
                            },
                            '&:hover:not([aria-current="true"])': {
                                bgcolor: "var(--panel-row-hover)",
                            },
                            "&.Mui-focusVisible": {
                                outline: "2px solid",
                                outlineColor: theme.vars.palette.stroke.base,
                                outlineOffset: -2,
                            },
                        })}
                    >
                        <Typography
                            noWrap
                            sx={{
                                flex: 1,
                                minWidth: 0,
                                fontFamily:
                                    '"Inter Variable", Inter, sans-serif',
                                fontSize: mobile ? 13 : 14,
                                fontWeight: 500,
                                lineHeight: "20px",
                            }}
                        >
                            {label}
                        </Typography>
                    </ButtonBase>
                ))}
            </Stack>
        </Stack>
    );
};

const CollectionRow: React.FC<{
    collection: LockerCollection;
    active: boolean;
    mobile: boolean;
    onClick: () => void;
    onShare?: () => void;
    onLeave?: () => void;
    onRename?: () => void;
    onDelete?: () => void;
}> = ({
    collection,
    active,
    mobile,
    onClick,
    onShare,
    onLeave,
    onRename,
    onDelete,
}) => {
    const hasMenu = !!(onShare || onLeave || onRename || onDelete);
    return (
        <Box
            sx={{
                position: "relative",
                flexShrink: 0,
                "& .collection-row-menu": { opacity: mobile || active ? 1 : 0 },
                "& .collection-row-count": {
                    opacity: hasMenu && (mobile || active) ? 0 : 1,
                },
                "&:hover .collection-row-menu, &:focus-within .collection-row-menu":
                    { opacity: 1 },
                ...(hasMenu && {
                    "&:hover .collection-row-count, &:focus-within .collection-row-count":
                        { opacity: 0 },
                }),
            }}
        >
            <ButtonBase
                aria-current={active ? "true" : undefined}
                onClick={onClick}
                sx={(theme) => ({
                    display: "flex",
                    justifyContent: "flex-start",
                    gap: "12px",
                    width: "100%",
                    height: mobile ? 44 : 48,
                    pl: "16px",
                    pr: "16px",
                    borderRadius: "12px",
                    color: "text.base",
                    textAlign: "left",
                    '&[aria-current="true"]': {
                        bgcolor: "var(--panel-surface)",
                    },
                    '&:hover:not([aria-current="true"])': {
                        bgcolor: "var(--panel-row-hover)",
                    },
                    "&.Mui-focusVisible": {
                        outline: "2px solid",
                        outlineColor: theme.vars.palette.stroke.base,
                        outlineOffset: -2,
                    },
                })}
            >
                <Box
                    aria-hidden
                    sx={{
                        width: 24,
                        height: 24,
                        flexShrink: 0,
                        display: "grid",
                        placeItems: "center",
                        borderRadius: "7px",
                        fontSize: 12,
                        fontWeight: 600,
                        lineHeight: 1,
                        textTransform: "uppercase",
                        bgcolor: "var(--panel-surface)",
                        color: isImportantCollection(collection)
                            ? "#1071ff"
                            : "text.base",
                    }}
                >
                    {isImportantCollection(collection) ? (
                        <HugeiconsIcon icon={StarIcon} size={14} />
                    ) : (
                        collectionInitial(collection.name)
                    )}
                </Box>
                <Typography
                    noWrap
                    sx={{
                        flex: 1,
                        minWidth: 0,
                        fontFamily: '"Inter Variable", Inter, sans-serif',
                        fontSize: mobile ? 13 : 14,
                        fontWeight: 500,
                        lineHeight: "20px",
                    }}
                >
                    {collection.name}
                </Typography>
                {collection.isShared && (
                    <Box
                        aria-hidden
                        sx={{
                            display: "flex",
                            color: "#969696",
                            flexShrink: 0,
                        }}
                    >
                        <HugeiconsIcon icon={Link01Icon} size={16} />
                    </Box>
                )}
                <Typography
                    className="collection-row-count"
                    sx={{
                        flexShrink: 0,
                        minWidth: 20,
                        textAlign: "right",
                        transition: "opacity 120ms",
                        fontSize: 12,
                        lineHeight: "16px",
                        color: "#969696",
                    }}
                >
                    {collection.items.length}
                </Typography>
            </ButtonBase>
            {hasMenu && (
                <Box
                    className="collection-row-menu"
                    sx={{
                        position: "absolute",
                        right: 8,
                        top: "50%",
                        transform: "translateY(-50%)",
                        display: "flex",
                        transition: "opacity 120ms",
                    }}
                >
                    <CollectionContextMenu
                        ariaID={`collection-panel-menu-${collection.id}`}
                        onShare={onShare}
                        onLeave={onLeave}
                        onRename={onRename}
                        onDelete={onDelete}
                    />
                </Box>
            )}
        </Box>
    );
};
