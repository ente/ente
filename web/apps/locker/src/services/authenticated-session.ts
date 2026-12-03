import { createAuthenticatedSessionCache } from "ente-accounts/services/authenticated-session";
import { loadPqKey, openSession, requestPqKey } from "ente-locker-wasm";
import { masterKeyFromSession } from "./account-keys";

const sessions = createAuthenticatedSessionCache(
    openSession,
    masterKeyFromSession,
    undefined,
    { load: loadPqKey, request: requestPqKey },
);

export const openAuthenticatedSession = sessions.open;
export const ensureAuthenticatedSession = sessions.ensure;
export const ensureAuthenticatedSessionForSync = sessions.ensureForSync;
export const clearAuthenticatedSession = sessions.clear;
