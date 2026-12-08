import { Shield01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import CheckCircleIcon from "@mui/icons-material/CheckCircle";
import RefreshIcon from "@mui/icons-material/Refresh";
import {
    Box,
    ButtonBase,
    Dialog,
    DialogActions,
    DialogContent,
    IconButton,
    Stack,
    Tooltip,
    Typography,
} from "@mui/material";
import { ensureLocalUser } from "ente-accounts/services/user";
import { ActivityIndicator } from "ente-base/components/mui/ActivityIndicator";
import { DialogCloseIconButton } from "ente-base/components/mui/DialogCloseIconButton";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import type { ModalVisibilityProps } from "ente-base/components/utils/modal";
import { useBaseContext } from "ente-base/context";
import log from "ente-base/log";
import { downloadManager } from "ente-gallery/services/download";
import type { Collection } from "ente-media/collection";
import type { EnteFile } from "ente-media/file";
import {
    pendingCollectionFiles,
    reviewPendingCollectionFiles,
} from "ente-new/photos/services/collection";
import { t } from "i18next";
import React, { useCallback, useEffect, useState } from "react";

interface ReviewUploadsQuickOptionProps {
    onClick: () => void;
}

export const ReviewUploadsQuickOption: React.FC<
    ReviewUploadsQuickOptionProps
> = ({ onClick }) => (
    <Tooltip title={t("review_uploads")}>
        <IconButton aria-label={t("review_uploads")} onClick={onClick}>
            <HugeiconsIcon icon={Shield01Icon} size={22} strokeWidth={1.8} />
        </IconButton>
    </Tooltip>
);

type ReviewUploadsProps = ModalVisibilityProps & {
    collection: Collection;
    onReviewed: () => void;
};

export const ReviewUploads: React.FC<ReviewUploadsProps> = ({
    open,
    onClose,
    collection,
    onReviewed,
}) => {
    const { showMiniDialog } = useBaseContext();
    const [files, setFiles] = useState<EnteFile[] | undefined>(undefined);
    const [failed, setFailed] = useState(false);
    const [selected, setSelected] = useState<Set<number>>(new Set());

    const refresh = useCallback(async () => {
        setFiles(undefined);
        setFailed(false);
        setSelected(new Set());
        try {
            setFiles(await pendingCollectionFiles(collection));
        } catch (e) {
            log.error("Failed to load pending uploads", e);
            setFailed(true);
        }
    }, [collection]);

    useEffect(() => {
        if (open) void refresh();
    }, [open, refresh]);

    const toggle = (id: number) =>
        setSelected((prev) => {
            const next = new Set(prev);
            if (!next.delete(id)) next.add(id);
            return next;
        });

    const allSelected = !!files?.length && selected.size == files.length;

    const toggleAll = () =>
        setSelected(
            allSelected ? new Set() : new Set(files?.map((f) => f.id) ?? []),
        );

    const confirm = (action: "approve" | "reject") => {
        const ids = [...selected];
        const count = ids.length;
        const isOwner = collection.owner.id == ensureLocalUser().id;
        showMiniDialog({
            title:
                action == "approve"
                    ? t("approve_photos_title", { count })
                    : t("reject_photos_title", { count }),
            message:
                action == "approve"
                    ? t("approve_photos_message", {
                          count,
                          albumName: collection.name,
                      })
                    : isOwner
                      ? t("reject_photos_message_owner")
                      : t("reject_photos_message_admin"),
            continue: {
                text: action == "approve" ? t("approve") : t("reject"),
                color: action == "approve" ? "accent" : "critical",
                action: async () => {
                    await reviewPendingCollectionFiles(
                        collection.id,
                        action,
                        ids,
                    );
                    onReviewed();
                    await refresh();
                },
            },
        });
    };

    return (
        <Dialog
            {...{ open, onClose }}
            fullWidth
            maxWidth="md"
            slotProps={{ paper: { sx: { height: "min(720px, 90vh)" } } }}
        >
            <Stack
                direction="row"
                sx={{
                    p: "16px 16px 8px 24px",
                    gap: 1,
                    alignItems: "center",
                    justifyContent: "space-between",
                }}
            >
                <Stack sx={{ minWidth: 0 }}>
                    <Typography variant="h3">{t("review_uploads")}</Typography>
                    <Typography
                        variant="small"
                        noWrap
                        sx={{ color: "text.muted" }}
                    >
                        {files
                            ? `${collection.name} \u00b7 ${t("photos_count", { count: files.length })}`
                            : collection.name}
                    </Typography>
                </Stack>
                <Stack direction="row" sx={{ gap: 1 }}>
                    <Tooltip title={t("refresh")}>
                        <IconButton
                            aria-label={t("refresh")}
                            color="secondary"
                            onClick={() => void refresh()}
                        >
                            <RefreshIcon />
                        </IconButton>
                    </Tooltip>
                    <DialogCloseIconButton {...{ onClose }} />
                </Stack>
            </Stack>
            <DialogContent sx={{ display: "flex", flexDirection: "column" }}>
                {failed ? (
                    <CenteredMessage
                        message={t("generic_error")}
                        action={
                            <FocusVisibleButton
                                color="secondary"
                                onClick={() => void refresh()}
                            >
                                {t("retry")}
                            </FocusVisibleButton>
                        }
                    />
                ) : !files ? (
                    <CenteredMessage action={<ActivityIndicator />} />
                ) : !files.length ? (
                    <CenteredMessage
                        title={t("no_photos_to_review")}
                        message={t("new_uploads_appear_here")}
                    />
                ) : (
                    <Box
                        sx={{
                            display: "grid",
                            gridTemplateColumns:
                                "repeat(auto-fill, minmax(140px, 1fr))",
                            gap: "4px",
                        }}
                    >
                        {files.map((file) => (
                            <PendingTile
                                key={file.id}
                                file={file}
                                selected={selected.has(file.id)}
                                onClick={() => toggle(file.id)}
                            />
                        ))}
                    </Box>
                )}
            </DialogContent>
            {!!files?.length && (
                <DialogActions
                    sx={{ justifyContent: "space-between", gap: 1, p: 2 }}
                >
                    <FocusVisibleButton color="secondary" onClick={toggleAll}>
                        {allSelected ? t("deselect_all") : t("select_all")}
                    </FocusVisibleButton>
                    <Stack direction="row" sx={{ gap: 1 }}>
                        <FocusVisibleButton
                            color="critical"
                            disabled={!selected.size}
                            onClick={() => confirm("reject")}
                        >
                            {selected.size
                                ? `${t("reject")} (${selected.size})`
                                : t("reject")}
                        </FocusVisibleButton>
                        <FocusVisibleButton
                            color="accent"
                            disabled={!selected.size}
                            onClick={() => confirm("approve")}
                        >
                            {selected.size
                                ? `${t("approve")} (${selected.size})`
                                : t("approve")}
                        </FocusVisibleButton>
                    </Stack>
                </DialogActions>
            )}
        </Dialog>
    );
};

interface CenteredMessageProps {
    title?: string;
    message?: string;
    action?: React.ReactNode;
}

const CenteredMessage: React.FC<CenteredMessageProps> = ({
    title,
    message,
    action,
}) => (
    <Stack
        sx={{
            flex: 1,
            gap: 1,
            alignItems: "center",
            justifyContent: "center",
            textAlign: "center",
        }}
    >
        {title && <Typography variant="h5">{title}</Typography>}
        {message && (
            <Typography sx={{ color: "text.muted" }}>{message}</Typography>
        )}
        {action}
    </Stack>
);

interface PendingTileProps {
    file: EnteFile;
    selected: boolean;
    onClick: () => void;
}

const PendingTile: React.FC<PendingTileProps> = ({
    file,
    selected,
    onClick,
}) => {
    const [url, setURL] = useState<string | undefined>(undefined);

    useEffect(() => {
        let didCancel = false;
        void downloadManager
            .renderableThumbnailURL(file)
            .then((u) => !didCancel && setURL(u))
            .catch((e: unknown) =>
                log.warn(`Failed to load thumbnail for file ${file.id}`, e),
            );
        return () => {
            didCancel = true;
        };
    }, [file]);

    return (
        <ButtonBase
            aria-label={file.metadata.title}
            aria-pressed={selected}
            onClick={onClick}
            sx={{
                position: "relative",
                aspectRatio: "1",
                borderRadius: "4px",
                overflow: "hidden",
                bgcolor: "fill.faint",
            }}
        >
            {url && (
                <Box
                    component="img"
                    src={url}
                    alt=""
                    sx={{
                        width: "100%",
                        height: "100%",
                        objectFit: "cover",
                        opacity: selected ? 0.6 : 1,
                    }}
                />
            )}
            {selected && (
                <CheckCircleIcon
                    sx={{
                        position: "absolute",
                        top: 6,
                        left: 6,
                        color: "accent.main",
                        bgcolor: "white",
                        borderRadius: "50%",
                    }}
                />
            )}
        </ButtonBase>
    );
};
