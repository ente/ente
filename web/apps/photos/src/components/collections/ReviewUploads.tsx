import {
    pendingUploads,
    reviewPendingUploads,
} from "@/services/pending-uploads";
import {
    Cancel01Icon,
    RefreshIcon,
    Shield01Icon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Box,
    Dialog,
    IconButton,
    Stack,
    Tooltip,
    Typography,
    type Theme,
} from "@mui/material";
import { ensureLocalUser } from "ente-accounts/services/user";
import { ActivityIndicator } from "ente-base/components/mui/ActivityIndicator";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import {
    v2CancelButtonSx,
    v2SubmitButtonSx,
} from "ente-base/components/SingleInput.styles";
import type { ModalVisibilityProps } from "ente-base/components/utils/modal";
import { useBaseContext } from "ente-base/context";
import log from "ente-base/log";
import {
    uploadSheetMediaQuery,
    uploadSheetPaperSx,
    useIsUploadSheet,
} from "ente-gallery/components/upload-progress/bottom-sheet";
import type { Collection } from "ente-media/collection";
import type { EnteFile } from "ente-media/file";
import { SlideUpTransition } from "ente-new/photos/components/mui/SlideUpTransition";
import { t } from "i18next";
import React, { useCallback, useEffect, useId, useRef, useState } from "react";
import AutoSizer from "react-virtualized-auto-sizer";
import { PhotoSelectionGrid } from "./PhotoSelectionGrid";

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
    const isSheet = useIsUploadSheet();
    const titleID = useId();
    const [files, setFiles] = useState<EnteFile[] | undefined>(undefined);
    const [failed, setFailed] = useState(false);
    const [selected, setSelected] = useState<Set<number>>(new Set());

    const { id: collectionID, key: collectionKey } = collection;
    const latestLoad = useRef(0);

    const refresh = useCallback(async () => {
        const load = ++latestLoad.current;
        setFiles(undefined);
        setFailed(false);
        setSelected(new Set());
        try {
            const pending = await pendingUploads(collectionID, collectionKey);
            if (load == latestLoad.current) setFiles(pending);
        } catch (e) {
            log.error("Failed to load pending uploads", e);
            if (load == latestLoad.current) setFailed(true);
        }
    }, [collectionID, collectionKey]);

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
                    await reviewPendingUploads(collection.id, action, ids);
                    onReviewed();
                    await refresh();
                },
            },
        });
    };

    return (
        <Dialog
            {...{ open, onClose }}
            aria-labelledby={titleID}
            maxWidth={false}
            slots={isSheet ? { transition: SlideUpTransition } : undefined}
            slotProps={{ paper: { sx: [paperSx, uploadSheetPaperSx] } }}
        >
            <Stack sx={{ height: "100%", minHeight: 0 }}>
                <Stack direction="row" sx={headerSx}>
                    <Stack sx={{ minWidth: 0, gap: "2px" }}>
                        <Typography id={titleID} sx={titleSx}>
                            {t("review_uploads")}
                        </Typography>
                        <Typography noWrap sx={subtitleSx}>
                            {files
                                ? `${collection.name} \u00b7 ${t("photos_count", { count: files.length })}`
                                : collection.name}
                        </Typography>
                    </Stack>
                    <Stack
                        direction="row"
                        sx={{ gap: "12px", alignItems: "center" }}
                    >
                        <Tooltip title={t("refresh")}>
                            <IconButton
                                aria-label={t("refresh")}
                                onClick={() => void refresh()}
                                sx={headerButtonSx}
                            >
                                <HugeiconsIcon icon={RefreshIcon} size={16} />
                            </IconButton>
                        </Tooltip>
                        <IconButton
                            aria-label={t("close")}
                            onClick={onClose}
                            sx={headerButtonSx}
                        >
                            <HugeiconsIcon icon={Cancel01Icon} size={16} />
                        </IconButton>
                    </Stack>
                </Stack>
                <Stack sx={contentSx}>
                    {failed ? (
                        <CenteredMessage
                            message={t("generic_error")}
                            action={
                                <FocusVisibleButton
                                    color="secondary"
                                    onClick={() => void refresh()}
                                    sx={[v2CancelButtonSx, retryButtonSx]}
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
                        <AutoSizer>
                            {({ width, height }) => (
                                <PhotoSelectionGrid
                                    {...{ width, height }}
                                    photos={files}
                                    selectedFileIDs={selected}
                                    onSelect={toggle}
                                />
                            )}
                        </AutoSizer>
                    )}
                </Stack>
                {!!files?.length && (
                    <Stack direction="row" sx={footerSx}>
                        <FocusVisibleButton
                            color="secondary"
                            onClick={toggleAll}
                            sx={[v2CancelButtonSx, actionButtonSx]}
                        >
                            {allSelected ? t("deselect_all") : t("select_all")}
                        </FocusVisibleButton>
                        <Box sx={{ flex: 1 }} />
                        <FocusVisibleButton
                            color="critical"
                            disabled={!selected.size}
                            onClick={() => confirm("reject")}
                            sx={[v2SubmitButtonSx, actionButtonSx, rejectSx]}
                        >
                            {selected.size
                                ? `${t("reject")} (${selected.size})`
                                : t("reject")}
                        </FocusVisibleButton>
                        <FocusVisibleButton
                            color="accent"
                            disabled={!selected.size}
                            onClick={() => confirm("approve")}
                            sx={[v2SubmitButtonSx, actionButtonSx]}
                        >
                            {selected.size
                                ? `${t("approve")} (${selected.size})`
                                : t("approve")}
                        </FocusVisibleButton>
                    </Stack>
                )}
            </Stack>
        </Dialog>
    );
};

const paperSx = {
    width: "min(688px, calc(100svw - 32px))",
    maxWidth: "688px",
    height: "560px",
    maxHeight: "calc(100% - 32px)",
    boxSizing: "border-box",
    m: 2,
    borderRadius: "20px",
    backgroundColor: "background.paper",
    backgroundImage: "none",
    boxShadow: "0px 24px 64px rgba(0 0 0 / 0.28)",
};
const headerSx = {
    alignItems: "center",
    justifyContent: "space-between",
    gap: "12px",
    p: "20px 20px 16px 24px",
    borderBottom: "1px solid",
    borderColor: "stroke.fainter",
    flexShrink: 0,
};
const titleSx = { fontSize: 18, lineHeight: "24px", fontWeight: 600 };
const subtitleSx = {
    fontSize: 12,
    lineHeight: "16px",
    fontWeight: 500,
    color: "text.muted",
};
const headerButtonSx = {
    width: 24,
    height: 24,
    p: 0,
    flexShrink: 0,
    color: "text.muted",
};
const contentSx = { flex: 1, minHeight: 0, py: "18px" };
const footerSx = (theme: Theme) => ({
    gap: "12px",
    px: "24px",
    py: "14px",
    flexShrink: 0,
    alignItems: "center",
    borderTop: "1px solid",
    borderColor: "stroke.fainter",
    backgroundColor: "#f4f4f4",
    ...theme.applyStyles("dark", { backgroundColor: "#1b1b1b" }),
    [uploadSheetMediaQuery]: {
        px: "16px",
        pb: "calc(14px + env(safe-area-inset-bottom, 0px))",
    },
});
const actionButtonSx = {
    flex: "none",
    minHeight: 52,
    px: "24px",
    py: "14px",
    textTransform: "none",
    boxShadow: "none",
    "&:hover": { boxShadow: "none" },
    [uploadSheetMediaQuery]: { px: "16px" },
};
const rejectSx = {
    color: "#fff",
    backgroundColor: "critical.main",
    "&:hover": { backgroundColor: "critical.dark" },
    "&.Mui-disabled": {
        color: "#fff",
        backgroundColor: "critical.main",
        opacity: 0.7,
    },
};
const retryButtonSx = { flex: "none", px: "24px" };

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
        {title && <Typography sx={titleSx}>{title}</Typography>}
        {message && (
            <Typography sx={{ color: "text.muted" }}>{message}</Typography>
        )}
        {action}
    </Stack>
);
