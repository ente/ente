import { typeDisplayName } from "@/components/create-item/item-form-fields-utils";
import { lockerItemIcon } from "@/components/items/locker-item-icons";
import { lockerColorSx } from "@/styles/tokens";
import type { LockerCollection, LockerItem, LockerItemType } from "@/types";
import { getItemTitle } from "@/types";
import {
    Cancel01Icon,
    Folder01Icon,
    Search01Icon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Box,
    ButtonBase,
    Dialog,
    IconButton,
    InputBase,
    Stack,
    Tab,
    Tabs,
    Typography,
} from "@mui/material";
import { t } from "i18next";
import React, { useEffect, useId, useMemo, useRef, useState } from "react";

type SearchResult =
    | { kind: "collection"; collection: LockerCollection }
    | { kind: "item"; item: LockerItem };

interface LockerSearchDialogProps {
    open: boolean;
    onClose: () => void;
    collections: LockerCollection[];
    onSelectItem: (item: LockerItem) => void;
    onSelectCollection: (collectionID: number) => void;
}

const maxResults = 50;

const itemTypeOrder: LockerItemType[] = [
    "file",
    "note",
    "accountCredential",
    "emergencyContact",
    "physicalRecord",
];

interface SearchGroup {
    key: string;
    label: string;
    results: { result: SearchResult; index: number }[];
}

export const LockerSearchDialog: React.FC<LockerSearchDialogProps> = ({
    open,
    onClose,
    collections,
    onSelectItem,
    onSelectCollection,
}) => {
    const inputRef = useRef<HTMLInputElement>(null);
    const listRef = useRef<HTMLDivElement>(null);
    const [query, setQuery] = useState("");
    const [highlighted, setHighlighted] = useState(0);
    const [category, setCategory] = useState("all");
    const tabsID = useId();

    useEffect(() => {
        if (open) {
            setQuery("");
            setHighlighted(0);
            setCategory("all");
        }
    }, [open]);

    const allItems = useMemo(() => {
        const byID = new Map<number, LockerItem>();
        for (const collection of collections) {
            for (const item of collection.items) {
                if (!byID.has(item.id)) byID.set(item.id, item);
            }
        }
        return [...byID.values()].sort(
            (a, b) =>
                (b.updatedAt ?? b.createdAt ?? 0) -
                (a.updatedAt ?? a.createdAt ?? 0),
        );
    }, [collections]);

    const collectionNamesByID = useMemo(
        () => new Map(collections.map((c) => [c.id, c.name])),
        [collections],
    );

    const results = useMemo<SearchResult[]>(() => {
        const q = query.trim().toLowerCase();
        if (!q) return [];
        const matchedCollections: SearchResult[] = collections
            .filter((c) => c.name.toLowerCase().includes(q))
            .map((collection) => ({ kind: "collection", collection }));
        const matchedItems: SearchResult[] = allItems
            .filter(
                (item) =>
                    getItemTitle(item).toLowerCase().includes(q) ||
                    Object.values(
                        item.data as unknown as Record<string, unknown>,
                    ).some(
                        (value) =>
                            typeof value == "string" &&
                            value.toLowerCase().includes(q),
                    ),
            )
            .map((item) => ({ kind: "item", item }));
        return [...matchedCollections, ...matchedItems].slice(0, maxResults);
    }, [allItems, collections, query]);

    const allGroups = useMemo(() => {
        const buckets = new Map<string, SearchResult[]>();
        for (const result of results) {
            const key =
                result.kind == "collection" ? "collections" : result.item.type;
            buckets.set(key, [...(buckets.get(key) ?? []), result]);
        }
        return [
            { key: "collections", label: t("collections") },
            ...itemTypeOrder.map((type) => ({
                key: type,
                label: typeDisplayName(type),
            })),
        ].flatMap(({ key, label }) => {
            const bucket = buckets.get(key);
            return bucket ? [{ key, label, results: bucket }] : [];
        });
    }, [results]);

    const activeCategory = allGroups.some((g) => g.key == category)
        ? category
        : "all";

    const groups = useMemo<SearchGroup[]>(() => {
        let index = 0;
        return allGroups
            .filter((g) => activeCategory == "all" || g.key == activeCategory)
            .map((g) => ({
                ...g,
                results: g.results.map((result) => ({
                    result,
                    index: index++,
                })),
            }));
    }, [allGroups, activeCategory]);

    const orderedResults = useMemo(
        () => groups.flatMap((group) => group.results.map((r) => r.result)),
        [groups],
    );

    useEffect(() => {
        setHighlighted(0);
    }, [query, activeCategory]);

    useEffect(() => {
        listRef.current
            ?.querySelector(`[data-index="${highlighted}"]`)
            ?.scrollIntoView({ block: "nearest" });
    }, [highlighted]);

    const choose = (result: SearchResult | undefined) => {
        if (!result) return;
        onClose();
        if (result.kind == "item") onSelectItem(result.item);
        else onSelectCollection(result.collection.id);
    };

    const handleKeyDown = (e: React.KeyboardEvent) => {
        if (e.key == "ArrowDown") {
            e.preventDefault();
            setHighlighted((i) => Math.min(i + 1, orderedResults.length - 1));
        } else if (e.key == "ArrowUp") {
            e.preventDefault();
            setHighlighted((i) => Math.max(i - 1, 0));
        } else if (e.key == "Enter") {
            e.preventDefault();
            choose(orderedResults[highlighted]);
        }
    };

    return (
        <Dialog
            open={open}
            onClose={onClose}
            fullWidth
            maxWidth={false}
            disableRestoreFocus
            sx={{
                "& .MuiBackdrop-root": { backgroundColor: "rgba(0,0,0,0.55)" },
                "& .MuiDialog-container": { alignItems: "flex-start" },
            }}
            slotProps={{
                paper: {
                    "aria-label": t("search"),
                    sx: (theme) => ({
                        width: "621px",
                        maxWidth: "calc(100% - 24px)",
                        m: "12px",
                        mt: { xs: "12px", sm: "12vh" },
                        maxHeight: { xs: "calc(100% - 24px)", sm: "70vh" },
                        p: "12px",
                        borderRadius: "20px",
                        backgroundImage: "none",
                        border: "1px solid",
                        borderColor: "stroke.faint",
                        boxShadow: "0 24px 60px rgba(0,0,0,.25)",
                        display: "flex",
                        flexDirection: "column",
                        ...lockerColorSx(theme, {
                            backgroundColor: "backgroundBase",
                        }),
                    }),
                },
            }}
        >
            <Stack
                direction="row"
                sx={(theme) => ({
                    flexShrink: 0,
                    height: 48,
                    pl: 1.5,
                    pr: 0.5,
                    gap: 1,
                    alignItems: "center",
                    borderRadius: "14px",
                    ...lockerColorSx(theme, { backgroundColor: "fillLight" }),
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
                    placeholder={t("searchHint")}
                    value={query}
                    onChange={(e) => setQuery(e.target.value)}
                    onKeyDown={handleKeyDown}
                    inputProps={{
                        "aria-label": t("search"),
                        "aria-autocomplete": "list",
                    }}
                    sx={{ fontSize: 15, fontWeight: 500 }}
                />
                {query && (
                    <IconButton
                        size="small"
                        aria-label={t("clear_search")}
                        onClick={() => {
                            setQuery("");
                            inputRef.current?.focus();
                        }}
                        sx={{ color: "text.muted" }}
                    >
                        <HugeiconsIcon icon={Cancel01Icon} size={16} />
                    </IconButton>
                )}
            </Stack>
            {query.trim() && allGroups.length > 0 && (
                <Tabs
                    value={activeCategory}
                    onChange={(_, value: string) => {
                        setCategory(value);
                        inputRef.current?.focus();
                    }}
                    variant="scrollable"
                    scrollButtons="auto"
                    aria-label={t("search_results")}
                    sx={{
                        flexShrink: 0,
                        minHeight: 36,
                        mt: 1,
                        px: 1.5,
                        borderBottom: "1px solid",
                        borderColor: "stroke.faint",
                        "& .MuiTabs-indicator": { bgcolor: "text.base" },
                        "& .MuiTab-root": {
                            minWidth: 0,
                            minHeight: 36,
                            p: 0,
                            mr: "24px",
                            fontSize: 14,
                            textTransform: "none",
                            color: "text.muted",
                        },
                        "& .MuiTab-root.Mui-selected": {
                            color: "text.base",
                            fontWeight: 600,
                        },
                    }}
                >
                    {[
                        { key: "all", label: t("all"), count: results.length },
                        ...allGroups.map((g) => ({
                            key: g.key,
                            label: g.label,
                            count: g.results.length,
                        })),
                    ].map(({ key, label, count }) => (
                        <Tab
                            key={key}
                            value={key}
                            id={`${tabsID}-${key}`}
                            aria-controls={`${tabsID}-results`}
                            label={
                                <Stack
                                    direction="row"
                                    sx={{ alignItems: "baseline", gap: 0.5 }}
                                >
                                    {label}
                                    <Typography
                                        component="span"
                                        variant="mini"
                                        sx={{ color: "text.muted" }}
                                    >
                                        {count}
                                    </Typography>
                                </Stack>
                            }
                        />
                    ))}
                </Tabs>
            )}
            <Box
                ref={listRef}
                id={`${tabsID}-results`}
                role="listbox"
                sx={{
                    flex: 1,
                    minHeight: 0,
                    maxHeight: "clamp(160px, calc(100dvh - 300px), 440px)",
                    overflowY: "auto",
                    overscrollBehavior: "contain",
                    scrollbarWidth: "thin",
                    mt: query.trim() ? 1.5 : 0,
                }}
            >
                {!query.trim() ? null : results.length == 0 ? (
                    <Stack sx={{ py: 5, alignItems: "center", gap: 0.5 }}>
                        <Typography sx={{ fontWeight: 600 }}>
                            {t("searchEmptyTitle")}
                        </Typography>
                        <Typography
                            variant="small"
                            sx={{ color: "text.muted" }}
                        >
                            {t("searchEverywhereEmpty")}
                        </Typography>
                    </Stack>
                ) : (
                    <Stack sx={{ gap: "16px", py: "4px" }}>
                        {groups.map((group) => (
                            <Stack
                                key={group.key}
                                role="group"
                                aria-label={group.label}
                                sx={{ gap: "4px" }}
                            >
                                {activeCategory == "all" && (
                                    <Typography
                                        sx={{
                                            px: 1.5,
                                            pb: "4px",
                                            fontSize: 13,
                                            fontWeight: 600,
                                            color: "text.muted",
                                        }}
                                    >
                                        {group.label}
                                    </Typography>
                                )}
                                {group.results.map(({ result, index }) => {
                                    const isItem = result.kind == "item";
                                    const title = isItem
                                        ? getItemTitle(result.item)
                                        : result.collection.name;
                                    const subtitle = isItem
                                        ? result.item.collectionIDs
                                              .flatMap(
                                                  (id) =>
                                                      collectionNamesByID.get(
                                                          id,
                                                      ) ?? [],
                                              )
                                              .join(" · ")
                                        : t("lockerItemsCount", {
                                              count: result.collection.items
                                                  .length,
                                          });
                                    return (
                                        <ButtonBase
                                            key={
                                                isItem
                                                    ? `i-${result.item.id}`
                                                    : `c-${result.collection.id}`
                                            }
                                            data-index={index}
                                            role="option"
                                            aria-selected={index == highlighted}
                                            onMouseMove={() =>
                                                setHighlighted(index)
                                            }
                                            onClick={() => choose(result)}
                                            sx={(theme) => ({
                                                width: "100%",
                                                justifyContent: "flex-start",
                                                textAlign: "left",
                                                gap: 1.5,
                                                px: 1.5,
                                                py: 1,
                                                borderRadius: "12px",
                                                ...(index == highlighted &&
                                                    lockerColorSx(theme, {
                                                        backgroundColor:
                                                            "fillLight",
                                                    })),
                                            })}
                                        >
                                            <Box
                                                sx={(theme) => ({
                                                    width: 36,
                                                    height: 36,
                                                    flexShrink: 0,
                                                    display: "grid",
                                                    placeItems: "center",
                                                    borderRadius: "10px",
                                                    ...lockerColorSx(theme, {
                                                        backgroundColor:
                                                            "fillDark",
                                                    }),
                                                })}
                                            >
                                                {isItem ? (
                                                    lockerItemIcon(
                                                        result.item.type,
                                                        {
                                                            fileName:
                                                                result.item
                                                                    .type ==
                                                                "file"
                                                                    ? title
                                                                    : undefined,
                                                            size: 18,
                                                        },
                                                    )
                                                ) : (
                                                    <HugeiconsIcon
                                                        icon={Folder01Icon}
                                                        size={18}
                                                        strokeWidth={1.8}
                                                    />
                                                )}
                                            </Box>
                                            <Box sx={{ minWidth: 0 }}>
                                                <Typography
                                                    noWrap
                                                    sx={{
                                                        fontSize: 14,
                                                        fontWeight: 600,
                                                    }}
                                                >
                                                    {title}
                                                </Typography>
                                                <Typography
                                                    noWrap
                                                    sx={{
                                                        fontSize: 12,
                                                        fontWeight: 500,
                                                        color: "text.muted",
                                                    }}
                                                >
                                                    {subtitle}
                                                </Typography>
                                            </Box>
                                        </ButtonBase>
                                    );
                                })}
                            </Stack>
                        ))}
                    </Stack>
                )}
            </Box>
        </Dialog>
    );
};
