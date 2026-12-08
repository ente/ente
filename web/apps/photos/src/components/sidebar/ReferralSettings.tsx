import {
    changeReferralCode,
    claimReferralCode,
    getReferralDetails,
    getReferralView,
    type ReferralDetails,
    type ReferralView,
} from "@/services/storage-bonus";
import CheckCircleOutlinedIcon from "@mui/icons-material/CheckCircleOutlined";
import ChevronRightIcon from "@mui/icons-material/ChevronRight";
import EditIcon from "@mui/icons-material/Edit";
import { Box, Button, IconButton, Stack, Typography } from "@mui/material";
import {
    RowButton,
    RowButtonDivider,
    RowButtonGroup,
} from "ente-base/components/RowButton";
import { SingleInputDialog } from "ente-base/components/SingleInputDialog";
import type { SingleInputFormProps } from "ente-base/components/SingleInputForm";
import { ActivityIndicator } from "ente-base/components/mui/ActivityIndicator";
import {
    TitledNestedSidebarDrawer,
    type NestedSidebarDrawerVisibilityProps,
} from "ente-base/components/mui/SidebarDrawer";
import { useModalVisibility } from "ente-base/components/utils/modal";
import { useBaseContext } from "ente-base/context";
import log from "ente-base/log";
import { bytesInGB } from "ente-gallery/utils/units";
import { useUserDetailsSnapshot } from "ente-new/photos/components/utils/use-snapshot";
import {
    familyAdminEmail,
    pullUserDetails,
    userDetailsSnapshot,
} from "ente-new/photos/services/user-details";
import { openURL } from "ente-new/photos/utils/web";
import { t } from "i18next";
import React, { useCallback, useEffect, useRef, useState } from "react";

type ReferralScreen =
    "main" | "apply-refreshing" | "apply-refresh-error" | "success" | "details";

type Loadable<T> =
    | { status: "loading" }
    | { status: "error" }
    | { status: "loaded"; value: T };

export const ReferralSettings: React.FC<NestedSidebarDrawerVisibilityProps> = ({
    open,
    onClose,
    onRootClose,
}) => {
    const { showMiniDialog } = useBaseContext();
    const userDetails = useUserDetailsSnapshot();
    const {
        show: showEditCodeDialog,
        props: { open: isEditCodeDialogOpen, onClose: closeEditCodeDialog },
    } = useModalVisibility();
    const {
        show: showApplyCodeDialog,
        props: { open: isApplyCodeDialogOpen, onClose: closeApplyCodeDialog },
    } = useModalVisibility();
    const [screen, setScreen] = useState<ReferralScreen>("main");
    const [referralView, setReferralView] = useState<Loadable<ReferralView>>({
        status: "loading",
    });
    const [bonusDetails, setBonusDetails] = useState<Loadable<ReferralDetails>>(
        { status: "loading" },
    );
    const requestNonce = useRef(0);
    const invalidateFetches = useCallback(() => {
        requestNonce.current++;
    }, []);

    const fetchReferralView = useCallback(async (showLoading: boolean) => {
        const nonce = ++requestNonce.current;
        if (showLoading) setReferralView({ status: "loading" });

        try {
            const [view] = await Promise.all([
                getReferralView(),
                userDetailsSnapshot() ? Promise.resolve() : pullUserDetails(),
            ]);
            if (requestNonce.current != nonce) return;
            setReferralView({ status: "loaded", value: view });
        } catch (e) {
            if (requestNonce.current != nonce) return;
            log.error("Failed to fetch referral details", e);
            setReferralView({ status: "error" });
            throw e;
        }
    }, []);

    const loadReferralView = useCallback(() => {
        void fetchReferralView(true).catch(() => undefined);
    }, [fetchReferralView]);

    const handleCodeChanged = useCallback(async () => {
        try {
            await fetchReferralView(false);
        } catch (e) {
            closeEditCodeDialog();
            setReferralView({ status: "error" });
            throw e;
        }
    }, [closeEditCodeDialog, fetchReferralView]);

    const loadBonusDetails = () => {
        if (referralView.status != "loaded" || !userDetails) return;
        const nonce = ++requestNonce.current;
        setBonusDetails({ status: "loading" });

        void (async () => {
            try {
                const details = await getReferralDetails(
                    referralView.value.claimedStorage,
                    userDetails.referralStorageCap,
                );
                if (requestNonce.current != nonce) return;
                setBonusDetails({ status: "loaded", value: details });
            } catch (e) {
                if (requestNonce.current != nonce) return;
                log.error("Failed to fetch storage bonus details", e);
                setBonusDetails({ status: "error" });
            }
        })();
    };

    useEffect(() => {
        if (!open) {
            closeEditCodeDialog();
            closeApplyCodeDialog();
            return;
        }

        setScreen("main");
        closeEditCodeDialog();
        closeApplyCodeDialog();
        loadReferralView();

        return invalidateFetches;
    }, [
        open,
        loadReferralView,
        invalidateFetches,
        closeEditCodeDialog,
        closeApplyCodeDialog,
    ]);

    const handleClose = () => {
        invalidateFetches();
        closeEditCodeDialog();
        closeApplyCodeDialog();
        if (screen != "main") {
            setScreen("main");
        } else {
            onClose();
        }
    };

    const handleRootClose = () => {
        invalidateFetches();
        closeEditCodeDialog();
        closeApplyCodeDialog();
        onClose();
        onRootClose();
    };

    const showDetails = () => {
        setScreen("details");
        loadBonusDetails();
    };

    const handleEditCode = () => {
        if (referralView.status != "loaded" || !userDetails) return;

        if (referralView.value.isFamilyMember) {
            showMiniDialog({
                message: t("referral_code_change_family_admin_only", {
                    familyAdminEmail: familyAdminEmail(userDetails) ?? "",
                }),
                cancel: t("ok"),
            });
        } else {
            showEditCodeDialog();
        }
    };

    const handleCodeApplied = useCallback(async () => {
        const nonce = ++requestNonce.current;
        closeApplyCodeDialog();
        setScreen("apply-refreshing");

        try {
            const [view] = await Promise.all([
                getReferralView(),
                pullUserDetails(),
            ]);
            if (requestNonce.current != nonce) return;

            setReferralView({ status: "loaded", value: view });
            setScreen("success");
        } catch (e) {
            if (requestNonce.current != nonce) return;

            log.error(
                "Failed to refresh referral details after applying a code",
                e,
            );
            setScreen("apply-refresh-error");
        }
    }, [closeApplyCodeDialog]);

    let contents: React.ReactNode;
    if (referralView.status == "loading") {
        contents = <Loading />;
    } else if (referralView.status == "error") {
        contents = <LoadError onRetry={loadReferralView} />;
    } else if (!userDetails) {
        contents = <Loading />;
    } else if (screen == "apply-refreshing") {
        contents = <Loading />;
    } else if (screen == "apply-refresh-error") {
        contents = (
            <LoadError
                message={t("referral_applied_refresh_failed")}
                onRetry={() => void handleCodeApplied()}
            />
        );
    } else if (screen == "details") {
        contents = (
            <DetailsContents
                bonusDetails={bonusDetails}
                onRetry={loadBonusDetails}
            />
        );
    } else if (screen == "success") {
        contents = (
            <SuccessContents
                referralView={referralView.value}
                onShowDetails={showDetails}
            />
        );
    } else {
        contents = (
            <MainContents
                referralView={referralView.value}
                familyAdminEmail={familyAdminEmail(userDetails)}
                onShowDetails={showDetails}
                onEditCode={handleEditCode}
                onApplyCode={showApplyCodeDialog}
            />
        );
    }

    return (
        <TitledNestedSidebarDrawer
            maxWidth="440px"
            showBackButton={screen != "main" ? true : undefined}
            {...{ open }}
            onClose={handleClose}
            onRootClose={handleRootClose}
            title={t(
                screen == "details"
                    ? "details"
                    : screen == "success"
                      ? "code_applied"
                      : "earn_free_storage",
            )}
            caption={
                screen == "main" && referralView.status == "loaded"
                    ? t(
                          referralView.value.isEnabled
                              ? "share_code_earn_storage"
                              : "referrals_paused",
                      )
                    : undefined
            }
        >
            <Stack
                sx={{
                    pl: "calc(16px + 0.5rem)",
                    pr: 2,
                    py: 1,
                    gap: screen == "details" ? 2 : 3,
                }}
            >
                {contents}
            </Stack>
            {isEditCodeDialogOpen && referralView.status == "loaded" && (
                <EditCodeDialog
                    open={isEditCodeDialogOpen}
                    onClose={closeEditCodeDialog}
                    currentCode={referralView.value.code}
                    remainingCodeChangeAttempts={
                        referralView.value.remainingCodeChangeAttempts
                    }
                    onChanged={handleCodeChanged}
                />
            )}
            {isApplyCodeDialogOpen && (
                <ApplyCodeDialog
                    open={isApplyCodeDialogOpen}
                    onClose={closeApplyCodeDialog}
                    onApplied={handleCodeApplied}
                    onRefresh={() =>
                        void fetchReferralView(false).catch(() => undefined)
                    }
                />
            )}
        </TitledNestedSidebarDrawer>
    );
};

const Loading: React.FC = () => (
    <Box sx={{ textAlign: "center", pt: 4 }}>
        <ActivityIndicator />
    </Box>
);

interface LoadErrorProps {
    onRetry: () => void;
    message?: string;
}

const LoadError: React.FC<LoadErrorProps> = ({ onRetry, message }) => (
    <Stack sx={{ gap: 2, pt: 3 }}>
        <Typography sx={{ color: "text.muted" }}>
            {message ?? t("referral_fetch_failed")}
        </Typography>
        <Button fullWidth color="secondary" onClick={onRetry}>
            {t("retry")}
        </Button>
    </Stack>
);

interface MainContentsProps {
    referralView: ReferralView;
    familyAdminEmail?: string;
    onShowDetails: () => void;
    onEditCode: () => void;
    onApplyCode: () => void;
}

const MainContents: React.FC<MainContentsProps> = ({
    referralView,
    familyAdminEmail,
    onShowDetails,
    onEditCode,
    onApplyCode,
}) => {
    const { isEnabled, storageInGB, code } = referralView;
    const codeChangeHint = referralView.isFamilyMember
        ? t("referral_code_change_family_admin_only", { familyAdminEmail })
        : referralView.remainingCodeChangeAttempts == undefined
          ? t("referral_code_change_hint")
          : referralView.remainingCodeChangeAttempts === 0
            ? t("code_change_limit_reached")
            : t("referral_code_changes_remaining", {
                  count: referralView.remainingCodeChangeAttempts,
              });

    return (
        <>
            {isEnabled && (
                <>
                    <Stack sx={{ gap: 1 }}>
                        <ReferralCodeCard
                            code={code}
                            onEdit={
                                referralView.isFamilyMember ||
                                referralView.remainingCodeChangeAttempts === 0
                                    ? undefined
                                    : onEditCode
                            }
                        />
                        <Typography
                            variant="small"
                            sx={{ px: 1, color: "text.muted" }}
                        >
                            {codeChangeHint}
                        </Typography>
                    </Stack>
                    <InviteShareButton code={code} storageInGB={storageInGB} />
                    <HowItWorks storageInGB={storageInGB} />
                </>
            )}

            <RowButtonGroup sx={{ borderRadius: "14px", overflow: "hidden" }}>
                {referralView.enableApplyCode && (
                    <>
                        <RowButton
                            variant="secondary"
                            label={t("apply_code")}
                            endIcon={
                                <ChevronRightIcon className="ente-chevron-right" />
                            }
                            onClick={onApplyCode}
                        />
                        <RowButtonDivider />
                    </>
                )}
                <RowButton
                    variant="secondary"
                    label={t("faq")}
                    endIcon={
                        <ChevronRightIcon className="ente-chevron-right" />
                    }
                    onClick={() =>
                        openURL(
                            "https://ente.com/help/photos/features/account/referral-program/",
                        )
                    }
                />
                <RowButtonDivider />
                <RowButton
                    variant="secondary"
                    label={t("details")}
                    endIcon={
                        <ChevronRightIcon className="ente-chevron-right" />
                    }
                    onClick={onShowDetails}
                />
            </RowButtonGroup>
        </>
    );
};

interface ReferralCodeCardProps {
    code: string;
    onEdit?: () => void;
}

const ReferralCodeCard: React.FC<ReferralCodeCardProps> = ({
    code,
    onEdit,
}) => (
    <Box
        sx={{
            position: "relative",
            border: "1px dashed",
            borderColor: "fill.muted",
            borderRadius: "14px",
            px: 2,
            py: "26px",
            textAlign: "center",
        }}
    >
        <Typography
            variant="h2"
            component="h3"
            sx={{
                fontSize: "28px",
                letterSpacing: "0.08em",
                overflowWrap: "anywhere",
                ...(onEdit && { px: 6 }),
            }}
        >
            {code}
        </Typography>
        {onEdit && (
            <IconButton
                aria-label={t("change_code")}
                onClick={onEdit}
                sx={{
                    position: "absolute",
                    top: "50%",
                    right: 8,
                    width: 44,
                    height: 44,
                    borderRadius: "12px",
                    transform: "translateY(-50%)",
                }}
            >
                <EditIcon sx={{ fontSize: 20 }} />
            </IconButton>
        )}
    </Box>
);

interface SuccessContentsProps {
    referralView: ReferralView;
    onShowDetails: () => void;
}

const SuccessContents: React.FC<SuccessContentsProps> = ({
    referralView,
    onShowDetails,
}) => {
    const { code, storageInGB } = referralView;

    return (
        <>
            <Stack
                role="status"
                aria-live="polite"
                sx={{ alignItems: "center", gap: 1.5, pt: 1, pb: 0.5 }}
            >
                <Box
                    sx={{
                        width: 72,
                        height: 72,
                        borderRadius: "50%",
                        bgcolor:
                            "color-mix(in srgb, var(--mui-palette-accent-main) 12%, transparent)",
                        display: "grid",
                        placeItems: "center",
                    }}
                >
                    <CheckCircleOutlinedIcon
                        sx={{ color: "accent.main", fontSize: 40 }}
                    />
                </Box>
                <Typography
                    variant="h2"
                    component="h3"
                    sx={{ textAlign: "center" }}
                >
                    {t("referral_storage_claimed", {
                        storageAmountInGB: storageInGB,
                    })}
                </Typography>
                <Typography
                    variant="h5"
                    sx={{
                        fontSize: "16px",
                        lineHeight: "22px",
                        textAlign: "center",
                        pt: 1,
                    }}
                >
                    {t("earn_more_space")}
                </Typography>
            </Stack>
            <Stack sx={{ gap: 3 }}>
                <ReferralCodeCard code={code} />
                <Typography sx={{ color: "text.muted" }}>
                    {t("referral_storage_for_both", {
                        storageAmountInGB: storageInGB,
                    })}
                </Typography>
                <InviteShareButton code={code} storageInGB={storageInGB} />
            </Stack>
            <RowButtonGroup sx={{ borderRadius: "14px", overflow: "hidden" }}>
                <RowButton
                    variant="secondary"
                    label={t("details")}
                    endIcon={
                        <ChevronRightIcon className="ente-chevron-right" />
                    }
                    onClick={onShowDetails}
                />
            </RowButtonGroup>
        </>
    );
};

interface EditCodeDialogProps {
    open: boolean;
    onClose: () => void;
    currentCode: string;
    remainingCodeChangeAttempts?: number;
    onChanged: () => Promise<void>;
}

const EditCodeDialog: React.FC<EditCodeDialogProps> = ({
    open,
    onClose,
    currentCode,
    remainingCodeChangeAttempts,
    onChanged,
}) => {
    const handleSubmit: SingleInputFormProps["onSubmit"] = async (
        code,
        setFieldError,
    ) => {
        if (code.trim().toUpperCase() == currentCode.toUpperCase()) return;
        if (remainingCodeChangeAttempts === 0) {
            setFieldError(t("code_change_limit_reached"));
            return;
        }

        try {
            await changeReferralCode(code);
            await onChanged();
        } catch (e) {
            log.error("Failed to change referral code", e);

            const name = e instanceof Error ? e.name : undefined;
            setFieldError(
                t(
                    name == "invalid_referral_code"
                        ? "referral_code_invalid"
                        : name == "referral_code_unavailable"
                          ? "code_unavailable"
                          : name == "referral_change_limit_reached"
                            ? "code_change_limit_reached"
                            : "generic_error",
                ),
            );
        }
    };

    return (
        <SingleInputDialog
            {...{ open, onClose }}
            title={t("change_code")}
            initialValue={currentCode}
            label={t("enter_referral_code")}
            submitButtonTitle={t("save")}
            onSubmit={handleSubmit}
        />
    );
};

interface ApplyCodeDialogProps {
    open: boolean;
    onClose: () => void;
    onApplied: () => Promise<void>;
    onRefresh: () => void;
}

const ApplyCodeDialog: React.FC<ApplyCodeDialogProps> = ({
    open,
    onClose,
    onApplied,
    onRefresh,
}) => {
    const handleSubmit: SingleInputFormProps["onSubmit"] = async (
        code,
        setFieldError,
    ) => {
        try {
            await claimReferralCode(code);
            await onApplied();
        } catch (e) {
            log.error("Failed to apply referral code", e);

            const name = e instanceof Error ? e.name : undefined;
            if (
                name == "referral_not_eligible" ||
                name == "referral_already_applied"
            )
                onRefresh();
            setFieldError(
                t(
                    name == "invalid_referral_code"
                        ? "invalid_code"
                        : name == "referral_not_eligible"
                          ? "code_apply_not_eligible"
                          : name == "referral_already_applied"
                            ? "code_already_applied"
                            : name == "referral_claim_rejected"
                              ? "apply_code_failed"
                              : "generic_error",
                ),
            );
        }
    };

    return (
        <SingleInputDialog
            {...{ open, onClose }}
            title={t("apply_code")}
            description={t("apply_code_description")}
            label={t("enter_referral_code")}
            inputProps={{ style: { textTransform: "uppercase" } }}
            submitButtonTitle={t("apply_code")}
            onSubmit={handleSubmit}
        />
    );
};

interface InviteShareButtonProps {
    code: string;
    storageInGB: number;
}

const InviteShareButton: React.FC<InviteShareButtonProps> = ({
    code,
    storageInGB,
}) => {
    const { onGenericError } = useBaseContext();
    const [copied, setCopied] = useState(false);
    const shareInProgress = useRef(false);
    const copiedTimeout = useRef<ReturnType<typeof setTimeout> | undefined>(
        undefined,
    );

    useEffect(
        () => () => {
            if (copiedTimeout.current) clearTimeout(copiedTimeout.current);
        },
        [],
    );

    const handleShare = async () => {
        const text = t("referral_share_text", {
            referralCode: code,
            referralStorageInGB: storageInGB,
        });

        if (typeof navigator.share == "function") {
            if (shareInProgress.current) return;
            shareInProgress.current = true;
            try {
                await navigator.share({ text });
            } catch (e) {
                if ((e as Error).name == "AbortError") return;
                log.error("Failed to share referral invite", e);
                onGenericError(e);
            } finally {
                shareInProgress.current = false;
            }
            return;
        }

        try {
            await navigator.clipboard.writeText(text);
            setCopied(true);
            if (copiedTimeout.current) clearTimeout(copiedTimeout.current);
            copiedTimeout.current = setTimeout(() => setCopied(false), 2000);
        } catch (e) {
            onGenericError(e);
        }
    };

    return (
        <Button
            fullWidth
            color="accent"
            sx={{ minHeight: 48, borderRadius: "12px" }}
            onClick={() => void handleShare()}
        >
            <span aria-live="polite">
                {t(copied ? "invite_copied" : "share_invite")}
            </span>
        </Button>
    );
};

const HowItWorks: React.FC<{ storageInGB: number }> = ({ storageInGB }) => (
    <Box
        component="ol"
        sx={{ m: 0, pl: 3, color: "text.muted", display: "grid", gap: 1.5 }}
    >
        {[
            t("referral_step_1"),
            t("referral_step_2"),
            t("referral_step_3", { storageInGB }),
        ].map((step) => (
            <Typography component="li" key={step}>
                {step}
            </Typography>
        ))}
    </Box>
);

interface DetailsContentsProps {
    bonusDetails: Loadable<ReferralDetails>;
    onRetry: () => void;
}

const DetailsContents: React.FC<DetailsContentsProps> = ({
    bonusDetails,
    onRetry,
}) => {
    if (bonusDetails.status == "loading") return <Loading />;
    if (bonusDetails.status == "error") return <LoadError {...{ onRetry }} />;

    const details = bonusDetails.value;
    const formatStorage = (storage: number) =>
        `${bytesInGB(storage)} ${t("storage_unit.gb")}`;

    const stats = [
        {
            label: t("referral_used_your_code"),
            value: String(details.refCount),
        },
        {
            label: t("referral_eligible"),
            value: String(details.refUpgradeCount),
        },
        ...(details.hasAppliedCode
            ? [{ label: t("referral_claimed_by_you"), value: "1" }]
            : []),
        {
            label: t("referral_earned"),
            value: formatStorage(details.earnedStorage),
        },
        ...(details.usableStorage !== undefined
            ? [
                  {
                      label: t("referral_usable"),
                      value: formatStorage(details.usableStorage),
                  },
              ]
            : []),
    ];

    return (
        <>
            <Stack
                divider={<RowButtonDivider />}
                sx={{ bgcolor: "fill.faint", borderRadius: "14px" }}
            >
                {stats.map(({ label, value }) => (
                    <Stack
                        key={label}
                        direction="row"
                        aria-label={`${label}: ${value}`}
                        sx={{
                            alignItems: "center",
                            justifyContent: "space-between",
                            gap: 2,
                            px: 2,
                            py: 1.75,
                        }}
                    >
                        <Typography>{label}</Typography>
                        <Typography sx={{ fontWeight: 600 }}>
                            {value}
                        </Typography>
                    </Stack>
                ))}
            </Stack>
            <Typography
                variant="small"
                sx={{ color: "text.faint", whiteSpace: "pre-line" }}
            >
                {t("referral_usable_info")}
            </Typography>
        </>
    );
};
