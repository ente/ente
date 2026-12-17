import {
    savedKeyAttributes,
    savedPartialLocalUser,
} from "ente-accounts/services/accounts-db";
import { accountLogout } from "ente-accounts/services/logout";
import { isExtension } from "ente-base/app";
import { authenticatedRequestHeaders, ensureOk } from "ente-base/http";
import log from "ente-base/log";
import { apiURL } from "ente-base/origins";
import { removeAuthToken, savedAuthToken } from "ente-base/token";
import { clearAuthenticatedSession } from "./authenticated-session";
import {
    clearExtensionUnlock,
    isExtensionPopup,
    setExtensionLogoutPending,
} from "./extension";
import { clearAuthCache } from "./extension-cache";

export const authLogout = async () => {
    clearAuthenticatedSession();
    try {
        if (isExtension)
            await setExtensionLogoutPending(true)
                .finally(clearExtensionUnlock)
                .finally(clearAuthCache)
                .finally(startExtensionLogout);
    } finally {
        await accountLogout();
    }
    if (isExtension) {
        if (
            (await savedAuthToken()) ||
            savedPartialLocalUser() ||
            savedKeyAttributes()
        )
            throw new Error("Extension logout did not clear the saved account");
        await setExtensionLogoutPending(false);
    }
    if (isExtensionPopup()) {
        window.location.reload();
        return;
    }
    window.location.replace(isExtension ? "/index.html" : "/");
};

const startExtensionLogout = async () => {
    if (!(await savedAuthToken())) return;
    try {
        void fetch(await apiURL("/users/logout"), {
            method: "POST",
            headers: await authenticatedRequestHeaders(),
            keepalive: true,
        })
            .then((res) => {
                if (res.status !== 401) ensureOk(res);
            })
            .catch((e: unknown) => log.error("Remote logout failed", e));
    } finally {
        await removeAuthToken();
    }
};
