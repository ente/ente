import type { ContextMenuPosition } from "@/components/FileContextMenu";
import { headerIconButtonSx } from "@/components/gallery/header-styles";
import { sortPeople, type PeopleSortBy } from "@/utils/people-sort";
import { UserBlock01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import CloseIcon from "@mui/icons-material/Close";
import ExpandLessIcon from "@mui/icons-material/ExpandLess";
import ExpandMoreIcon from "@mui/icons-material/ExpandMore";
import {
    Box,
    Button,
    IconButton,
    Skeleton,
    Stack,
    Tooltip,
    Typography,
    styled,
    useMediaQuery,
    useTheme,
} from "@mui/material";
import { useBaseContext } from "ente-base/context";
import { ItemCard } from "ente-new/photos/components/Tiles";
import { UnstyledButton } from "ente-new/photos/components/UnstyledButton";
import { thumbnailGridPadding } from "ente-new/photos/components/utils/thumbnail-grid-layout";
import { ignorePeople } from "ente-new/photos/services/ml";
import type { Person } from "ente-new/photos/services/ml/people";
import { t } from "i18next";
import React, {
    useCallback,
    useEffect,
    useMemo,
    useRef,
    useState,
} from "react";
import AutoSizer from "react-virtualized-auto-sizer";
import { VariableSizeList, type ListChildComponentProps } from "react-window";
import { PeopleEmptyState } from "../..";
import { usePhotosNavigation } from "../../navigation/PhotosNavigationContext";
import { PersonContextMenu } from "./PersonContextMenu";

export const PeopleOverview = ({
    people,
    allPeople,
    peopleSortBy,
    isFirstLoad,
}: {
    people: Person[];
    allPeople: Person[];
    peopleSortBy: PeopleSortBy;
    isFirstLoad: boolean;
}) => {
    const { selectPerson: onSelectPerson } = usePhotosNavigation();
    const mobile = useMediaQuery(useTheme().breakpoints.down("md"));
    const [showingAllPeople, setShowingAllPeople] = useState(false);
    const sortedPeople = useMemo(
        () => sortPeople(people, peopleSortBy),
        [people, peopleSortBy],
    );
    const extraPeople = useMemo(() => {
        const visiblePersonIDs = new Set(people.map(({ id }) => id));
        return sortPeople(
            allPeople.filter(
                (person) =>
                    !visiblePersonIDs.has(person.id) &&
                    !(person.type == "cgroup" && person.isHidden),
            ),
            peopleSortBy,
        );
    }, [allPeople, people, peopleSortBy]);
    const primaryPeople = people.length ? sortedPeople : extraPeople;
    const showMoreFacesButton = people.length > 0 && extraPeople.length > 0;
    const expandedPeople = useMemo(
        () => (showMoreFacesButton && showingAllPeople ? extraPeople : []),
        [showMoreFacesButton, showingAllPeople, extraPeople],
    );

    const orderedPeople = useMemo(
        () => [...primaryPeople, ...expandedPeople],
        [primaryPeople, expandedPeople],
    );
    const [selectedIDs, setSelectedIDs] = useState<Set<string>>(new Set());
    const [selectionAnchorID, setSelectionAnchorID] = useState<string>();
    const clearSelection = useCallback(() => {
        setSelectedIDs(new Set());
        setSelectionAnchorID(undefined);
    }, []);

    useEffect(() => {
        const ids = new Set(allPeople.map(({ id }) => id));
        setSelectedIDs((selected) =>
            [...selected].every((id) => ids.has(id))
                ? selected
                : new Set([...selected].filter((id) => ids.has(id))),
        );
    }, [allPeople]);

    useEffect(() => {
        if (!selectedIDs.size) return;
        const handleKeyDown = (e: KeyboardEvent) => {
            if (e.key == "Escape") clearSelection();
        };
        document.addEventListener("keydown", handleKeyDown);
        return () => document.removeEventListener("keydown", handleKeyDown);
    }, [selectedIDs.size, clearSelection]);

    const longPress = useRef<{
        timer?: ReturnType<typeof setTimeout>;
        x: number;
        y: number;
        fired: boolean;
        pointerType: string;
    }>({ x: 0, y: 0, fired: false, pointerType: "mouse" });
    const cancelLongPress = useCallback(() => {
        clearTimeout(longPress.current.timer);
        longPress.current.timer = undefined;
    }, []);
    const handlePersonPointerDown = useCallback(
        (person: Person, e: React.PointerEvent) => {
            cancelLongPress();
            longPress.current = {
                x: e.clientX,
                y: e.clientY,
                fired: false,
                pointerType: e.pointerType,
            };
            if (e.button != 0) return;
            longPress.current.timer = setTimeout(() => {
                longPress.current.fired = true;
                longPress.current.timer = undefined;
                setSelectedIDs((selected) => new Set(selected).add(person.id));
                setSelectionAnchorID(person.id);
                if ("vibrate" in navigator) navigator.vibrate(20);
            }, 500);
        },
        [cancelLongPress],
    );
    useEffect(() => cancelLongPress, [cancelLongPress]);
    const handlePersonPointerMove = useCallback(
        (e: React.PointerEvent) => {
            const { x, y, timer } = longPress.current;
            if (timer && Math.hypot(e.clientX - x, e.clientY - y) > 10)
                cancelLongPress();
        },
        [cancelLongPress],
    );

    const handlePersonClick = useCallback(
        (person: Person, e: React.MouseEvent) => {
            if (longPress.current.fired) {
                longPress.current.fired = false;
                return;
            }
            const anchorIndex = selectionAnchorID
                ? orderedPeople.findIndex(({ id }) => id == selectionAnchorID)
                : -1;
            if (e.shiftKey && anchorIndex != -1) {
                const index = orderedPeople.findIndex(
                    ({ id }) => id == person.id,
                );
                const [start, end] =
                    index < anchorIndex
                        ? [index, anchorIndex]
                        : [anchorIndex, index];
                setSelectedIDs(
                    (selected) =>
                        new Set([
                            ...selected,
                            ...orderedPeople
                                .slice(start, end + 1)
                                .map(({ id }) => id),
                        ]),
                );
                return;
            }
            if (e.metaKey || e.ctrlKey || e.shiftKey || selectedIDs.size) {
                setSelectedIDs((selected) => {
                    const next = new Set(selected);
                    if (next.has(person.id)) next.delete(person.id);
                    else next.add(person.id);
                    return next;
                });
                setSelectionAnchorID(person.id);
                return;
            }
            onSelectPerson(person.id);
        },
        [orderedPeople, selectionAnchorID, selectedIDs.size, onSelectPerson],
    );
    const selectedPeople = useMemo(
        () => orderedPeople.filter(({ id }) => selectedIDs.has(id)),
        [orderedPeople, selectedIDs],
    );

    const [contextMenu, setContextMenu] = useState<{
        open: boolean;
        personID: string;
        position: ContextMenuPosition;
    }>();
    const contextMenuPerson = contextMenu
        ? allPeople.find(({ id }) => id == contextMenu.personID)
        : undefined;
    const handlePersonContextMenu = useCallback(
        (person: Person, position: ContextMenuPosition) => {
            if (longPress.current.pointerType == "touch") return;
            cancelLongPress();
            setSelectedIDs((selected) =>
                selected.has(person.id) ? selected : new Set(),
            );
            setContextMenu({ open: true, personID: person.id, position });
        },
        [cancelLongPress],
    );

    const { showMiniDialog } = useBaseContext();
    const confirmIgnoreSelected = () => {
        const toIgnore = selectedPeople;
        const count = toIgnore.length;
        showMiniDialog({
            title: t("ignore_people_confirm", { count }),
            message: t("ignore_people_confirm_message"),
            continue: {
                text: t("ignore"),
                color: "primary",
                action: async () => {
                    await ignorePeople(toIgnore);
                    clearSelection();
                },
            },
        });
    };
    const handleCloseContextMenu = useCallback(
        () => setContextMenu((value) => value && { ...value, open: false }),
        [],
    );

    return (
        <Stack
            sx={{
                flex: 1,
                minHeight: 0,
                overflow: "hidden",
                px: `${thumbnailGridPadding}px`,
                gap: "24px",
                "--people-tile-size": { xs: "96px", md: "140px" },
                "--people-portrait-size": { xs: "80px", md: "120px" },
                "--people-column-gap": { xs: "12px", md: "22px" },
                "--people-row-height": { xs: "150px", md: "190px" },
            }}
        >
            <Stack
                direction="row"
                sx={{
                    alignItems: "center",
                    justifyContent: "space-between",
                    minHeight: 54,
                    flexShrink: 0,
                    gap: 2,
                }}
            >
                <Stack sx={{ gap: "2px" }}>
                    <Typography
                        component="h1"
                        sx={{
                            fontFamily: '"Outfit Variable", Outfit, sans-serif',
                            fontSize: 24,
                            fontWeight: 600,
                            lineHeight: "32px",
                        }}
                    >
                        {t("people")}
                    </Typography>
                    <Typography
                        role={isFirstLoad ? "status" : undefined}
                        sx={{
                            color: "text.muted",
                            fontSize: 14,
                            fontWeight: 500,
                            lineHeight: "18px",
                        }}
                    >
                        {isFirstLoad
                            ? t("initial_load_delay_warning")
                            : selectedIDs.size
                              ? t("selected_count", {
                                    selected: selectedIDs.size,
                                })
                              : t("people_count", {
                                    count: primaryPeople.length,
                                })}
                    </Typography>
                </Stack>
                {selectedIDs.size > 0 && (
                    <Stack
                        direction="row"
                        sx={{
                            gap: 1,
                            flexShrink: 0,
                            "& .MuiIconButton-root": headerIconButtonSx,
                        }}
                    >
                        <Tooltip
                            title={t("ignore_people_count", {
                                count: selectedIDs.size,
                            })}
                        >
                            <IconButton
                                aria-label={t("ignore_people_count", {
                                    count: selectedIDs.size,
                                })}
                                onClick={confirmIgnoreSelected}
                            >
                                <HugeiconsIcon icon={UserBlock01Icon} />
                            </IconButton>
                        </Tooltip>
                        <Tooltip title={t("deselect_all")}>
                            <IconButton
                                aria-label={t("deselect_all")}
                                onClick={clearSelection}
                            >
                                <CloseIcon />
                            </IconButton>
                        </Tooltip>
                    </Stack>
                )}
            </Stack>
            {isFirstLoad ? (
                <PeopleLoadingGrid />
            ) : primaryPeople.length ? (
                <Box sx={{ flex: 1, minHeight: 0 }}>
                    <AutoSizer>
                        {({ width, height }) => {
                            const tileWidth = mobile ? 96 : 140;
                            const gap = mobile ? 12 : 22;
                            const columns = Math.max(
                                1,
                                Math.floor(
                                    (width - 16 + gap) / (tileWidth + gap),
                                ),
                            );
                            const primaryRowCount = Math.ceil(
                                primaryPeople.length / columns,
                            );
                            const items: PeopleListItem[] = [];
                            const addPeopleRows = (people: Person[]) => {
                                for (
                                    let index = 0;
                                    index < people.length;
                                    index += columns
                                ) {
                                    items.push({
                                        type: "people",
                                        people: people.slice(
                                            index,
                                            index + columns,
                                        ),
                                    });
                                }
                            };
                            addPeopleRows(primaryPeople);
                            if (showMoreFacesButton) {
                                items.push({ type: "showMore" });
                                if (showingAllPeople) {
                                    items.push({
                                        type: "header",
                                        count: expandedPeople.length,
                                    });
                                    addPeopleRows(expandedPeople);
                                }
                            }
                            return (
                                <VariableSizeList
                                    key={`${columns}-${mobile}-${primaryRowCount}-${showMoreFacesButton}`}
                                    width={width}
                                    height={height}
                                    style={{ scrollbarGutter: "stable" }}
                                    itemCount={items.length}
                                    estimatedItemSize={mobile ? 150 : 190}
                                    itemSize={(index) =>
                                        items[index]?.type != "people"
                                            ? 88
                                            : mobile
                                              ? 150
                                              : 190
                                    }
                                    itemKey={(index) => {
                                        const item = items[index]!;
                                        return item.type != "people"
                                            ? item.type
                                            : item.people[0]!.id;
                                    }}
                                    overscanCount={1}
                                    itemData={{
                                        items,
                                        columns,
                                        selectedIDs,
                                        onPersonClick: handlePersonClick,
                                        onPersonPointerDown:
                                            handlePersonPointerDown,
                                        onPersonPointerMove:
                                            handlePersonPointerMove,
                                        onPersonPointerEnd: cancelLongPress,
                                        onPersonContextMenu:
                                            handlePersonContextMenu,
                                        showingAllPeople,
                                        onToggleShowingAllPeople: () =>
                                            setShowingAllPeople(
                                                (value) => !value,
                                            ),
                                    }}
                                >
                                    {PeopleRow}
                                </VariableSizeList>
                            );
                        }}
                    </AutoSizer>
                </Box>
            ) : (
                <PeopleEmptyState />
            )}
            <PersonContextMenu
                open={!!contextMenu?.open && !!contextMenuPerson}
                person={contextMenuPerson}
                anchorPosition={contextMenu?.position}
                onClose={handleCloseContextMenu}
                people={people}
                selectedPeople={selectedPeople}
                onClearSelection={clearSelection}
            />
        </Stack>
    );
};

const PeopleLoadingGrid = () => (
    <Box
        aria-hidden
        sx={{
            display: "grid",
            gridTemplateColumns:
                "repeat(auto-fill, minmax(var(--people-tile-size), 1fr))",
            gridAutoRows: "var(--people-row-height)",
            columnGap: "var(--people-column-gap)",
            justifyItems: "center",
            overflow: "hidden",
            "@media (prefers-reduced-motion: reduce)": {
                "& .MuiSkeleton-root": { animation: "none" },
            },
        }}
    >
        {Array.from({ length: 12 }, (_, index) => (
            <Stack key={index} sx={{ alignItems: "center", gap: 1 }}>
                <Skeleton
                    variant="circular"
                    width="var(--people-portrait-size)"
                    height="var(--people-portrait-size)"
                />
                <Skeleton variant="rounded" width={56} height={12} />
                <Skeleton variant="rounded" width={36} height={8} />
            </Stack>
        ))}
    </Box>
);

type PeopleListItem =
    | { type: "people"; people: Person[] }
    | { type: "showMore" }
    | { type: "header"; count: number };

const PeopleRow = ({
    data,
    index,
    style,
}: ListChildComponentProps<{
    items: PeopleListItem[];
    columns: number;
    selectedIDs: Set<string>;
    onPersonClick: (person: Person, e: React.MouseEvent) => void;
    onPersonPointerDown: (person: Person, e: React.PointerEvent) => void;
    onPersonPointerMove: (e: React.PointerEvent) => void;
    onPersonPointerEnd: () => void;
    onPersonContextMenu: (
        person: Person,
        position: ContextMenuPosition,
    ) => void;
    showingAllPeople: boolean;
    onToggleShowingAllPeople: () => void;
}>) => {
    const item = data.items[index]!;
    if (item.type == "header") {
        return (
            <Stack
                style={style}
                sx={{
                    justifyContent: "center",
                    borderTop: "1px solid",
                    borderColor: "stroke.faint",
                    gap: "2px",
                }}
            >
                <Typography
                    component="h2"
                    sx={{
                        fontFamily: '"Outfit Variable", Outfit, sans-serif',
                        fontSize: 20,
                        fontWeight: 600,
                        lineHeight: "26px",
                    }}
                >
                    {t("more_faces")}
                </Typography>
                <Typography
                    sx={{
                        color: "text.muted",
                        fontSize: 14,
                        lineHeight: "18px",
                    }}
                >
                    {t("people_count", { count: item.count })}
                </Typography>
            </Stack>
        );
    }
    if (item.type == "showMore") {
        return (
            <Box
                style={style}
                sx={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "center",
                    py: 2,
                    gap: 2,
                }}
            >
                <Button
                    variant="text"
                    onClick={data.onToggleShowingAllPeople}
                    aria-expanded={data.showingAllPeople}
                    startIcon={
                        data.showingAllPeople ? (
                            <ExpandLessIcon />
                        ) : (
                            <ExpandMoreIcon />
                        )
                    }
                    sx={{
                        flexShrink: 0,
                        color: "text.muted",
                        bgcolor: "transparent",
                        px: 1,
                        fontSize: 14,
                        fontWeight: 500,
                        "&:hover": {
                            color: "text.base",
                            bgcolor: "transparent",
                        },
                    }}
                >
                    {data.showingAllPeople
                        ? t("show_less_faces")
                        : t("show_more_faces")}
                </Button>
            </Box>
        );
    }
    return (
        <div
            style={{
                ...style,
                display: "grid",
                gridTemplateColumns: `repeat(${data.columns}, minmax(0, 1fr))`,
                columnGap: "var(--people-column-gap)",
                justifyItems: "center",
                alignItems: "start",
            }}
        >
            {item.people.map((person) => (
                <PersonButton
                    key={person.id}
                    aria-pressed={
                        data.selectedIDs.size
                            ? data.selectedIDs.has(person.id)
                            : undefined
                    }
                    className={
                        data.selectedIDs.has(person.id) ? "selected" : undefined
                    }
                    onClick={(e: React.MouseEvent) =>
                        data.onPersonClick(person, e)
                    }
                    onPointerDown={(e: React.PointerEvent) =>
                        data.onPersonPointerDown(person, e)
                    }
                    onPointerMove={data.onPersonPointerMove}
                    onPointerUp={data.onPersonPointerEnd}
                    onPointerLeave={data.onPersonPointerEnd}
                    onPointerCancel={data.onPersonPointerEnd}
                    onContextMenu={(e: React.MouseEvent) => {
                        e.preventDefault();
                        data.onPersonContextMenu(person, {
                            top: e.clientY,
                            left: e.clientX,
                        });
                    }}
                >
                    <Box sx={{ position: "relative" }}>
                        <ItemCard
                            TileComponent={Portrait}
                            coverFile={person.displayFaceFile}
                            coverFaceID={person.displayFaceID}
                        />
                        {data.selectedIDs.has(person.id) && (
                            <SelectedTick aria-hidden />
                        )}
                    </Box>
                    <Typography
                        component="span"
                        sx={{
                            fontSize: 14,
                            fontWeight: 500,
                            lineHeight: "20px",
                            width: "100%",
                            overflow: "hidden",
                            textOverflow: "ellipsis",
                            whiteSpace: "nowrap",
                        }}
                    >
                        {person.name || t("unnamed_person")}
                    </Typography>
                    <Typography
                        component="span"
                        sx={{
                            mt: "-6px",
                            fontSize: 12,
                            fontWeight: 500,
                            lineHeight: "16px",
                            color: "text.muted",
                        }}
                    >
                        {t("people_photo_count", {
                            count: person.fileIDs.length,
                        })}
                    </Typography>
                </PersonButton>
            ))}
        </div>
    );
};

const PersonButton = styled(UnstyledButton)({
    width: "var(--people-tile-size)",
    display: "flex",
    flexDirection: "column",
    alignItems: "center",
    gap: 8,
    color: "inherit",
    borderRadius: 12,
    userSelect: "none",
    WebkitUserSelect: "none",
    WebkitTouchCallout: "none",
    "&:hover": { opacity: 0.86 },
    "&.selected .MuiBox-root > div": {
        outline: "2px solid var(--mui-palette-accent-main)",
        outlineOffset: -2,
    },
});

const SelectedTick = styled("span")(({ theme }) => ({
    position: "absolute",
    left: "85.36%",
    top: "85.36%",
    transform: "translate(-50%, -50%)",
    width: 19,
    height: 19,
    borderRadius: "50%",
    backgroundColor: theme.vars.palette.accent.main,
    "&::after": {
        content: '""',
        position: "absolute",
        top: "50%",
        left: "50%",
        width: 5,
        height: 11,
        border: "solid #ddd",
        borderWidth: "0 2px 2px 0",
        transform: "translate(-50%, -60%) rotate(45deg)",
    },
}));

const Portrait = styled("div")({
    width: "var(--people-portrait-size)",
    height: "var(--people-portrait-size)",
    flexShrink: 0,
    borderRadius: "50%",
    overflow: "hidden",
    position: "relative",
    "& > img": { width: "100%", height: "100%", objectFit: "cover" },
});
