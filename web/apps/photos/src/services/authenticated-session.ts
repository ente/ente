import { createAuthenticatedSessionCache } from "ente-accounts/services/authenticated-session";
import { masterKeyFromSession } from "ente-new/photos/services/account-keys";
import {
    bindCollectionSession,
    unbindCollectionSession,
} from "ente-new/photos/services/collection";
import { openSession, requestPqKey } from "ente-photos-wasm";

const sessions = createAuthenticatedSessionCache(
    openSession,
    masterKeyFromSession,
    bindCollectionSession,
    requestPqKey,
);

export const openAuthenticatedSession = sessions.open;
export const ensureAuthenticatedSession = sessions.ensure;
export const ensureAuthenticatedSessionWithPqKey = sessions.ensureWithPqKey;

export const clearAuthenticatedSession = () => {
    sessions.clear();
    unbindCollectionSession();
};
