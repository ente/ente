import { ButtonBase, Divider, Stack, Typography } from "@mui/material";
import {
    peopleActionFocusSx,
    v2CancelButtonSx,
    v2SubmitButtonSx,
} from "ente-base/components/SingleInput.styles";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import type {
    LegacyContactRecord,
    LegacyRecoverySession,
} from "ente-contacts/legacy/types";
import { t } from "i18next";
import React from "react";
import { LegacyPageFrame } from "./LegacyPageFrame";

const recoveryButtonSx = { flex: "none", height: 48, borderRadius: "16px" };

interface LegacyTrustedAccountPageProps {
    contact: LegacyContactRecord;
    activeRecovery: LegacyRecoverySession | undefined;
    isSubmitting: boolean;
    waitLabel: string | undefined;
    onRootClose: () => void;
    onBack: () => void;
    onStartRecovery: () => void;
    onRecoverAccount: () => void;
    onCancelRecovery: () => void;
    onRemoveContact: () => void;
}

export const LegacyTrustedAccountPage: React.FC<
    LegacyTrustedAccountPageProps
> = ({
    contact,
    activeRecovery,
    isSubmitting,
    waitLabel,
    onBack,
    onRootClose,
    onStartRecovery,
    onRecoverAccount,
    onCancelRecovery,
    onRemoveContact,
}) => {
    const isReady = activeRecovery?.status === "READY";
    const description = !activeRecovery
        ? t("legacy_wait_before_recovery", {
              count: contact.recoveryNoticeInDays,
          })
        : isReady
          ? t("legacy_ready")
          : t("legacy_waiting", { duration: waitLabel });

    return (
        <LegacyPageFrame
            title={t("recover_account")}
            caption={contact.user.email}
            description={description}
            onBack={onBack}
            onRootClose={onRootClose}
        >
            <Stack sx={{ gap: 1.25 }}>
                {(!activeRecovery || isReady) && (
                    <ButtonBase
                        disabled={isSubmitting}
                        onClick={isReady ? onRecoverAccount : onStartRecovery}
                        sx={[
                            v2SubmitButtonSx,
                            peopleActionFocusSx,
                            recoveryButtonSx,
                        ]}
                    >
                        {isReady
                            ? t("recover_account")
                            : t("legacy_start_recovery")}
                    </ButtonBase>
                )}
                {activeRecovery && (
                    <ButtonBase
                        disabled={isSubmitting}
                        onClick={onCancelRecovery}
                        sx={[
                            v2CancelButtonSx,
                            peopleActionFocusSx,
                            recoveryButtonSx,
                        ]}
                    >
                        {t("legacy_cancel_recovery")}
                    </ButtonBase>
                )}
            </Stack>
            <Divider sx={{ mt: 1 }} />
            <Stack sx={{ alignItems: "flex-start", gap: 1 }}>
                <FocusVisibleButton
                    color="critical"
                    disabled={isSubmitting}
                    onClick={onRemoveContact}
                    sx={{ borderRadius: 2, minHeight: 44, px: 2 }}
                >
                    {t("legacy_remove_contact")}
                </FocusVisibleButton>
                <Typography variant="small" sx={{ color: "text.muted" }}>
                    {t("legacy_remove_self_hint")}
                </Typography>
            </Stack>
        </LegacyPageFrame>
    );
};
