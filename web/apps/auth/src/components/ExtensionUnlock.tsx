import { AuthShell } from "@/components/AuthShell";
import { saveExtensionUnlock } from "@/services/extension";
import { getAuthenticatorKey } from "@/services/remote";
import { Stack } from "@mui/material";
import { PasswordForm } from "ente-accounts/components/auth/CredentialsForm";
import { ScreenHeader } from "ente-accounts/components/auth/ScreenHeader";
import { TextLink } from "ente-accounts/components/auth/TextLink";
import { sessionExpiredDialogAttributes } from "ente-accounts/components/utils/dialog";
import {
    savedKeyAttributes,
    savedLocalUser,
    saveSRPAttributes,
} from "ente-accounts/services/accounts-db";
import { checkSessionValidity } from "ente-accounts/services/session";
import { generateAndSaveInteractiveKeyAttributes } from "ente-accounts/services/user";
import { verifyMasterPassword } from "ente-accounts/services/verify-master-password";
import { decryptBox } from "ente-auth-wasm";
import { useBaseContext } from "ente-base/context";
import { isHTTP401Error } from "ente-base/http";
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
    const sessionExpired = () =>
        showMiniDialog(sessionExpiredDialogAttributes(logout));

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
                if (!user || user.token !== (await savedAuthToken())) {
                    sessionExpired();
                    return;
                }
                const session = await checkSessionValidity();
                if (session.status === "invalid") {
                    sessionExpired();
                    return;
                }
                const changed = session.status === "validButPasswordChanged";
                const keyAttributes = changed
                    ? session.updatedKeyAttributes
                    : savedKeyAttributes();
                if (!keyAttributes) {
                    sessionExpired();
                    return;
                }
                await verifyMasterPassword(
                    {
                        decryptBox,
                        keyAttributes,
                        onVerify: async (masterKey) => {
                            const key = await getAuthenticatorKey(masterKey);
                            if (user.token !== (await savedAuthToken())) {
                                sessionExpired();
                                return;
                            }
                            if (changed) {
                                await generateAndSaveInteractiveKeyAttributes(
                                    password,
                                    keyAttributes,
                                    masterKey,
                                );
                                saveSRPAttributes(session.updatedSRPAttributes);
                            }
                            await saveExtensionUnlock(key);
                            onUnlock();
                        },
                    },
                    password,
                    passwordError,
                );
            } catch (e) {
                if (isHTTP401Error(e)) {
                    sessionExpired();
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
