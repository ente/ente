import { typeDisplayName } from "@/components/create-item/item-form-fields-utils";
import { lockerItemIcon } from "@/components/items/locker-item-icons";
import { lockerColorSx } from "@/styles/tokens";
import type { LockerCollection, LockerItem } from "@/types";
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
    Typography,
} from "@mui/material";
import { t } from "i18next";
import React, { useEffect, useMemo, useRef, useState } from "react";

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

    useEffect(() => {
        if (open) {
            setQuery("");
            setHighlighted(0);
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

    useEffect(() => {
        setHighlighted(0);
    }, [query]);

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
            setHighlighted((i) => Math.min(i + 1, results.length - 1));
        } else if (e.key == "ArrowUp") {
            e.preventDefault();
            setHighlighted((i) => Math.max(i - 1, 0));
        } else if (e.key == "Enter") {
            e.preventDefault();
            choose(results[highlighted]);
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
            <Box
                ref={listRef}
                role="listbox"
                sx={{
                    flex: 1,
                    minHeight: 0,
                    overflowY: "auto",
                    mt: query.trim() ? 1 : 0,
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
                    results.map((result, index) => {
                        const isItem = result.kind == "item";
                        const title = isItem
                            ? getItemTitle(result.item)
                            : result.collection.name;
                        const subtitle = isItem
                            ? [
                                  typeDisplayName(result.item.type),
                                  ...result.item.collectionIDs.flatMap(
                                      (id) => collectionNamesByID.get(id) ?? [],
                                  ),
                              ].join(" · ")
                            : t("lockerItemsCount", {
                                  count: result.collection.items.length,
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
                                onMouseMove={() => setHighlighted(index)}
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
                                            backgroundColor: "fillLight",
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
                                            backgroundColor: "fillDark",
                                        }),
                                    })}
                                >
                                    {isItem ? (
                                        lockerItemIcon(result.item.type, {
                                            fileName:
                                                result.item.type == "file"
                                                    ? title
                                                    : undefined,
                                            size: 18,
                                        })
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
                                        sx={{ fontSize: 14, fontWeight: 600 }}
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
                    })
                )}
            </Box>
        </Dialog>
    );
};
