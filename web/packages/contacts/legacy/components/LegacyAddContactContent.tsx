import ChevronRightIcon from "@mui/icons-material/ChevronRight";
import SearchIcon from "@mui/icons-material/Search";
import {
    Box,
    InputAdornment,
    Stack,
    TextField,
    Typography,
} from "@mui/material";
import { ensureLocalUser } from "ente-accounts/services/user";
import { useBaseContext } from "ente-base/context";
import { isNamedError } from "ente-base/error";
import { useMemo, useRef, useState } from "react";
import { contactsDisplaySnapshot } from "../..";
import { resolveContactDisplayFromSnapshot } from "../../resolver";
import type {
    LegacyModule,
    LegacyPublicKeys,
    LegacySuggestedUser,
} from "../types";
import { ActionButton } from "./ActionButton";
import { LegacyIdentityRow } from "./LegacyIdentityRow";
import { LegacyRecoveryDayPicker } from "./LegacyRecoveryDayPicker";

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

interface LegacyAddContactContentProps<Session> {
    getSession: () => Promise<Session>;
    legacy: LegacyModule<Session>;
    existingEmails: string[];
    onAdded: () => Promise<void>;
    suggestedUsers: LegacySuggestedUser[];
    variant?: "page" | "sheet";
}

const nonEnteDialogAttributes = (email: string) => ({
    title: "Cannot add trusted contact",
    message: `${email} is not linked to an Ente account yet, so it cannot be used as a trusted contact.`,
});

export const LegacyAddContactContent = <Session,>({
    getSession,
    legacy,
    existingEmails,
    onAdded,
    suggestedUsers,
    variant = "page",
}: LegacyAddContactContentProps<Session>) => {
    const { showMiniDialog, onGenericError } = useBaseContext();
    const currentUser = ensureLocalUser();
    const [email, setEmail] = useState("");
    const [selectedRecoveryDays, setSelectedRecoveryDays] = useState(14);
    const recipientKeys = useRef(new Map<string, LegacyPublicKeys>());
    const snapshot = contactsDisplaySnapshot();

    const normalizedExistingEmails = useMemo(
        () =>
            new Set(existingEmails.map((value) => value.trim().toLowerCase())),
        [existingEmails],
    );

    const filteredSuggestions = useMemo(() => {
        const normalizedQuery = email.trim().toLowerCase();
        const byEmail = new Map<string, LegacySuggestedUser>();
        for (const user of suggestedUsers) {
            const normalizedEmail = user.email.trim().toLowerCase();
            const resolvedDisplay = resolveContactDisplayFromSnapshot(
                snapshot,
                { email: user.email, userID: user.id },
            );
            const normalizedName = resolvedDisplay.primaryLabel
                .trim()
                .toLowerCase();
            if (
                !normalizedEmail ||
                normalizedEmail === currentUser.email.toLowerCase() ||
                normalizedExistingEmails.has(normalizedEmail)
            ) {
                continue;
            }
            if (
                normalizedQuery &&
                !normalizedEmail.includes(normalizedQuery) &&
                !normalizedName.includes(normalizedQuery)
            ) {
                continue;
            }
            byEmail.set(normalizedEmail, user);
        }
        return [...byEmail.values()].sort((a, b) =>
            a.email.localeCompare(b.email, undefined, { sensitivity: "base" }),
        );
    }, [
        currentUser.email,
        email,
        normalizedExistingEmails,
        snapshot,
        suggestedUsers,
    ]);

    const normalizedEmail = email.trim().toLowerCase();

    const recipientKey = async (email: string) => {
        const keys = recipientKeys.current;
        const existing = keys.get(email);
        if (existing) return existing;
        const key = await legacy.publicKeys(await getSession(), email);
        if (key && !keys.has(email)) keys.set(email, key);
        return keys.get(email);
    };

    const handleVerify = async () => {
        if (!normalizedEmail || !EMAIL_PATTERN.test(normalizedEmail)) {
            showMiniDialog({
                title: "Invalid email",
                message: "Enter a valid email address before verifying its ID.",
            });
            return;
        }
        try {
            const key = await recipientKey(normalizedEmail);
            if (!key) {
                showMiniDialog({
                    title: "Verification ID unavailable",
                    message:
                        "That email is not linked to an Ente account yet, so there is no public key to verify.",
                });
                return;
            }
            const verificationID = await legacy.verificationID(
                key.publicKey,
                key.pqPublicKey,
            );
            const classicalVerificationID =
                key.pqPublicKey && (await legacy.verificationID(key.publicKey));
            showMiniDialog({
                title: `Verification ID for ${normalizedEmail}`,
                message: (
                    <Box
                        sx={{ whiteSpace: "pre-wrap", wordBreak: "break-word" }}
                    >
                        {verificationID}
                        {classicalVerificationID && (
                            <Typography
                                variant="small"
                                sx={{ color: "text.muted", mt: 2 }}
                            >
                                On older apps: {classicalVerificationID}
                            </Typography>
                        )}
                    </Box>
                ),
            });
        } catch (error) {
            onGenericError(error);
        }
    };

    const handleAdd = () => {
        if (!normalizedEmail) {
            return;
        }
        if (!EMAIL_PATTERN.test(normalizedEmail)) {
            showMiniDialog({
                title: "Invalid email",
                message:
                    "Enter a valid email address for your trusted contact.",
            });
            return;
        }
        if (normalizedEmail === currentUser.email.toLowerCase()) {
            showMiniDialog({
                title: "Invalid trusted contact",
                message:
                    "You cannot add your own account as a trusted contact.",
            });
            return;
        }
        if (normalizedExistingEmails.has(normalizedEmail)) {
            showMiniDialog({
                title: "Already added",
                message: "That email is already present in your Legacy setup.",
            });
            return;
        }

        void (async () => {
            try {
                const key = await recipientKey(normalizedEmail);
                if (!key) {
                    showMiniDialog(nonEnteDialogAttributes(normalizedEmail));
                    return;
                }

                showMiniDialog({
                    title: "Add trusted contact?",
                    message: (
                        <Stack sx={{ gap: 2 }}>
                            <LegacyIdentityRow email={normalizedEmail} />
                            <Typography
                                variant="small"
                                sx={{ color: "text.muted", lineHeight: "20px" }}
                            >
                                Ente will wait{" "}
                                <Box
                                    component="span"
                                    sx={{ color: "text.base", fontWeight: 600 }}
                                >
                                    {selectedRecoveryDays} days
                                </Box>{" "}
                                before {normalizedEmail} can recover your
                                account.
                            </Typography>
                        </Stack>
                    ),
                    continue: {
                        text: "Add trusted contact",
                        action: async () => {
                            try {
                                await legacy.addContact(
                                    await getSession(),
                                    normalizedEmail,
                                    key,
                                    selectedRecoveryDays,
                                );
                            } catch (error) {
                                if (
                                    isNamedError(error, "contact_not_on_ente")
                                ) {
                                    setTimeout(() => {
                                        showMiniDialog(
                                            nonEnteDialogAttributes(
                                                normalizedEmail,
                                            ),
                                        );
                                    }, 0);
                                    return;
                                }
                                throw error;
                            }
                            await onAdded();
                        },
                    },
                });
            } catch (error) {
                onGenericError(error);
            }
        })();
    };

    const isSheet = variant === "sheet";

    return (
        <Stack sx={{ gap: 3, ...(isSheet ? {} : { px: 2, pb: 2 }) }}>
            {!isSheet && (
                <Stack sx={{ gap: 1 }}>
                    <Typography variant="h4">Add trusted contact</Typography>
                    <Typography
                        variant="small"
                        sx={{ color: "text.muted", lineHeight: "20px" }}
                    >
                        Search an email, verify the identity if needed, and
                        choose how long recovery should wait.
                    </Typography>
                </Stack>
            )}

            <Stack
                sx={{
                    gap: 3,
                    ...(isSheet
                        ? {}
                        : {
                              p: 2,
                              borderRadius: "20px",
                              backgroundColor: "backdrop.base",
                          }),
                }}
            >
                <Stack sx={{ gap: 1 }}>
                    <Typography
                        component="label"
                        htmlFor="legacy-add-contact-email"
                        variant="small"
                        sx={{ lineHeight: "20px", width: "fit-content" }}
                    >
                        Email
                    </Typography>
                    <TextField
                        autoFocus
                        fullWidth
                        variant="outlined"
                        margin="none"
                        size="small"
                        type="email"
                        value={email}
                        onChange={(event) => setEmail(event.target.value)}
                        placeholder="Enter email"
                        sx={{
                            "& .MuiOutlinedInput-root": {
                                height: 52,
                                px: 2,
                                borderRadius: "16px",
                                backgroundColor: "background.paper",
                                fontSize: 14,
                                lineHeight: "20px",
                                fontWeight: 500,
                            },
                            "& .MuiOutlinedInput-input": {
                                p: 0,
                                height: "100%",
                            },
                            "& .MuiOutlinedInput-notchedOutline": {
                                borderColor: "stroke.fainter",
                            },
                            "& .MuiOutlinedInput-root:hover .MuiOutlinedInput-notchedOutline":
                                { borderColor: "stroke.fainter" },
                            "& .MuiOutlinedInput-root.Mui-focused .MuiOutlinedInput-notchedOutline":
                                { borderWidth: 1, borderColor: "stroke.muted" },
                            "& .MuiInputBase-input::placeholder": {
                                color: "text.faint",
                                opacity: 1,
                            },
                        }}
                        slotProps={{
                            htmlInput: { id: "legacy-add-contact-email" },
                            input: {
                                startAdornment: (
                                    <InputAdornment position="start">
                                        <SearchIcon
                                            sx={{
                                                color: "accent.main",
                                                fontSize: 20,
                                            }}
                                        />
                                    </InputAdornment>
                                ),
                            },
                        }}
                    />
                </Stack>

                {!!filteredSuggestions.length && (
                    <Stack sx={{ gap: 1 }}>
                        <Typography
                            variant="body"
                            sx={{ fontWeight: 600, px: 1, py: 0.75 }}
                        >
                            Choose from an existing contact
                        </Typography>
                        <Stack
                            sx={{
                                gap: 1,
                                maxHeight: 260,
                                overflowY: "auto",
                                scrollbarWidth: "thin",
                            }}
                        >
                            {filteredSuggestions.map((user) => (
                                <LegacyIdentityRow
                                    key={`${user.id ?? "email"}:${user.email}`}
                                    email={user.email}
                                    userID={user.id}
                                    selected={
                                        normalizedEmail ===
                                        user.email.trim().toLowerCase()
                                    }
                                    onClick={() => setEmail(user.email)}
                                    sx={{ bgcolor: "background.paper" }}
                                />
                            ))}
                        </Stack>
                    </Stack>
                )}

                {!!email.trim() &&
                    !filteredSuggestions.length &&
                    EMAIL_PATTERN.test(normalizedEmail) && (
                        <Typography
                            variant="mini"
                            sx={{
                                color: "text.muted",
                                lineHeight: "16px",
                                px: 1,
                            }}
                        >
                            No existing contact matched. You can still add this
                            email directly.
                        </Typography>
                    )}

                <Stack sx={{ gap: 1 }}>
                    <Typography
                        variant="body"
                        sx={{ fontWeight: 600, px: 1, py: 0.75 }}
                    >
                        Choose a recovery time
                    </Typography>
                    <LegacyRecoveryDayPicker
                        selectedDays={selectedRecoveryDays}
                        onChange={setSelectedRecoveryDays}
                        sx={{
                            "& .MuiToggleButton-root": {
                                backgroundColor: "background.paper",
                            },
                        }}
                    />
                </Stack>

                <Stack>
                    <ActionButton
                        fullWidth
                        buttonType="primary"
                        onClick={handleAdd}
                        disabled={!email.trim()}
                    >
                        Add trusted contact
                    </ActionButton>

                    <ActionButton
                        buttonType="link"
                        onClick={() => void handleVerify()}
                        disabled={!email.trim()}
                        sx={{ alignSelf: "center", p: "12px 8px" }}
                        endIcon={<ChevronRightIcon sx={{ fontSize: 16 }} />}
                    >
                        Verify
                    </ActionButton>
                </Stack>
            </Stack>
        </Stack>
    );
};
