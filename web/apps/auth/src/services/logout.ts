import { accountLogout } from "ente-accounts/services/logout";
import { isExtension } from "ente-base/app";
import log from "ente-base/log";
import { savedAuthToken } from "ente-base/token";
import { clearAuthenticatedSession } from "./authenticated-session";
import {
    clearExtensionUnlock,
    isExtensionPopup,
    setExtensionLogoutPending,
} from "./extension";

export const authLogout = async () => {
    clearAuthenticatedSession();
    if (isExtension)
        await setExtensionLogoutPending(true).catch((error: unknown) =>
            log.error("Failed to mark extension logout", error),
        );
    try {
        if (isExtension) await clearExtensionUnlock();
    } finally {
        await accountLogout();
    }
    if (isExtension) {
        if (await savedAuthToken())
            throw new Error("Extension logout did not clear the saved token");
        await setExtensionLogoutPending(false);
    }
    if (isExtensionPopup()) {
        window.location.reload();
        return;
    }
    window.location.replace(isExtension ? "/index.html" : "/");
};
