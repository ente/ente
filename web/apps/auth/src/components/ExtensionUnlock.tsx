import { AuthShell } from "@/components/AuthShell";
import {
    accountOwner,
    unlockExtensionPopup,
    unwrapPopupKey,
} from "@/services/extension";
import {
    clearAuthCache,
    expireExtensionSession,
    readAuthCache,
} from "@/services/extension-cache";
import {
    getAuthenticatorEntityKey,
    type AuthenticatorEntityKey,
} from "@/services/remote";
import { Stack } from "@mui/material";
import { PasswordForm } from "ente-accounts/components/auth/CredentialsForm";
import { ScreenHeader } from "ente-accounts/components/auth/ScreenHeader";
import { TextLink } from "ente-accounts/components/auth/TextLink";
import { sessionExpiredDialogAttributes } from "ente-accounts/components/utils/dialog";
import {
    getAndClearIsFirstLogin,
    savedIsFirstLogin,
    savedKeyAttributes,
    savedLocalUser,
    saveIsFirstLogin,
    saveKeyAttributes,
    saveOriginalKeyAttributes,
    saveSRPAttributes,
} from "ente-accounts/services/accounts-db";
import { checkSessionValidity } from "ente-accounts/services/session";
import { completePendingSignup } from "ente-accounts/services/srp";
import {
    generateAndSaveInteractiveKeyAttributes,
    type LocalUser,
} from "ente-accounts/services/user";
import { verifyMasterPassword } from "ente-accounts/services/verify-master-password";
import { decryptBox } from "ente-auth-wasm";
import { useBaseContext } from "ente-base/context";
import { isNamedError, namedError } from "ente-base/error";
import { HTTPError, isHTTP401Error } from "ente-base/http";
import log from "ente-base/log";
import { savedAuthToken } from "ente-base/token";
import { useFormik } from "formik";
import { t } from "i18next";

export default function ExtensionUnlock({
    onUnlock,
}: {
    onUnlock: () => void;
}) {
    const { logout, showMiniDialog } = useBaseContext();
    const user = savedLocalUser();

    const form = useFormik({
        initialValues: { password: "" },
        onSubmit: async ({ password }, { setFieldError }) => {
            const passwordError = (message: string) =>
                setFieldError("password", message);
            if (!password) {
                passwordError(t("required"));
                return;
            }
            try {
                await unlockWithPassword(
                    user,
                    password,
                    passwordError,
                    onUnlock,
                );
            } catch (e) {
                if (
                    isHTTP401Error(e) ||
                    isNamedError(e, "session_expired") ||
                    isNamedError(e, "session_invalid") ||
                    (e instanceof Error && e.message.startsWith("HTTP 401 "))
                ) {
                    await expireExtensionSession();
                    showMiniDialog(sessionExpiredDialogAttributes(logout));
                    return;
                }
                log.error("Failed to unlock Auth", e);
                passwordError(t("generic_error_retry"));
            }
        },
    });

    return (
        <AuthShell viewportHeight="auto">
            <Stack sx={{ gap: "12px", overflowWrap: "anywhere" }}>
                <ScreenHeader
                    title={t("auth_welcome_back")}
                    subtitle={user?.email}
                />
                <PasswordForm
                    userEmail={user?.email ?? ""}
                    password={form.values.password}
                    passwordError={form.errors.password}
                    isSubmitting={form.isSubmitting}
                    submitButtonTitle={t("unlock")}
                    onPasswordChange={form.handleChange}
                    onSubmit={form.handleSubmit}
                />
                <TextLink
                    style={{ alignSelf: "center" }}
                    disabled={form.isSubmitting}
                    onClick={() =>
                        showMiniDialog({
                            message: t("logout_message"),
                            kind: "info",
                            continue: {
                                text: t("logout"),
                                color: "critical",
                                action: logout,
                            },
                            buttonDirection: "row",
                        })
                    }
                >
                    {t("logout")}
                </TextLink>
            </Stack>
        </AuthShell>
    );
}

const unlockWithPassword = async (
    user: LocalUser | undefined,
    password: string,
    onPasswordError: (message: string) => void,
    onUnlock: () => void,
) => {
    const ensureSameSession = async () => {
        if (!user?.token || user.token !== (await savedAuthToken()))
            throw namedError(
                "session_expired",
                "Authentication session changed",
            );
        return user;
    };

    const { email, token } = await ensureSameSession();
    const owner = await accountOwner();
    if (!owner) throw namedError("session_expired", "Missing Auth account");
    let wrappedKey: AuthenticatorEntityKey | null;
    let changed: Awaited<ReturnType<typeof validatePopupSession>>;
    let offline = false;
    try {
        wrappedKey = (await getAuthenticatorEntityKey()) ?? null;
        changed = await validatePopupSession();
    } catch (e) {
        if (!isTransientUnlockError(e)) throw e;
        const cached = await readAuthCache(owner);
        if (!cached) throw e;
        wrappedKey = cached.wrappedKey;
        offline = true;
    }
    if (changed) {
        await ensureSameSession();
        await clearAuthCache();
        await ensureSameSession();
        saveKeyAttributes(changed.updatedKeyAttributes);
        saveOriginalKeyAttributes(changed.updatedKeyAttributes);
        saveIsFirstLogin();
        saveSRPAttributes(changed.updatedSRPAttributes);
    }
    const keyAttributes = savedKeyAttributes();
    if (!keyAttributes)
        throw namedError("session_expired", "Missing key attributes");

    const onVerify = async (masterKey: string) => {
        await ensureSameSession();
        if (!offline) await completePendingSignup(email, token);
        const authenticatorKey = await unwrapPopupKey(masterKey, wrappedKey);
        await ensureSameSession();
        if (savedIsFirstLogin()) {
            await generateAndSaveInteractiveKeyAttributes(
                password,
                keyAttributes,
                masterKey,
            );
            getAndClearIsFirstLogin();
        }
        await unlockExtensionPopup(authenticatorKey);
        onUnlock();
    };

    await verifyMasterPassword(
        { decryptBox, keyAttributes, onVerify },
        password,
        onPasswordError,
    );
};

const validatePopupSession = async () => {
    const session = await checkSessionValidity();
    if (session.status === "invalid")
        throw namedError("session_expired", "Invalid session");
    return session.status === "validButPasswordChanged" ? session : undefined;
};

const isTransientUnlockError = (error: unknown) => {
    if (error instanceof HTTPError)
        return error.res.status >= 500 && error.res.status < 600;
    if (
        error instanceof TypeError ||
        isNamedError(error, "AbortError") ||
        isNamedError(error, "TimeoutError")
    )
        return true;
    return (
        error instanceof Error &&
        error.name === "Error" &&
        /^(HTTP 5\d{2} |error sending request|request or response body error)/.test(
            error.message,
        )
    );
};
