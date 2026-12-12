import { useAuthPageConfig } from "ente-accounts/components/auth/AuthPageProvider";
import { RecoverAccountForm } from "ente-accounts/components/auth/RecoveryForm";
import {
    savedKeyAttributes,
    savedPartialLocalUser,
    updateSavedLocalUser,
} from "ente-accounts/services/accounts-db";
import { saveMasterKeyInSessionAndSafeStore } from "ente-accounts/services/prelogin-session";
import { appHomeRoute, stashRedirect } from "ente-accounts/services/redirect";
import type { KeyAttributes } from "ente-accounts/services/user";
import { recoverAccount, sendOTT } from "ente-accounts/services/user";
import type { SingleInputFormProps } from "ente-base/components/SingleInputForm";
import { errorDialogAttributes } from "ente-base/components/utils/dialog";
import { useBaseContext } from "ente-base/context";
import { isNamedError } from "ente-base/error";
import log from "ente-base/log";
import { haveMasterKeyInSession } from "ente-base/session-storage";
import { saveAuthToken } from "ente-base/token";
import { t } from "i18next";
import { useRouter } from "next/router";
import { useCallback, useEffect, useState } from "react";

export interface RecoverAccountPresentationProps {
    onSubmit: SingleInputFormProps["onSubmit"];
    onBack: () => void;
}

const Page: React.FC = () => {
    const { Shell } = useAuthPageConfig();
    const { showMiniDialog } = useBaseContext();

    const [keyAttributes, setKeyAttributes] = useState<
        KeyAttributes | undefined
    >(undefined);

    const router = useRouter();

    useEffect(() => {
        void (async () => {
            const user = savedPartialLocalUser();
            if (!user?.email) {
                await router.replace("/");
                return;
            }

            if (!user.encryptedToken && !user.pqEncryptedToken && !user.token) {
                try {
                    await sendOTT(user.email, undefined);
                } catch (e) {
                    log.error("Could not send email verification code", e);
                    showMiniDialog(
                        errorDialogAttributes(
                            isNamedError(e, "email_code_rate_limited")
                                ? t("email_code_rate_limited")
                                : t("generic_error_retry"),
                        ),
                    );
                    await router.replace("/credentials");
                    return;
                }
                stashRedirect("/recover");
                await router.replace("/verify");
                return;
            }

            const keyAttributes = savedKeyAttributes();
            if (!keyAttributes) {
                await router.replace("/generate");
            } else if (haveMasterKeyInSession()) {
                await router.replace(appHomeRoute);
            } else {
                setKeyAttributes(keyAttributes);
            }
        })();
    }, [router, showMiniDialog]);

    const handleSubmit: SingleInputFormProps["onSubmit"] = useCallback(
        async (recoveryKeyMnemonic: string, setFieldError) => {
            try {
                const { masterKey, token } = await recoverAccount(
                    keyAttributes!,
                    recoveryKeyMnemonic,
                );
                await saveMasterKeyInSessionAndSafeStore(masterKey);
                updateSavedLocalUser({
                    token,
                    encryptedToken: undefined,
                    pqEncryptedToken: undefined,
                });
                await saveAuthToken(token);

                void router.push("/change-password?op=reset");
            } catch (e) {
                log.error("Master key recovery failed", e);
                setFieldError(t("incorrect_recovery_key"));
            }
        },
        [router, keyAttributes],
    );

    return (
        <Shell contentWidth={420}>
            <RecoverAccountForm onSubmit={handleSubmit} onBack={router.back} />
        </Shell>
    );
};

export default Page;
