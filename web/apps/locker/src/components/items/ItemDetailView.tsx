import {
    LockerMenuOption,
    LockerOverflowMenu,
} from "@/components/ui/LockerMenu";
import { downloadLockerFile } from "@/services/download";
import { lockerColorSx, lockerIslandSx } from "@/styles/tokens";
import type {
    AccountCredentialData,
    EmergencyContactData,
    GenericFileData,
    LockerItem,
    PersonalNoteData,
    PhysicalRecordData,
} from "@/types";
import { getItemTitle } from "@/types";
import {
    Call02Icon,
    Cancel01Icon,
    Clock01Icon,
    Copy01Icon,
    Delete02Icon,
    Download01Icon,
    File01Icon,
    Link01Icon,
    Location01Icon,
    Message01Icon,
    Note01Icon,
    PencilEdit02Icon,
    SquareLock02Icon,
    UserIcon,
    ViewIcon,
    ViewOffSlashIcon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import MoreVertIcon from "@mui/icons-material/MoreVert";
import {
    Box,
    Button,
    CircularProgress,
    Dialog,
    Divider,
    IconButton,
    Slide,
    Snackbar,
    Stack,
    Tooltip,
    Typography,
    useMediaQuery,
    type Theme,
} from "@mui/material";
import type { TransitionProps } from "@mui/material/transitions";
import { formattedDateTime } from "ente-base/i18n-date";
import log from "ente-base/log";
import { t } from "i18next";
import React, { useCallback, useState } from "react";
import { typeDisplayName } from "../create-item/item-form-fields-utils";

const SlideFromRight = React.forwardRef<
    unknown,
    TransitionProps & { children: React.ReactElement }
>((props, ref) => <Slide direction="left" ref={ref} {...props} />);

const textStyles = {
    display2: {
        fontFamily: '"Outfit Variable", sans-serif',
        fontSize: "24px",
        lineHeight: "32px",
        fontWeight: 600,
    },
    bodyBold: { fontSize: "14px", lineHeight: "20px", fontWeight: 600 },
    body: { fontSize: "14px", lineHeight: "20px", fontWeight: 500 },
    mini: { fontSize: "12px", lineHeight: "16px", fontWeight: 500 },
};

interface ItemDetailViewProps {
    item: LockerItem | null;
    collectionNames?: string[];
    onClose: () => void;
    onEdit?: (item: LockerItem) => void;
    onDelete?: (item: LockerItem) => void;
    onDeleteDisabledHint?: string;
    isTrashView?: boolean;
    onShareLink?: (item: LockerItem) => void;
}

export const ItemDetailView: React.FC<ItemDetailViewProps> = ({
    item,
    collectionNames,
    onClose,
    onEdit,
    onDelete,
    onDeleteDisabledHint,
    isTrashView,
    onShareLink,
}) => {
    const sideSheet = useMediaQuery((theme: Theme) =>
        theme.breakpoints.up("sm"),
    );
    const [copiedField, setCopiedField] = useState<string | null>(null);
    const [copyError, setCopyError] = useState(false);
    const [downloadError, setDownloadError] = useState(false);
    const [downloading, setDownloading] = useState(false);
    const [downloadProgress, setDownloadProgress] = useState<number | null>(
        null,
    );

    const copyToClipboard = useCallback((value: string, fieldName: string) => {
        void navigator.clipboard
            .writeText(value)
            .then(() => {
                setCopiedField(fieldName);
                setCopyError(false);
                setDownloadError(false);
            })
            .catch((error: unknown) => {
                log.error("Failed to copy Locker item field", error);
                setCopiedField(null);
                setCopyError(true);
            });
    }, []);

    const handleDownload = useCallback(async () => {
        if (!item || downloading) {
            return;
        }

        setDownloading(true);
        setDownloadProgress(null);
        try {
            await downloadLockerFile(
                item.id,
                getItemTitle(item),
                ({ loaded, total }) => {
                    if (total && total > 0) {
                        setDownloadProgress(
                            Math.min(100, Math.round((loaded / total) * 100)),
                        );
                    }
                },
            );
        } catch (error) {
            log.error(`Failed to download file ${item.id}`, error);
            setDownloadError(true);
        } finally {
            setDownloading(false);
            setDownloadProgress(null);
        }
    }, [downloading, item]);

    const actionCount = isTrashView
        ? 0
        : Number(!!onEdit) + Number(!!(onDelete || onDeleteDisabledHint));

    const title = item ? getItemTitle(item) : "";

    const titleRow = (item: LockerItem) => (
        <Stack
            direction="row"
            sx={{ flex: 1, minWidth: 0, alignItems: "center", gap: "8px" }}
        >
            <Stack sx={{ flex: 1, minWidth: 0, gap: "2px" }}>
                <Typography
                    component="h2"
                    sx={{
                        ...textStyles.display2,
                        fontSize: "20px",
                        lineHeight: "28px",
                        overflowWrap: "anywhere",
                    }}
                >
                    {title}
                </Typography>
                <Typography
                    sx={{
                        fontSize: 12,
                        lineHeight: "16px",
                        fontWeight: 500,
                        color: "text.muted",
                    }}
                >
                    {typeDisplayName(item.type)}
                </Typography>
            </Stack>
            {actionCount > 0 && (
                <LockerOverflowMenu
                    ariaID={`item-detail-menu-${item.id}`}
                    triggerButtonIcon={<MoreVertIcon sx={{ fontSize: 20 }} />}
                    triggerButtonSxProps={actionButtonSx}
                >
                    {onEdit && (
                        <LockerMenuOption
                            startIcon={
                                <HugeiconsIcon
                                    icon={PencilEdit02Icon}
                                    size={18}
                                    strokeWidth={1.8}
                                />
                            }
                            onClick={() => onEdit(item)}
                        >
                            {t("edit")}
                        </LockerMenuOption>
                    )}
                    {(onDelete || onDeleteDisabledHint) && (
                        <LockerMenuOption
                            startIcon={
                                <HugeiconsIcon
                                    icon={Delete02Icon}
                                    size={18}
                                    strokeWidth={1.8}
                                />
                            }
                            critical
                            disabled={!onDelete}
                            secondary={
                                onDelete ? undefined : onDeleteDisabledHint
                            }
                            onClick={() => onDelete?.(item)}
                        >
                            {t("delete")}
                        </LockerMenuOption>
                    )}
                </LockerOverflowMenu>
            )}
            <IconButton
                aria-label={t("close")}
                onClick={onClose}
                sx={actionButtonSx}
            >
                <HugeiconsIcon icon={Cancel01Icon} size={20} />
            </IconButton>
        </Stack>
    );

    const snackbar = (
        <Snackbar
            open={copyError || downloadError || copiedField !== null}
            message={
                copyError
                    ? t("copyFailed")
                    : downloadError
                      ? t("downloadFailed")
                      : t("copiedToClipboard", { fieldName: copiedField })
            }
            autoHideDuration={2000}
            onClose={() => {
                setCopiedField(null);
                setCopyError(false);
                setDownloadError(false);
            }}
        />
    );

    const detail = (item: LockerItem) => (
        <Stack
            sx={(theme) => ({
                flex: 1,
                minWidth: 0,
                minHeight: 0,
                overflowY: "auto",
                scrollbarWidth: "thin",
                borderRadius: "20px",
                px: { xs: "20px", sm: "28px" },
                ...lockerIslandSx(theme),
            })}
        >
            <Stack
                direction="row"
                sx={{
                    position: "sticky",
                    top: 0,
                    zIndex: 2,
                    flexShrink: 0,
                    alignItems: "center",
                    minHeight: { xs: 76, sm: 88 },
                    pt: { xs: "20px", sm: "28px" },
                    pb: { xs: "16px", sm: "20px" },
                    backgroundColor: "inherit",
                }}
            >
                {titleRow(item)}
            </Stack>
            <Stack sx={{ flex: 1, pb: { xs: "20px", sm: "28px" }, gap: 3 }}>
                <Stack sx={{ gap: "8px" }}>
                    {item.type === "note" && (
                        <NoteDetail
                            data={item.data as PersonalNoteData}
                            onCopy={copyToClipboard}
                        />
                    )}
                    {item.type === "accountCredential" && (
                        <CredentialDetail
                            data={item.data as AccountCredentialData}
                            onCopy={copyToClipboard}
                        />
                    )}
                    {item.type === "physicalRecord" && (
                        <PhysicalRecordDetail
                            data={item.data as PhysicalRecordData}
                            onCopy={copyToClipboard}
                        />
                    )}
                    {item.type === "emergencyContact" && (
                        <EmergencyContactDetail
                            data={item.data as EmergencyContactData}
                            onCopy={copyToClipboard}
                        />
                    )}
                    {item.type === "file" && (
                        <FileDetail
                            data={item.data as GenericFileData}
                            onCopy={copyToClipboard}
                        />
                    )}
                    {item.updatedAt && (
                        <InfoRow
                            icon={Clock01Icon}
                            title={formattedDateTime(item.updatedAt)}
                            caption={t("lastUpdated")}
                        />
                    )}
                </Stack>
                {!!collectionNames?.length && (
                    <DetailSection title={t("collections")}>
                        <Stack
                            direction="row"
                            sx={{ flexWrap: "wrap", gap: "10px" }}
                        >
                            {collectionNames.map((name, index) => (
                                <Typography
                                    key={`${name}-${index}`}
                                    sx={(theme) => ({
                                        fontSize: 14,
                                        lineHeight: "20px",
                                        fontWeight: 500,
                                        px: "16px",
                                        py: "10px",
                                        borderRadius: "12px",
                                        overflowWrap: "anywhere",
                                        ...lockerColorSx(theme, {
                                            backgroundColor: "fillLight",
                                        }),
                                    })}
                                >
                                    {name}
                                </Typography>
                            ))}
                        </Stack>
                    </DetailSection>
                )}
                <Box sx={{ flex: 1 }} />
                {(item.type === "file" || onShareLink) && (
                    <Stack sx={{ gap: 1 }}>
                        {item.type === "file" && (
                            <Button
                                variant="contained"
                                color="accent"
                                sx={{
                                    ...textStyles.bodyBold,
                                    minHeight: 52,
                                    borderRadius: "16px",
                                }}
                                endIcon={
                                    downloading && downloadProgress !== null ? (
                                        <CircularProgress
                                            variant="determinate"
                                            value={downloadProgress}
                                            size={16}
                                            thickness={6}
                                            color="inherit"
                                        />
                                    ) : undefined
                                }
                                startIcon={
                                    <HugeiconsIcon
                                        icon={Download01Icon}
                                        size={18}
                                        strokeWidth={1.5}
                                        color="currentColor"
                                    />
                                }
                                onClick={() => void handleDownload()}
                                disabled={downloading}
                                fullWidth
                            >
                                {downloading
                                    ? downloadProgress !== null
                                        ? `${t("downloading")} ${downloadProgress}%`
                                        : t("downloading")
                                    : t("download")}
                            </Button>
                        )}
                        {onShareLink && (
                            <Button
                                variant="contained"
                                color="secondary"
                                sx={(theme) => ({
                                    ...textStyles.bodyBold,
                                    minHeight: 52,
                                    borderRadius: "16px",
                                    ...lockerColorSx(theme, {
                                        backgroundColor: "primary",
                                        color: "specialWhite",
                                    }),
                                    "&:hover": lockerColorSx(theme, {
                                        backgroundColor: "primaryDark",
                                    }),
                                })}
                                startIcon={
                                    <HugeiconsIcon
                                        icon={Link01Icon}
                                        size={18}
                                        strokeWidth={1.5}
                                        color="currentColor"
                                    />
                                }
                                onClick={() => onShareLink(item)}
                                fullWidth
                            >
                                {t("shareLink")}
                            </Button>
                        )}
                    </Stack>
                )}
            </Stack>
        </Stack>
    );

    return (
        <Dialog
            fullScreen={!sideSheet}
            open={item !== null}
            onClose={onClose}
            slots={{ transition: sideSheet ? SlideFromRight : undefined }}
            sx={
                sideSheet
                    ? {
                          "& .MuiBackdrop-root": {
                              backgroundColor: "rgba(0 0 0 / 0.3)",
                          },
                          "& .MuiDialog-container": {
                              alignItems: "stretch",
                              justifyContent: "flex-end",
                          },
                      }
                    : undefined
            }
            slotProps={{
                paper: {
                    sx: (theme) => ({
                        backgroundImage: "none",
                        ...(sideSheet
                            ? {
                                  width: "min(calc(100% - 22px), 425px)",
                                  maxWidth: "none",
                                  maxHeight: "none",
                                  m: "11px",
                                  p: 0,
                                  borderRadius: "20px",
                                  overflow: "hidden",
                                  backgroundColor: "transparent",
                              }
                            : {
                                  p: 1,
                                  ...lockerColorSx(theme, {
                                      backgroundColor: "backgroundBase",
                                  }),
                              }),
                    }),
                },
            }}
        >
            {item && detail(item)}
            {snackbar}
        </Dialog>
    );
};

type DetailIcon = React.ComponentProps<typeof HugeiconsIcon>["icon"];

const InfoIcon: React.FC<{ icon: DetailIcon }> = ({ icon }) => (
    <Box
        sx={{
            width: 38,
            height: 38,
            flexShrink: 0,
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            color: "text.muted",
        }}
    >
        <HugeiconsIcon icon={icon} size={20} strokeWidth={1.8} />
    </Box>
);

const InfoRow: React.FC<{
    icon: DetailIcon;
    title: React.ReactNode;
    caption?: React.ReactNode;
    multiline?: boolean;
    titleSx?: object;
    trailing?: React.ReactNode;
}> = ({ icon, title, caption, multiline, titleSx, trailing }) => (
    <Stack
        direction="row"
        sx={{
            alignItems: multiline ? "flex-start" : "center",
            minHeight: 56,
            gap: "16px",
            py: "8px",
            minWidth: 0,
        }}
    >
        <InfoIcon icon={icon} />
        <Stack
            sx={{ flex: 1, minWidth: 0, gap: "4px", pt: multiline ? "9px" : 0 }}
        >
            <Typography
                sx={{
                    fontSize: 14,
                    lineHeight: "20px",
                    overflowWrap: "anywhere",
                    ...titleSx,
                }}
            >
                {title}
            </Typography>
            {caption && (
                <Typography
                    sx={{
                        fontSize: 12,
                        lineHeight: "16px",
                        color: "text.muted",
                    }}
                >
                    {caption}
                </Typography>
            )}
        </Stack>
        {trailing && (
            <Stack direction="row" sx={{ flexShrink: 0, color: "text.muted" }}>
                {trailing}
            </Stack>
        )}
    </Stack>
);

const DetailSection: React.FC<React.PropsWithChildren<{ title: string }>> = ({
    title,
    children,
}) => (
    <Stack component="section" sx={{ gap: "20px", minWidth: 0 }}>
        <Divider sx={{ borderColor: "stroke.faint" }} />
        <Typography
            component="h3"
            sx={{ fontSize: 18, lineHeight: "24px", fontWeight: 600 }}
        >
            {title}
        </Typography>
        {children}
    </Stack>
);

interface FieldRowProps {
    icon: DetailIcon;
    label: string;
    value?: string;
    onCopy: (value: string, field: string) => void;
    secret?: boolean;
    multiline?: boolean;
}

const FieldRow: React.FC<FieldRowProps> = ({
    icon,
    label,
    value,
    onCopy,
    secret,
    multiline,
}) => {
    const [revealed, setRevealed] = useState(false);

    if (!value) {
        return null;
    }

    const displayValue =
        secret && !revealed ? "•".repeat(Math.min(value.length, 16)) : value;

    return (
        <InfoRow
            icon={icon}
            title={displayValue}
            caption={label}
            multiline={multiline}
            titleSx={{
                letterSpacing: secret && !revealed ? "0.14em" : undefined,
                whiteSpace: multiline ? "pre-wrap" : secret ? "pre" : "nowrap",
                overflow: multiline ? "visible" : "hidden",
                textOverflow: multiline ? "unset" : "ellipsis",
            }}
            trailing={
                <>
                    {secret && (
                        <Tooltip
                            title={
                                revealed ? t("hidePassword") : t("showPassword")
                            }
                        >
                            <IconButton
                                aria-label={
                                    revealed
                                        ? t("hidePassword")
                                        : t("showPassword")
                                }
                                sx={[
                                    actionButtonSx,
                                    { "&&": { color: "inherit" } },
                                ]}
                                onClick={() => setRevealed((value) => !value)}
                            >
                                <HugeiconsIcon
                                    icon={
                                        revealed ? ViewOffSlashIcon : ViewIcon
                                    }
                                    size={18}
                                    strokeWidth={1.8}
                                />
                            </IconButton>
                        </Tooltip>
                    )}
                    <Tooltip title={t("copy")}>
                        <IconButton
                            aria-label={t("copy")}
                            sx={[
                                actionButtonSx,
                                { "&&": { color: "inherit" } },
                            ]}
                            onClick={() => onCopy(value, label)}
                        >
                            <HugeiconsIcon
                                icon={Copy01Icon}
                                size={18}
                                strokeWidth={1.8}
                            />
                        </IconButton>
                    </Tooltip>
                </>
            }
        />
    );
};

const NoteDetail: React.FC<{
    data: PersonalNoteData;
    onCopy: (value: string, field: string) => void;
}> = ({ data, onCopy }) => (
    <FieldRow
        icon={Note01Icon}
        label={t("noteContent")}
        value={data.content}
        onCopy={onCopy}
        multiline
    />
);

const CredentialDetail: React.FC<{
    data: AccountCredentialData;
    onCopy: (value: string, field: string) => void;
}> = ({ data, onCopy }) => (
    <>
        <FieldRow
            icon={UserIcon}
            label={t("username")}
            value={data.username}
            onCopy={onCopy}
        />
        <FieldRow
            icon={SquareLock02Icon}
            label={t("password")}
            value={data.password}
            onCopy={onCopy}
            secret
        />
        {data.notes && (
            <FieldRow
                icon={Note01Icon}
                label={t("credentialNotes")}
                value={data.notes}
                onCopy={onCopy}
                multiline
            />
        )}
    </>
);

const PhysicalRecordDetail: React.FC<{
    data: PhysicalRecordData;
    onCopy: (value: string, field: string) => void;
}> = ({ data, onCopy }) => (
    <>
        <FieldRow
            icon={Location01Icon}
            label={t("recordLocation")}
            value={data.location}
            onCopy={onCopy}
        />
        {data.notes && (
            <FieldRow
                icon={Note01Icon}
                label={t("recordNotes")}
                value={data.notes}
                onCopy={onCopy}
                multiline
            />
        )}
    </>
);

const EmergencyContactDetail: React.FC<{
    data: EmergencyContactData;
    onCopy: (value: string, field: string) => void;
}> = ({ data, onCopy }) => (
    <>
        <FieldRow
            icon={Call02Icon}
            label={t("contactDetails")}
            value={data.contactDetails}
            onCopy={onCopy}
        />
        {data.notes && (
            <FieldRow
                icon={Message01Icon}
                label={t("contactNotes")}
                value={data.notes}
                onCopy={onCopy}
                multiline
            />
        )}
    </>
);

const actionButtonSx = (theme: Theme) => ({
    "&&": {
        width: 38,
        height: 38,
        p: 0,
        flexShrink: 0,
        color: "text.base",
        borderRadius: "12px",
        backgroundColor: "transparent",
        "&:hover": {
            backgroundColor: `color-mix(in srgb, ${theme.vars.palette.text.base} 8%, transparent)`,
        },
    },
});

const formattedBytes = (bytes: number) => {
    const units = ["B", "KB", "MB", "GB", "TB"];
    const index = Math.min(
        Math.floor(Math.log(Math.max(bytes, 1)) / Math.log(1024)),
        units.length - 1,
    );
    return `${Number((bytes / 1024 ** index).toFixed(1))} ${units[index]}`;
};

const FileDetail: React.FC<{
    data: GenericFileData;
    onCopy: (value: string, field: string) => void;
}> = ({ data, onCopy }) => {
    const suffix = /\.([a-z0-9]{1,5})$/i.exec(data.name)?.[1];
    const extension =
        suffix && /[a-z]/i.test(suffix) ? suffix.toUpperCase() : undefined;
    const meta = [
        extension,
        data.fileSize === undefined ? undefined : formattedBytes(data.fileSize),
    ]
        .filter(Boolean)
        .join(" · ");
    return (
        <FieldRow
            icon={File01Icon}
            label={meta || t("fileTitle")}
            value={data.name}
            onCopy={onCopy}
        />
    );
};
