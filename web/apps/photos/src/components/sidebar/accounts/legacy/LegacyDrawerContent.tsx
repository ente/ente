import { ensureAuthenticatedSessionWithPqKey as getSession } from "@/services/authenticated-session";
import AddIcon from "@mui/icons-material/Add";
import ChevronRightIcon from "@mui/icons-material/ChevronRight";
import { Box, ButtonBase, Stack, Typography } from "@mui/material";
import { RowButton, RowButtonDivider } from "ente-base/components/RowButton";
import {
    peopleActionFocusSx,
    v2CancelButtonSx,
    v2SubmitButtonSx,
} from "ente-base/components/SingleInput.styles";
import { ActivityIndicator } from "ente-base/components/mui/ActivityIndicator";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { MenuComponent } from "ente-base/components/v2/MenuComponent";
import { useBaseContext } from "ente-base/context";
import { isNamedError } from "ente-base/error";
import log from "ente-base/log";
import type {
    LegacyContactRecord,
    LegacyInfo,
    LegacyRecoverySession,
} from "ente-contacts/legacy/types";
import * as legacy from "ente-photos-wasm/legacy";
import { t } from "i18next";
import React, {
    useCallback,
    useEffect,
    useMemo,
    useRef,
    useState,
} from "react";
import { LegacyAddContactContent } from "./LegacyAddContactContent";
import { LegacySubmit } from "./LegacyForm";
import { LegacyIdentityRow } from "./LegacyIdentityRow";
import { LegacyPageFrame } from "./LegacyPageFrame";
import { LegacyRecoveryDayPicker } from "./LegacyRecoveryDayPicker";
import { LegacyResetPasswordPage } from "./LegacyResetPasswordPage";
import { LegacyRowGroup } from "./LegacyRowGroup";
import { LegacyTrustedAccountPage } from "./LegacyTrustedAccountPage";

type ActiveSheet =
    | { kind: "add" }
    | { kind: "owner"; contact: LegacyContactRecord }
    | { kind: "trustedInvite"; contact: LegacyContactRecord }
    | undefined;

type ActivePage =
    | { kind: "trusted"; contact: LegacyContactRecord }
    | {
          kind: "resetPassword";
          contact: LegacyContactRecord;
          session: LegacyRecoverySession;
      }
    | undefined;

const pairKey = (userID: number, emergencyContactID: number) =>
    `${userID}:${emergencyContactID}`;

const isActiveRecoveryStatus = (status: LegacyRecoverySession["status"]) =>
    status === "WAITING" || status === "READY";

const preferredRecoverySession = (
    current: LegacyRecoverySession | undefined,
    candidate: LegacyRecoverySession,
) => {
    if (!current) {
        return candidate;
    }
    if (candidate.status === "READY" && current.status !== "READY") {
        return candidate;
    }
    if (candidate.status !== "READY" && current.status === "READY") {
        return current;
    }
    return candidate.createdAt >= current.createdAt ? candidate : current;
};

const formatWaitDuration = (session: LegacyRecoverySession) => {
    const hours = Math.max(1, Math.ceil(session.waitTill / 3_600_000_000));
    return hours >= 24
        ? t("legacy_days", { count: Math.ceil(hours / 24) })
        : t("legacy_hours", { count: hours });
};

const RecoveryRequest = ({
    session,
    onReject,
}: {
    session: LegacyRecoverySession;
    onReject: () => void;
}) => (
    <Stack role="alert" sx={{ gap: 1 }}>
        <Typography component="h4" variant="body" sx={{ fontWeight: 600 }}>
            {t("legacy_recovery_request")}
        </Typography>
        <Stack component={LegacyRowGroup} sx={{ p: 2, gap: 0.5 }}>
            <Typography sx={{ overflowWrap: "anywhere" }}>
                {t("legacy_request_from", {
                    email: session.emergencyContact.email,
                })}
            </Typography>
            <Typography variant="small" sx={{ color: "text.muted" }}>
                {session.status === "READY" || session.waitTill <= 0
                    ? t("legacy_request_ready")
                    : t("legacy_remaining", {
                          duration: formatWaitDuration(session),
                      })}
            </Typography>
        </Stack>
        <FocusVisibleButton
            color="critical"
            onClick={onReject}
            sx={{
                alignSelf: "flex-start",
                borderRadius: 2,
                minHeight: 44,
                px: 2,
            }}
        >
            {t("legacy_reject_recovery")}
        </FocusVisibleButton>
    </Stack>
);

const contactStatus = (state: LegacyContactRecord["state"]) => {
    switch (state) {
        case "INVITED":
            return t("legacy_pending");
        case "CONTACT_DENIED":
            return t("legacy_declined");
        case "CONTACT_LEFT":
            return t("legacy_left");
        case "REVOKED":
            return t("legacy_revoked");
        case "ACCEPTED":
            return undefined;
    }
};

const accountStatus = (
    state: LegacyContactRecord["state"],
    recovery?: LegacyRecoverySession,
) => {
    if (recovery?.status === "READY") return t("legacy_ready_label");
    if (recovery)
        return t("legacy_remaining", {
            duration: formatWaitDuration(recovery),
        });
    return state === "INVITED" ? t("legacy_invitation") : contactStatus(state);
};

const ownerMessage = (contact: LegacyContactRecord) => {
    const email = contact.emergencyContact.email;
    switch (contact.state) {
        case "ACCEPTED":
            return t("legacy_contact_accepted", { email });
        case "INVITED":
            return t("legacy_contact_pending", { email });
        default:
            return contactStatus(contact.state);
    }
};

const chevronAction = (
    <ChevronRightIcon
        className="ente-chevron-right"
        sx={{ color: "text.muted" }}
    />
);

interface ConfirmActionDialogInput {
    title: string;
    message: React.ReactNode;
    continueText: string;
    continueColor?: "accent" | "critical" | "primary" | "secondary";
    action: () => Promise<void>;
}

export const LegacyDrawerContent = ({
    onRootClose,
}: {
    onRootClose: () => void;
}) => {
    const { showMiniDialog, onGenericError } = useBaseContext();
    const [info, setInfo] = useState<LegacyInfo | null>();
    const [isLoading, setIsLoading] = useState(false);
    const [isSubmitting, setIsSubmitting] = useState(false);
    const [activeSheet, setActiveSheet] = useState<ActiveSheet>();
    const [activePage, setActivePage] = useState<ActivePage>();
    const [selectedOwnerDays, setSelectedOwnerDays] = useState(14);

    const latestRequest = useRef<symbol | undefined>(undefined);
    const refresh = useCallback(async () => {
        const id = Symbol();
        latestRequest.current = id;
        setIsLoading(true);
        try {
            const result = await legacy.getInfo(await getSession());
            if (id === latestRequest.current) setInfo(result);
        } catch (error) {
            if (id !== latestRequest.current) return;
            log.error("Failed to load Legacy contacts", error);
            // A mutation may have succeeded. Don't offer actions on stale data.
            setActiveSheet(undefined);
            setActivePage(undefined);
            setInfo(null);
        } finally {
            if (id === latestRequest.current) setIsLoading(false);
        }
    }, []);

    useEffect(() => {
        void refresh();
        return () => {
            latestRequest.current = undefined;
        };
    }, [refresh]);

    const activeRecoveriesByPair = useMemo(() => {
        const map = new Map<string, LegacyRecoverySession>();
        for (const session of info?.othersRecoverySession ?? []) {
            if (!isActiveRecoveryStatus(session.status)) {
                continue;
            }
            const key = pairKey(session.user.id, session.emergencyContact.id);
            map.set(key, preferredRecoverySession(map.get(key), session));
        }
        return map;
    }, [info?.othersRecoverySession]);

    const existingEmails = useMemo(
        () =>
            info?.contacts.map((contact) => contact.emergencyContact.email) ??
            [],
        [info?.contacts],
    );

    const selectedOwnerContact =
        activeSheet?.kind === "owner" ? activeSheet.contact : undefined;
    const selectedTrustedInvite =
        activeSheet?.kind === "trustedInvite" ? activeSheet.contact : undefined;
    const selectedTrustedContact = activePage?.contact;
    const isAddSheetOpen = activeSheet?.kind === "add";
    const selectedTrustedRecovery = selectedTrustedContact
        ? activeRecoveriesByPair.get(
              pairKey(
                  selectedTrustedContact.user.id,
                  selectedTrustedContact.emergencyContact.id,
              ),
          )
        : undefined;

    const confirmAction = useCallback(
        ({
            title,
            message,
            continueText,
            continueColor = "critical",
            action,
        }: ConfirmActionDialogInput) => {
            showMiniDialog({
                title,
                message,
                buttonDirection: "row",
                continue: {
                    text: continueText,
                    color: continueColor,
                    action: async () => {
                        try {
                            await action();
                        } catch (error) {
                            // The other party may have already changed this request.
                            setActiveSheet(undefined);
                            onGenericError(error);
                        }
                        await refresh();
                    },
                },
            });
        },
        [onGenericError, refresh, showMiniDialog],
    );

    const confirmRejectRecovery = (session: LegacyRecoverySession) => {
        const { id, user, emergencyContact } = session;
        confirmAction({
            title: t("legacy_reject_recovery"),
            message: t("legacy_reject_confirmation", {
                email: emergencyContact.email,
            }),
            continueText: t("legacy_reject_recovery"),
            action: async () =>
                legacy.rejectRecovery(
                    await getSession(),
                    id,
                    user.id,
                    emergencyContact.id,
                ),
        });
    };

    const handleSaveRecoveryNotice = useCallback(async () => {
        if (!selectedOwnerContact) {
            return;
        }
        setIsSubmitting(true);
        try {
            await legacy.updateRecoveryNotice(
                await getSession(),
                selectedOwnerContact.emergencyContact.id,
                selectedOwnerDays,
            );
            setActiveSheet(undefined);
            await refresh();
        } catch (error) {
            if (isNamedError(error, "active_recovery_session")) {
                setActiveSheet(undefined);
                await refresh();
                showMiniDialog({
                    title: t("legacy_in_progress"),
                    message: t("legacy_period_locked"),
                });
            } else {
                onGenericError(error);
            }
        } finally {
            setIsSubmitting(false);
        }
    }, [
        onGenericError,
        refresh,
        selectedOwnerContact,
        selectedOwnerDays,
        showMiniDialog,
    ]);

    const removeLabel = t(
        selectedOwnerContact?.state === "INVITED"
            ? "legacy_revoke"
            : "legacy_remove_contact",
    );
    const confirmRemoveContact = () => {
        if (!selectedOwnerContact) return;
        const { user, emergencyContact } = selectedOwnerContact;
        confirmAction({
            title: removeLabel,
            message: t("legacy_remove_confirmation", {
                email: emergencyContact.email,
            }),
            continueText: removeLabel,
            action: async () => {
                await legacy.updateContact(
                    await getSession(),
                    user.id,
                    emergencyContact.id,
                    "REVOKED",
                );
                setActiveSheet(undefined);
            },
        });
    };

    const respondToInvite = async (state: "ACCEPTED" | "CONTACT_DENIED") => {
        if (!selectedTrustedInvite) return;
        const { user, emergencyContact } = selectedTrustedInvite;
        setIsSubmitting(true);
        try {
            await legacy.updateContact(
                await getSession(),
                user.id,
                emergencyContact.id,
                state,
            );
            setActiveSheet(undefined);
            await refresh();
        } catch (error) {
            onGenericError(error);
        } finally {
            setIsSubmitting(false);
        }
    };

    const resetPasswordPage =
        activePage?.kind === "resetPassword" ? activePage : undefined;
    const trustedWaitLabel = selectedTrustedRecovery
        ? formatWaitDuration(selectedTrustedRecovery)
        : undefined;

    return (
        <>
            {activePage?.kind === "trusted" && selectedTrustedContact ? (
                <LegacyTrustedAccountPage
                    onRootClose={onRootClose}
                    contact={selectedTrustedContact}
                    activeRecovery={selectedTrustedRecovery}
                    isSubmitting={isSubmitting}
                    waitLabel={trustedWaitLabel}
                    onBack={() => setActivePage(undefined)}
                    onStartRecovery={() =>
                        confirmAction({
                            title: t("legacy_start_recovery"),
                            message: t("legacy_start_confirmation", {
                                email: selectedTrustedContact.user.email,
                            }),
                            continueText: t("legacy_start_recovery"),
                            continueColor: "accent",
                            action: async () => {
                                await legacy.startRecovery(
                                    await getSession(),
                                    selectedTrustedContact.user.id,
                                    selectedTrustedContact.emergencyContact.id,
                                );
                            },
                        })
                    }
                    onRecoverAccount={() => {
                        if (!selectedTrustedRecovery) {
                            return;
                        }
                        setActivePage({
                            kind: "resetPassword",
                            contact: selectedTrustedContact,
                            session: selectedTrustedRecovery,
                        });
                    }}
                    onCancelRecovery={() => {
                        if (!selectedTrustedRecovery) {
                            return;
                        }
                        confirmAction({
                            title: t("legacy_cancel_recovery"),
                            message: t("legacy_cancel_confirmation", {
                                email: selectedTrustedContact.user.email,
                            }),
                            continueText: t("legacy_cancel_recovery"),
                            action: async () => {
                                await legacy.stopRecovery(
                                    await getSession(),
                                    selectedTrustedRecovery.id,
                                    selectedTrustedRecovery.user.id,
                                    selectedTrustedRecovery.emergencyContact.id,
                                );
                            },
                        });
                    }}
                    onRemoveContact={() =>
                        confirmAction({
                            title: t("legacy_remove_contact"),
                            message: t("legacy_leave_confirmation", {
                                email: selectedTrustedContact.user.email,
                            }),
                            continueText: t("legacy_remove_contact"),
                            action: async () => {
                                await legacy.updateContact(
                                    await getSession(),
                                    selectedTrustedContact.user.id,
                                    selectedTrustedContact.emergencyContact.id,
                                    "CONTACT_LEFT",
                                );
                                setActivePage(undefined);
                            },
                        })
                    }
                />
            ) : resetPasswordPage ? (
                <LegacyResetPasswordPage
                    onRootClose={onRootClose}
                    session={resetPasswordPage.session}
                    isSubmitting={isSubmitting}
                    onBack={() =>
                        setActivePage({
                            kind: "trusted",
                            contact: resetPasswordPage.contact,
                        })
                    }
                    onSubmit={async (password) => {
                        setIsSubmitting(true);
                        try {
                            await legacy.changePassword(
                                await getSession(),
                                resetPasswordPage.session.id,
                                resetPasswordPage.session.user.id,
                                password,
                            );
                            setActivePage(undefined);
                            showMiniDialog({
                                title: t("legacy_recovered"),
                                message: t("legacy_sign_in", {
                                    email: resetPasswordPage.session.user.email,
                                }),
                                cancel: t("done"),
                            });
                            void refresh();
                        } finally {
                            setIsSubmitting(false);
                        }
                    }}
                />
            ) : (
                <Stack sx={{ gap: 3 }}>
                    {isLoading && !info ? (
                        <Stack sx={{ alignItems: "center", py: 6 }}>
                            <ActivityIndicator
                                size={24}
                                aria-label={t("loading")}
                            />
                        </Stack>
                    ) : info === null ? (
                        <Stack sx={{ alignItems: "center", gap: 2, py: 6 }}>
                            <Typography>{t("generic_error_retry")}</Typography>
                            <FocusVisibleButton onClick={refresh}>
                                {t("retry")}
                            </FocusVisibleButton>
                        </Stack>
                    ) : (
                        <>
                            {info?.recoverSessions.map((session) => (
                                <RecoveryRequest
                                    key={session.id}
                                    session={session}
                                    onReject={() =>
                                        confirmRejectRecovery(session)
                                    }
                                />
                            ))}

                            <Stack sx={{ gap: 1 }}>
                                {info?.contacts.length === 0 && (
                                    <Box
                                        component="img"
                                        alt=""
                                        src="/images/empty-state/legacy.png"
                                        width={198}
                                        height={144}
                                        sx={{
                                            alignSelf: "center",
                                            maxWidth: "100%",
                                            height: "auto",
                                            mb: 1,
                                        }}
                                    />
                                )}
                                <Typography
                                    component="h4"
                                    variant="body"
                                    sx={{ fontWeight: 600 }}
                                >
                                    {t("trusted_contacts")}
                                </Typography>
                                {info?.contacts.length ? (
                                    <Stack
                                        component={LegacyRowGroup}
                                        divider={<RowButtonDivider />}
                                    >
                                        {info.contacts.map((contact) => (
                                            <LegacyIdentityRow
                                                action={chevronAction}
                                                key={pairKey(
                                                    contact.user.id,
                                                    contact.emergencyContact.id,
                                                )}
                                                email={
                                                    contact.emergencyContact
                                                        .email
                                                }
                                                userID={
                                                    contact.emergencyContact.id
                                                }
                                                status={contactStatus(
                                                    contact.state,
                                                )}
                                                onClick={() => {
                                                    setSelectedOwnerDays(
                                                        contact.recoveryNoticeInDays,
                                                    );
                                                    setActiveSheet({
                                                        kind: "owner",
                                                        contact,
                                                    });
                                                }}
                                            />
                                        ))}
                                    </Stack>
                                ) : (
                                    !!info && (
                                        <Typography
                                            variant="body"
                                            sx={{ color: "text.muted" }}
                                        >
                                            {t("trusted_contacts_empty")}
                                        </Typography>
                                    )
                                )}
                                <LegacyRowGroup>
                                    <MenuComponent
                                        title={t("add_trusted_contact")}
                                        startIcon={<AddIcon />}
                                        endIcon={chevronAction}
                                        onClick={() =>
                                            setActiveSheet({ kind: "add" })
                                        }
                                        disabled={!info || isSubmitting}
                                        loading={isLoading}
                                    />
                                </LegacyRowGroup>
                            </Stack>

                            <Stack sx={{ gap: 1 }}>
                                <Typography
                                    component="h4"
                                    variant="body"
                                    sx={{ fontWeight: 600 }}
                                >
                                    {t("legacy_accounts")}
                                </Typography>
                                {info?.othersEmergencyContact.length ? (
                                    <Stack
                                        component={LegacyRowGroup}
                                        divider={<RowButtonDivider />}
                                    >
                                        {info.othersEmergencyContact.map(
                                            (contact) => {
                                                const activeRecovery =
                                                    activeRecoveriesByPair.get(
                                                        pairKey(
                                                            contact.user.id,
                                                            contact
                                                                .emergencyContact
                                                                .id,
                                                        ),
                                                    );
                                                return (
                                                    <LegacyIdentityRow
                                                        action={chevronAction}
                                                        key={pairKey(
                                                            contact.user.id,
                                                            contact
                                                                .emergencyContact
                                                                .id,
                                                        )}
                                                        email={
                                                            contact.user.email
                                                        }
                                                        userID={contact.user.id}
                                                        status={accountStatus(
                                                            contact.state,
                                                            activeRecovery,
                                                        )}
                                                        onClick={() =>
                                                            contact.state ===
                                                            "INVITED"
                                                                ? setActiveSheet(
                                                                      {
                                                                          kind: "trustedInvite",
                                                                          contact,
                                                                      },
                                                                  )
                                                                : setActivePage(
                                                                      {
                                                                          kind: "trusted",
                                                                          contact,
                                                                      },
                                                                  )
                                                        }
                                                    />
                                                );
                                            },
                                        )}
                                    </Stack>
                                ) : (
                                    !!info && (
                                        <Typography
                                            variant="body"
                                            sx={{ color: "text.muted" }}
                                        >
                                            {t("legacy_accounts_empty")}
                                        </Typography>
                                    )
                                )}
                            </Stack>
                        </>
                    )}
                </Stack>
            )}

            <LegacyPageFrame
                onRootClose={onRootClose}
                open={isAddSheetOpen}
                title={t("add_trusted_contact")}
                description={t("legacy_contact_hint")}
                onBack={() => setActiveSheet(undefined)}
            >
                <LegacyAddContactContent
                    otherContacts={info?.othersEmergencyContact}
                    existingEmails={existingEmails}
                    onAdded={async () => {
                        setActiveSheet(undefined);
                        await refresh();
                    }}
                />
            </LegacyPageFrame>

            <LegacyPageFrame
                onRootClose={onRootClose}
                open={!!selectedOwnerContact}
                title={t("legacy_contact_settings")}
                description={
                    selectedOwnerContact && ownerMessage(selectedOwnerContact)
                }
                onBack={() => setActiveSheet(undefined)}
            >
                {selectedOwnerContact &&
                    (selectedOwnerContact.state === "INVITED" ||
                        selectedOwnerContact.state === "ACCEPTED") && (
                        <Stack
                            component="form"
                            sx={{ gap: 2.5 }}
                            onSubmit={(event) => {
                                event.preventDefault();
                                void handleSaveRecoveryNotice();
                            }}
                        >
                            <LegacyRecoveryDayPicker
                                selectedDays={selectedOwnerDays}
                                onChange={setSelectedOwnerDays}
                                disabled={isSubmitting}
                            />
                            {selectedOwnerDays !==
                                selectedOwnerContact.recoveryNoticeInDays && (
                                <LegacySubmit
                                    title={t("save")}
                                    loading={isSubmitting}
                                    disabled={isSubmitting}
                                />
                            )}
                            <LegacyRowGroup>
                                <RowButton
                                    label={removeLabel}
                                    color="critical"
                                    disabled={isSubmitting}
                                    onClick={confirmRemoveContact}
                                />
                            </LegacyRowGroup>
                        </Stack>
                    )}
            </LegacyPageFrame>

            <LegacyPageFrame
                onRootClose={onRootClose}
                open={!!selectedTrustedInvite}
                title={t("legacy_invitation")}
                description={
                    selectedTrustedInvite &&
                    t("legacy_invitation_from", {
                        email: selectedTrustedInvite.user.email,
                    })
                }
                onBack={() => setActiveSheet(undefined)}
            >
                <Stack sx={{ gap: 1.5, width: "100%" }}>
                    <ButtonBase
                        disabled={isSubmitting}
                        onClick={() => respondToInvite("ACCEPTED")}
                        sx={[
                            v2SubmitButtonSx,
                            peopleActionFocusSx,
                            { flex: "none" },
                        ]}
                    >
                        {t("legacy_accept")}
                    </ButtonBase>
                    <ButtonBase
                        disabled={isSubmitting}
                        onClick={() => respondToInvite("CONTACT_DENIED")}
                        sx={[
                            v2CancelButtonSx,
                            peopleActionFocusSx,
                            { flex: "none" },
                        ]}
                    >
                        {t("legacy_decline")}
                    </ButtonBase>
                </Stack>
            </LegacyPageFrame>
        </>
    );
};
