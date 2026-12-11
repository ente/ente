import ExpandLessRoundedIcon from "@mui/icons-material/ExpandLessRounded";
import ExpandMoreRoundedIcon from "@mui/icons-material/ExpandMoreRounded";
import {
    Box,
    IconButton,
    List,
    ListItem,
    ListItemButton,
    Stack,
    Typography,
    styled,
} from "@mui/material";
import { ActivityIndicator } from "ente-base/components/mui/ActivityIndicator";
import log from "ente-base/log";
import type { EnteFile } from "ente-media/file";
import { fileLocation } from "ente-media/file-metadata";
import { ItemCard, PreviewItemTile } from "ente-new/photos/components/Tiles";
import { listPlaces, type Place } from "ente-new/photos/services/places";
import i18n, { t } from "i18next";
import { useEffect, useMemo, useRef, useState } from "react";
import { NavigationEmptyState } from "../../navigation/NavigationPrimitives";

export const PlacesList = ({
    files,
    searchQuery,
    selectedPlace,
    onSelectPlace,
}: {
    files: EnteFile[];
    searchQuery: string;
    selectedPlace?: Place;
    onSelectPlace: (place: Place | undefined) => void;
}) => {
    const listRef = useRef<HTMLUListElement>(null);
    const [result, setResult] = useState<{
        files: EnteFile[];
        countries?: Place[];
    }>();
    const [expanded, setExpanded] = useState(
        () => new Set(selectedPlace ? [selectedPlace.key.split("/")[0]] : []),
    );
    const locatedCount = useMemo(
        () => files.filter(fileLocation).length,
        [files],
    );

    useEffect(() => {
        let cancelled = false;
        void listPlaces(files, i18n.language)
            .then((countries) => {
                if (!cancelled) setResult({ files, countries });
            })
            .catch((error: unknown) => {
                log.error("Failed to list places", error);
                if (!cancelled) setResult({ files });
            });
        return () => {
            cancelled = true;
        };
    }, [files]);

    useEffect(() => {
        if (listRef.current) listRef.current.scrollTop = 0;
    }, [searchQuery]);

    const currentResult = result?.files === files ? result : undefined;
    const query = searchQuery.trim().toLowerCase();
    const rows = query
        ? currentResult?.countries
              ?.flatMap((country) => [country, ...country.places])
              .filter(({ name }) => name.toLowerCase().includes(query))
              .sort((a, b) => b.files.length - a.files.length)
        : currentResult?.countries?.flatMap((country) => [
              country,
              ...(expanded.has(country.key) ? country.places : []),
          ]);
    const count = (n: number) => (
        <Typography variant="mini" sx={{ color: "text.muted" }}>
            {n.toLocaleString(i18n.language)}
        </Typography>
    );

    return (
        <Stack sx={{ flex: 1, minHeight: 0, gap: "8px" }}>
            <ListItemButton
                selected={!selectedPlace}
                aria-current={!selectedPlace ? "true" : undefined}
                onClick={() => onSelectPlace(undefined)}
                sx={{
                    ...placeRowSx,
                    flexShrink: 0,
                    flexGrow: 0,
                    "&.Mui-selected": {
                        bgcolor: "var(--gallery-navigation-surface)",
                    },
                }}
            >
                <Box
                    component="img"
                    src="/images/places/your-map.png"
                    alt=""
                    sx={{
                        width: 36,
                        height: 36,
                        flexShrink: 0,
                        borderRadius: "12px",
                    }}
                />
                <Typography sx={placeNameSx}>{t("your_map")}</Typography>
                {count(locatedCount)}
            </ListItemButton>
            {!currentResult ? (
                <Stack role="status" aria-label={t("loading")} sx={{ p: 2 }}>
                    <ActivityIndicator />
                </Stack>
            ) : !rows ? (
                <Typography role="alert">{t("generic_error_retry")}</Typography>
            ) : rows.length ? (
                <List
                    ref={listRef}
                    disablePadding
                    aria-label={t("search_places")}
                    sx={{
                        flex: 1,
                        minHeight: 0,
                        overflow: "auto",
                        display: "flex",
                        flexDirection: "column",
                        gap: "8px",
                    }}
                >
                    {rows.map((place) => {
                        const selected = selectedPlace?.key === place.key;
                        const open = expanded.has(place.key);
                        return (
                            <ListItem
                                key={place.key}
                                disableGutters
                                title={
                                    place.country
                                        ? `${place.name}, ${place.country}`
                                        : place.name
                                }
                                disablePadding
                                sx={{ pl: !query && place.country ? 2 : 0 }}
                            >
                                <ListItemButton
                                    selected={selected}
                                    aria-current={selected ? "true" : undefined}
                                    onClick={() => onSelectPlace(place)}
                                    sx={placeRowSx}
                                >
                                    <Box aria-hidden sx={{ flexShrink: 0 }}>
                                        <ItemCard
                                            coverFile={place.files[0]}
                                            TileComponent={PlaceCover}
                                        />
                                    </Box>
                                    <Stack sx={{ flex: 1, minWidth: 0 }}>
                                        <Typography
                                            noWrap
                                            sx={{
                                                ...placeNameSx,
                                                fontWeight: place.country
                                                    ? 500
                                                    : 600,
                                            }}
                                        >
                                            {place.name}
                                        </Typography>
                                        {query && place.country && (
                                            <Typography
                                                noWrap
                                                variant="mini"
                                                sx={{ color: "text.muted" }}
                                            >
                                                {place.country}
                                            </Typography>
                                        )}
                                    </Stack>
                                    {count(place.files.length)}
                                </ListItemButton>
                                {!query && !!place.places.length && (
                                    <IconButton
                                        aria-label={place.name}
                                        aria-expanded={open}
                                        onClick={() =>
                                            setExpanded((keys) => {
                                                const next = new Set(keys);
                                                if (!next.delete(place.key))
                                                    next.add(place.key);
                                                return next;
                                            })
                                        }
                                    >
                                        {open ? (
                                            <ExpandLessRoundedIcon />
                                        ) : (
                                            <ExpandMoreRoundedIcon />
                                        )}
                                    </IconButton>
                                )}
                            </ListItem>
                        );
                    })}
                </List>
            ) : query ? (
                <NavigationEmptyState />
            ) : null}
        </Stack>
    );
};

const placeRowSx = {
    height: 48,
    minHeight: 48,
    px: "12px",
    py: 0,
    gap: "12px",
    alignItems: "center",
    borderRadius: "12px",
};

const placeNameSx = {
    flex: 1,
    minWidth: 0,
    fontFamily: '"Inter Variable", Inter, sans-serif',
    fontSize: 14,
    fontWeight: 500,
    lineHeight: "20px",
};

const PlaceCover = styled(PreviewItemTile)({
    width: 36,
    height: 36,
    borderRadius: "12px",
    cursor: "inherit",
});
