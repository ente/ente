import { ensureAuthenticatedSessionWithPqKey as getSession } from "@/services/authenticated-session";
import { Box, Stack, Typography } from "@mui/material";
import { ensureLocalUser } from "ente-accounts/services/user";
import { RowButtonDivider } from "ente-base/components/RowButton";
import { useBaseContext } from "ente-base/context";
import { isNamedError } from "ente-base/error";
import {
    contactsDisplaySnapshot,
    contactsDisplaySubscribe,
} from "ente-contacts";
import { mergeLegacySuggestedUsers } from "ente-contacts/legacy/suggestions";
import type { LegacyInfo, LegacyPublicKeys } from "ente-contacts/legacy/types";
import { resolveContactDisplayFromSnapshot } from "ente-contacts/resolver";
import * as legacy from "ente-photos-wasm/legacy";
import { t } from "i18next";
import { useMemo, useRef, useState, useSyncExternalStore } from "react";
import { LegacyField, LegacySubmit } from "./LegacyForm";
import { LegacyIdentityRow } from "./LegacyIdentityRow";
import { LegacyRecoveryDayPicker } from "./LegacyRecoveryDayPicker";
import { LegacyRowGroup } from "./LegacyRowGroup";

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

interface LegacyAddContactContentProps {
    existingEmails: string[];
    onAdded: () => Promise<void>;
    otherContacts: LegacyInfo["othersEmergencyContact"] | undefined;
}

export const LegacyAddContactContent = ({
    existingEmails,
    onAdded,
    otherContacts,
}: LegacyAddContactContentProps) => {
    const { showMiniDialog, onGenericError } = useBaseContext();
    const currentUser = ensureLocalUser();
    const [email, setEmail] = useState("");
    const [selectedRecoveryDays, setSelectedRecoveryDays] = useState(14);
    const recipientKeys = useRef(new Map<string, LegacyPublicKeys>());
    const [error, setError] = useState<string>();
    const [pending, setPending] = useState(false);
    const changeEmail = (value: string) => {
        setEmail(value);
        setError(undefined);
    };
    const snapshot = useSyncExternalStore(
        contactsDisplaySubscribe,
        contactsDisplaySnapshot,
    );

    const normalizedExistingEmails = useMemo(
        () =>
            new Set(existingEmails.map((value) => value.trim().toLowerCase())),
        [existingEmails],
    );

    const suggestions = useMemo(() => {
        const contacts = Array.from(snapshot.recordsByEmail.values()).flatMap(
            ({ contactUserId, resolvedEmail }) =>
                resolvedEmail
                    ? [{ id: contactUserId, email: resolvedEmail }]
                    : [],
        );
        const users = mergeLegacySuggestedUsers(
            contacts,
            otherContacts?.map(({ user }) => user),
        );
        const self = currentUser.email.toLowerCase();
        return users.flatMap((user) => {
            const address = user.email.toLowerCase();
            if (address === self || normalizedExistingEmails.has(address))
                return [];
            const { primaryLabel } = resolveContactDisplayFromSnapshot(
                snapshot,
                { email: user.email, userID: user.id },
            );
            return [{ user, address, name: primaryLabel.toLowerCase() }];
        });
    }, [currentUser.email, normalizedExistingEmails, otherContacts, snapshot]);

    const normalizedEmail = email.trim().toLowerCase();
    const filteredSuggestions = EMAIL_PATTERN.test(normalizedEmail)
        ? []
        : suggestions.filter(
              ({ address, name }) =>
                  address.includes(normalizedEmail) ||
                  name.includes(normalizedEmail),
          );

    const recipientKey = async (email: string) => {
        const keys = recipientKeys.current;
        const existing = keys.get(email);
        if (existing) return existing;
        const key = await legacy.publicKeys(await getSession(), email);
        if (key && !keys.has(email)) keys.set(email, key);
        return keys.get(email);
    };

    const confirmInvite = (key: LegacyPublicKeys) => {
        showMiniDialog({
            kind: "info",
            title: t("warning"),
            message: t("legacy_invite_warning", {
                email: normalizedEmail,
                duration: t("legacy_days", { count: selectedRecoveryDays }),
            }),
            cancel: false,
            buttonDirection: "column",
            continue: {
                text: t("proceed"),
                color: "critical",
                action: async () => {
                    try {
                        await legacy.addContact(
                            await getSession(),
                            normalizedEmail,
                            key,
                            selectedRecoveryDays,
                        );
                    } catch (error) {
                        if (isNamedError(error, "contact_not_on_ente")) {
                            setError(t("sharing_user_does_not_exist"));
                            return;
                        }
                        throw error;
                    }
                    await onAdded();
                },
            },
        });
    };

    const handleInvite = async () => {
        if (pending) return;
        if (!EMAIL_PATTERN.test(normalizedEmail)) {
            setError(t("enter_valid_email"));
            return;
        }
        if (normalizedEmail === currentUser.email.toLowerCase()) {
            setError(t("legacy_self_error"));
            return;
        }
        if (normalizedExistingEmails.has(normalizedEmail)) {
            setError(t("legacy_exists_error"));
            return;
        }
        setError(undefined);
        setPending(true);
        try {
            const key = await recipientKey(normalizedEmail);
            if (!key) {
                setError(t("sharing_user_does_not_exist"));
                return;
            }
            const verificationID = await legacy.verificationID(key);
            showMiniDialog({
                title: t("legacy_verification_id"),
                message: (
                    <Stack sx={{ gap: 2, overflowWrap: "anywhere" }}>
                        <Box sx={{ fontSize: "12px", lineHeight: "16px" }}>
                            {t("legacy_verify_contact")}
                        </Box>
                        <Typography
                            sx={{
                                p: 2,
                                borderRadius: 2,
                                bgcolor: "fill.faint",
                                color: "text.base",
                                fontFamily: "monospace",
                                userSelect: "all",
                            }}
                        >
                            {verificationID}
                        </Typography>
                    </Stack>
                ),
                continue: {
                    text: t("legacy_continue"),
                    action: () => confirmInvite(key),
                },
            });
        } catch (error) {
            onGenericError(error);
        } finally {
            setPending(false);
        }
    };

    return (
        <Stack
            component="form"
            noValidate
            onSubmit={(event) => {
                event.preventDefault();
                void handleInvite();
            }}
            sx={{ gap: 2.5 }}
        >
            <LegacyField
                autoFocus
                label={t("legacy_email")}
                type="email"
                value={email}
                disabled={pending}
                onChange={(event) => changeEmail(event.target.value)}
                placeholder={t("legacy_email_placeholder")}
                inputProps={{ autoCapitalize: "none", spellCheck: false }}
                errorMessage={error}
            />
            {!!filteredSuggestions.length && (
                <Stack
                    component={LegacyRowGroup}
                    divider={<RowButtonDivider />}
                    sx={{ maxHeight: 180, overflowY: "auto" }}
                >
                    {filteredSuggestions.map(({ user }) => (
                        <LegacyIdentityRow
                            key={user.email}
                            email={user.email}
                            userID={user.id}
                            onClick={() => changeEmail(user.email)}
                        />
                    ))}
                </Stack>
            )}
            <LegacyRecoveryDayPicker
                selectedDays={selectedRecoveryDays}
                onChange={setSelectedRecoveryDays}
                disabled={pending}
            />
            <LegacySubmit
                color={!normalizedEmail ? "secondary" : "accent"}
                title={t("add_trusted_contact")}
                loading={pending}
                disabled={!normalizedEmail || pending}
            />
        </Stack>
    );
};
