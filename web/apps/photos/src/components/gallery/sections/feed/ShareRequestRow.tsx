import { ArrowRight01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Avatar,
    Box,
    ButtonBase,
    Checkbox,
    FormControlLabel,
    Stack,
    Typography,
} from "@mui/material";
import { useBaseContext } from "ente-base/context";
import log from "ente-base/log";
import { useResolvedContactAvatar } from "ente-contacts";
import { getAvatarColor } from "ente-gallery/utils/avatar-colors";
import {
    respondToCollectionShareRequest,
    type PendingCollectionShare,
} from "ente-new/photos/services/collection";
import { t } from "i18next";
import { Trans } from "react-i18next";
import { FeedActivityIcon } from "./FeedIcons";

export const ShareRequestRow = ({
    share,
    onResponded,
    onRemoteFilesPull,
}: {
    share: PendingCollectionShare;
    onResponded: () => void;
    onRemoteFilesPull: () => Promise<void>;
}) => {
    const { showMiniDialog } = useBaseContext();
    const { email, id } = share.invitedBy;
    const { primaryLabel, avatarURL, initial } = useResolvedContactAvatar({
        userID: id,
        email,
    });
    const name = primaryLabel || email;
    const album = share.albumName.trim() ? share.albumName : t("untitled");

    const review = () => {
        let autoAcceptFuture = false;
        const respond = async (decision: "accept" | "decline") => {
            await respondToCollectionShareRequest(
                share,
                decision,
                decision === "accept" && autoAcceptFuture,
            );
            onResponded();
            if (decision === "accept") {
                void onRemoteFilesPull().catch((e: unknown) => {
                    log.warn("Failed to sync the approved album", e);
                });
            }
        };

        showMiniDialog({
            title: t("approve_request_question"),
            message: (
                <Stack sx={{ gap: 2, overflowWrap: "anywhere" }}>
                    {t("share_request_message", { email, album })}
                    <FormControlLabel
                        sx={{
                            m: 0,
                            textAlign: "start",
                            color: "text.base",
                            '[aria-busy="true"] &': {
                                interactivity: "inert",
                                pointerEvents: "none",
                                color: "text.muted",
                            },
                        }}
                        control={
                            <Checkbox
                                size="small"
                                onChange={(_, checked) => {
                                    autoAcceptFuture = checked;
                                }}
                            />
                        }
                        label={t("accept_future_albums_from", { email })}
                    />
                </Stack>
            ),
            continue: { text: t("approve"), action: () => respond("accept") },
            secondary: {
                text: t("reject"),
                color: "secondary",
                action: () => respond("decline"),
            },
            cancel: false,
        });
    };

    return (
        <Box component="li" sx={{ listStyle: "none" }}>
            <ButtonBase
                onClick={review}
                aria-haspopup="dialog"
                sx={{
                    width: "100%",
                    alignItems: "flex-start",
                    gap: "10px",
                    textAlign: "start",
                    borderRadius: 1,
                    "&.Mui-focusVisible": {
                        outline: "2px solid",
                        outlineColor: "accent.main",
                        outlineOffset: 4,
                    },
                }}
            >
                <FeedActivityIcon type="shareRequest" />
                <Stack component="span" sx={{ flex: 1, minWidth: 0, gap: 0.5 }}>
                    <Avatar
                        component="span"
                        alt=""
                        src={avatarURL}
                        sx={{
                            width: 28,
                            height: 28,
                            my: "2px",
                            fontSize: 12,
                            bgcolor: getAvatarColor(name),
                            color: "#fff",
                            border: "1.167px solid",
                            borderColor: "background.default",
                        }}
                    >
                        {initial}
                    </Avatar>
                    <Typography
                        component="span"
                        noWrap
                        sx={{
                            fontSize: 14,
                            lineHeight: "18px",
                            fontWeight: 600,
                        }}
                    >
                        {name}
                    </Typography>
                    <Typography
                        component="span"
                        sx={{
                            fontSize: 12,
                            fontWeight: 500,
                            lineHeight: "18px",
                            color: "text.muted",
                            overflowWrap: "anywhere",
                        }}
                    >
                        <Trans
                            i18nKey="feed_share_request"
                            values={{ album: "<album/>" }}
                            components={{
                                strong: <strong />,
                                album: <>{album}</>,
                            }}
                        />
                    </Typography>
                </Stack>
                <Box
                    component="span"
                    sx={{
                        display: "flex",
                        p: "10px",
                        borderRadius: "12px",
                        bgcolor: "fill.faint",
                        color: "text.base",
                    }}
                >
                    <HugeiconsIcon
                        icon={ArrowRight01Icon}
                        size={18}
                        aria-hidden
                    />
                </Box>
            </ButtonBase>
        </Box>
    );
};
