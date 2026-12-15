import { printPhotobook } from "@/services/photobook";
import CloseIcon from "@mui/icons-material/Close";
import FavoriteRoundedIcon from "@mui/icons-material/FavoriteRounded";
import {
    Box,
    Dialog,
    IconButton,
    Link,
    Stack,
    Typography,
    keyframes,
    styled,
    useMediaQuery,
} from "@mui/material";
import { EnteLogo } from "ente-base/components/EnteLogo";
import { LoadingButton } from "ente-base/components/mui/LoadingButton";
import { useBaseContext } from "ente-base/context";
import type { Collection } from "ente-media/collection";
import type { EnteFile } from "ente-media/file";
import { ItemCard } from "ente-new/photos/components/Tiles";
import BookViewer, {
    type BookViewerHandle,
    type BookViewerProps,
} from "ente-photobook/BookViewer";
import { PhotobookLogo } from "ente-photobook/PhotobookLogo";
import { albumPhoto } from "ente-photobook/album";
import { PRINT_SAFE_MARGIN_PCT } from "ente-photobook/bookFormats";
import {
    createImportedBookPages,
    selectLayoutPhotos,
} from "ente-photobook/layouts";
import { uiColors } from "ente-photobook/viewerStyles";
import { t } from "i18next";
import { useMemo, useRef, useState } from "react";
import { PhotobookCaption } from "./PhotobookCaption";

const galleryBlur = keyframes({ from: { backdropFilter: "blur(0px)" } });
const previewFadeIn = keyframes({ from: { opacity: 0 }, to: { opacity: 1 } });

interface PhotobookDialogProps {
    collection: Collection;
    files: EnteFile[];
    appURL: string;
    onClose: () => void;
}

export default function PhotobookDialog({
    collection,
    files,
    appURL,
    onClose,
}: PhotobookDialogProps) {
    const { onGenericError } = useBaseContext();
    const viewer = useRef<BookViewerHandle>(null);
    const [opening, setOpening] = useState(false);

    const { descriptors, photos } = useMemo(() => {
        const photos = new Map<string, EnteFile>();
        const descriptors = files.flatMap((file) => {
            const photo = albumPhoto(file);
            if (!photo) return [];
            const id = String(file.id);
            photos.set(id, file);
            return [{ ...photo, id }];
        });
        return { descriptors: selectLayoutPhotos(descriptors), photos };
    }, [files]);
    const reduceMotion = useMediaQuery("(prefers-reduced-motion: reduce)");
    const [playingIntro, setPlayingIntro] = useState(
        descriptors.length > 1 && !reduceMotion,
    );
    const [showCaption, setShowCaption] = useState(descriptors.length > 0);
    const afterCaptionSx = {
        visibility: showCaption ? "hidden" : "visible",
        opacity: showCaption ? 0 : 1,
        transition: reduceMotion ? "none" : "opacity 360ms ease-out",
    } as const;
    const [sizes, setSizes] = useState(
        new Map<string, { width: number; height: number }>(),
    );
    const pages = useMemo(
        () =>
            createImportedBookPages(
                descriptors.map((photo) => ({
                    ...photo,
                    ...sizes.get(photo.id),
                })),
            ),
        [descriptors, sizes],
    );

    const renderPage: BookViewerProps["renderPage"] = (
        page,
        width,
        height,
        cover,
    ) => (
        <div style={{ position: "relative", width, height }}>
            {page.slots.map(({ photoId, x, y, width, height }) => {
                if (!photoId) return null;
                const file = photos.get(photoId)!;
                const metadata = file.pubMagicMetadata?.data;
                return (
                    <div
                        key={photoId}
                        style={{
                            position: "absolute",
                            left: `${x}%`,
                            top: `${y}%`,
                            width: `${width}%`,
                            height: `${height}%`,
                        }}
                        onLoadCapture={({ target }) => {
                            if (
                                (metadata?.w && metadata.h) ||
                                sizes.has(photoId) ||
                                !(target instanceof HTMLImageElement)
                            )
                                return;
                            const size = {
                                width: target.naturalWidth,
                                height: target.naturalHeight,
                            };
                            setSizes((prev) =>
                                new Map(prev).set(photoId, size),
                            );
                        }}
                    >
                        <ItemCard TileComponent={PhotoTile} coverFile={file} />
                    </div>
                );
            })}
            {cover === "back" && (
                <Box
                    sx={{
                        position: "absolute",
                        bottom: `${PRINT_SAFE_MARGIN_PCT}%`,
                        width: "100%",
                        display: "flex",
                        justifyContent: "center",
                        color: "black",
                    }}
                >
                    <EnteLogo height={height * 0.031} />
                </Box>
            )}
        </div>
    );

    const handlePrint = async () => {
        setOpening(true);
        try {
            await printPhotobook(collection, appURL);
            onClose();
        } catch (error) {
            setOpening(false);
            onGenericError(error);
        }
    };

    return (
        <Dialog
            open
            fullScreen
            hideBackdrop
            onClose={onClose}
            sx={{
                backdropFilter: "blur(12px)",
                "@media (prefers-reduced-motion: no-preference)": {
                    animation: `${galleryBlur} 180ms ease-out`,
                },
            }}
            slotProps={{
                transition: { appear: false },
                container: {
                    sx: (theme) => ({
                        p: { xs: 1, sm: 2 },
                        "--preview-frame": "#454545",
                        ...theme.applyStyles("dark", {
                            "--preview-frame": uiColors.surface,
                        }),
                        backgroundImage: `
                            linear-gradient(to bottom, ${theme.vars.palette.background.paper} 128px, transparent 336px),
                            linear-gradient(to top, ${theme.vars.palette.background.paper} calc(128px + env(safe-area-inset-bottom, 0px)), transparent 336px)
                        `,
                        "@media (prefers-reduced-motion: no-preference)": {
                            animation: `${previewFadeIn} 300ms cubic-bezier(.25, 0, .25, 1)`,
                        },
                    }),
                },
                paper: {
                    "aria-label": t("print_photobook"),
                    className: "dark",
                    sx: {
                        borderRadius: "20px",
                        bgcolor: "rgba(0, 0, 0, 0.88)",
                        backgroundImage: "none",
                        boxShadow: "0 0 0 100vmax var(--preview-frame)",
                        textAlign: "center",
                        px: 3,
                        pt: { xs: 5, sm: 7 },
                        pb: { xs: 3, sm: 5 },
                        "@media (max-height: 440px)": { py: 1.5 },
                    },
                },
            }}
            onKeyDown={(event) => {
                if (event.key === "ArrowLeft") viewer.current?.flipPrev();
                if (event.key === "ArrowRight") viewer.current?.flipNext();
            }}
        >
            <Box sx={afterCaptionSx}>
                <PhotobookLogo />
            </Box>
            <IconButton
                aria-label={t("close")}
                onClick={onClose}
                sx={{
                    position: "absolute",
                    top: { xs: 16, sm: 24 },
                    right: { xs: 16, sm: 24 },
                    p: { xs: 1, sm: 1.5 },
                    bgcolor: uiColors.control,
                    "&:hover": { bgcolor: uiColors.controlHover },
                }}
            >
                <CloseIcon />
            </IconButton>
            {pages.length ? (
                <>
                    <Box
                        sx={{
                            display: "flex",
                            flex: 1,
                            mt: { xs: 12, sm: 1 },
                            mb: 2,
                            minHeight: { xs: 140, sm: 120 },
                        }}
                    >
                        <BookViewer
                            ref={viewer}
                            pages={pages}
                            binding="Layflat"
                            compact
                            intro={{
                                playing: playingIntro,
                                onEnd: () => setPlayingIntro(false),
                            }}
                            frontCoverCaption={
                                showCaption && (
                                    <PhotobookCaption
                                        onDismiss={() => setShowCaption(false)}
                                    />
                                )
                            }
                            onSpreadChange={(index) => {
                                if (index > 0) setShowCaption(false);
                            }}
                            renderPage={renderPage}
                        />
                    </Box>
                    <Stack
                        sx={{ ...afterCaptionSx, gap: 2, alignItems: "center" }}
                    >
                        <LoadingButton
                            color="accent"
                            sx={{
                                minWidth: 252,
                                height: 64,
                                borderRadius: 99,
                                px: "34px",
                                gap: "12px",
                                font: '600 20px/1 "Outfit Variable", sans-serif',
                                "&, &.Mui-disabled": {
                                    background: "#fff",
                                    color: "#064c16",
                                },
                                transition:
                                    "background-color 200ms ease, transform 160ms ease",
                                "&:hover": {
                                    background: "#f6f4ee",
                                    transform: "translateY(-2px)",
                                    boxShadow:
                                        "0 10px 20px -10px rgba(0, 30, 8, 0.55)",
                                },
                                "&:active": { transform: "scale(0.97)" },
                            }}
                            loading={opening}
                            onClick={handlePrint}
                        >
                            {t("make_your_book")}
                            <FavoriteRoundedIcon
                                sx={{
                                    fontSize: 20,
                                    color: "color(display-p3 0.031373 0.760784 0.145098)",
                                }}
                            />
                        </LoadingButton>
                        <Link
                            href={new URL(appURL).origin}
                            target="_blank"
                            rel="noopener noreferrer"
                            underline="always"
                            sx={{
                                py: 1,
                                color: "text.muted",
                                font: '500 16px/1 "Outfit Variable", sans-serif',
                                textUnderlineOffset: "3px",
                                "&:hover": { color: "white" },
                            }}
                        >
                            {t("learn_more")}
                        </Link>
                    </Stack>
                </>
            ) : (
                <Typography sx={{ my: "auto" }}>
                    {t("no_photos_found_here")}
                </Typography>
            )}
        </Dialog>
    );
}

const PhotoTile = styled("div")({
    width: "100%",
    height: "100%",
    position: "relative",
    "& img": {
        width: "100%",
        height: "100%",
        objectFit: "cover",
        pointerEvents: "none",
    },
});
