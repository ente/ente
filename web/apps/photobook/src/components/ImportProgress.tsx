import { usePhotoImport } from "@/hooks/usePhotoImport";
import { accentGreen, accentGreenHover } from "@/theme/buttons";
import { uiColors } from "@/theme/colors";
import {
    Album02Icon,
    BookOpen02Icon,
    Camera03Icon,
    StickerIcon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, LinearProgress, Typography } from "@mui/material";
import { PhotobookLogo } from "ente-photobook/PhotobookLogo";
import { useEffect, useState } from "react";
import styles from "./ImportProgress.module.css";
import PhotoChoiceDialog from "./PhotoChoiceDialog";
import { EDITOR_HEADER_HEIGHT, EDITOR_PANEL_INSET } from "./editorLayout";

export default function ImportProgress() {
    const {
        importing,
        fromPhotos,
        processingProgress,
        enteError,
        importError,
        skippedPhotoNames,
        enteStage,
        retryImport,
        dismissImport,
        chooseAnotherAlbum,
    } = usePhotoImport();
    const canRetry = enteError?.canRetry ?? true;
    const alternative = enteError?.fromPhotos
        ? { label: "Close", onClick: dismissImport }
        : { label: "Try a different album", onClick: chooseAnotherAlbum };
    const retryAt = enteError?.retryAt ?? 0;
    const [now, setNow] = useState(Date.now);
    useEffect(() => {
        if (!retryAt) return;
        const timeout = window.setTimeout(
            () => setNow(Date.now()),
            Math.max(0, retryAt - Date.now()),
        );
        return () => window.clearTimeout(timeout);
    }, [retryAt]);

    return (
        <Box
            sx={{
                minHeight: "100dvh",
                position: "relative",
                isolation: "isolate",
                display: "grid",
                gridTemplateRows: "1fr auto 1fr",
                px: EDITOR_PANEL_INSET,
                bgcolor: uiColors.background,
            }}
        >
            {importing && (
                <div className={styles.illustrations} aria-hidden="true">
                    <HugeiconsIcon
                        icon={Camera03Icon}
                        className={styles.camera}
                        color="#8da28d"
                        strokeWidth={0.8}
                    />
                    <HugeiconsIcon
                        icon={Album02Icon}
                        className={styles.album}
                        color="#a49a83"
                        strokeWidth={0.85}
                    />
                    <HugeiconsIcon
                        icon={StickerIcon}
                        className={styles.sticker}
                        color="#a8956c"
                        strokeWidth={0.95}
                    />
                    <HugeiconsIcon
                        icon={BookOpen02Icon}
                        className={styles.book}
                        color="#92a489"
                        strokeWidth={0.75}
                    />
                </div>
            )}
            <Box
                component="header"
                sx={{
                    alignSelf: "start",
                    mt: { xs: 3, sm: 4.5 },
                    minHeight: EDITOR_HEADER_HEIGHT,
                    display: "grid",
                    placeItems: "center",
                    color: "white",
                }}
            >
                <PhotobookLogo />
            </Box>
            <Box sx={{ display: "grid", placeItems: "center", px: 2 }}>
                <Box sx={{ width: "100%", maxWidth: 400, textAlign: "center" }}>
                    {importing ? (
                        <>
                            <Typography
                                component="h1"
                                sx={{
                                    fontFamily:
                                        "var(--font-outfit), sans-serif",
                                    fontSize: { xs: 22, sm: 28 },
                                    fontWeight: 500,
                                    letterSpacing: "-0.4px",
                                    mb: 3,
                                }}
                            >
                                {fromPhotos
                                    ? "Loading your photos"
                                    : "Importing your photos"}
                                <span className={styles.dots}>...</span>
                            </Typography>
                            <LinearProgress
                                variant="determinate"
                                value={processingProgress}
                                aria-label={
                                    fromPhotos
                                        ? "Photo loading progress"
                                        : "Import progress"
                                }
                                sx={{
                                    height: { xs: 8, sm: 10 },
                                    borderRadius: "999px",
                                    bgcolor: "#2B2B2B",
                                    "& .MuiLinearProgress-bar": {
                                        borderRadius: "inherit",
                                        background: `linear-gradient(90deg, ${accentGreenHover}, ${accentGreen})`,
                                        transition: "transform 400ms ease-out",
                                    },
                                }}
                            />
                            <Typography
                                sx={{
                                    color: uiColors.muted,
                                    fontFamily:
                                        "var(--font-outfit), sans-serif",
                                    fontSize: 14,
                                    fontVariantNumeric: "tabular-nums",
                                    mt: 1.5,
                                }}
                            >
                                {processingProgress}%
                            </Typography>
                        </>
                    ) : (
                        <PhotoChoiceDialog
                            open={enteStage !== "url"}
                            icon="warning"
                            title="Couldn't import your photos"
                            fileNames={skippedPhotoNames}
                            description={
                                enteError?.message ||
                                importError ||
                                "Please try again."
                            }
                            primary={
                                canRetry
                                    ? {
                                          label: "Try again",
                                          onClick: () => void retryImport(),
                                          disabled: now < retryAt,
                                      }
                                    : alternative
                            }
                            secondary={canRetry ? alternative : undefined}
                            onClose={dismissImport}
                        />
                    )}
                </Box>
            </Box>
        </Box>
    );
}
