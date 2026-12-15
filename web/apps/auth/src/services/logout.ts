import { accountLogout } from "ente-accounts/services/logout";
import { isExtension } from "ente-base/app";
import log from "ente-base/log";
import { clearAuthenticatedSession } from "./authenticated-session";
import {
    clearExtensionUnlock,
    isExtensionPopup,
    setExtensionLogoutPending,
} from "./extension";

export const authLogout = async () => {
    clearAuthenticatedSession();
    if (isExtensionPopup())
        await setExtensionLogoutPending(true).catch((error: unknown) =>
            log.error("Failed to mark extension logout", error),
        );
    if (isExtension)
        await clearExtensionUnlock().catch((error: unknown) =>
            log.error("Failed to clear the extension unlock", error),
        );
    await accountLogout();
    if (isExtension) await setExtensionLogoutPending(false);
    if (isExtensionPopup()) {
        window.location.reload();
        return;
    }
    window.location.replace(isExtension ? "/index.html" : "/");
};
