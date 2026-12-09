import { createAuthenticatedSessionCache } from "ente-accounts/services/authenticated-session";
import { openSession, requestPqKey } from "ente-locker-wasm";
import { masterKeyFromSession } from "./account-keys";

const sessions = createAuthenticatedSessionCache(
    openSession,
    masterKeyFromSession,
    undefined,
    requestPqKey,
);

export const openAuthenticatedSession = sessions.open;
export const ensureAuthenticatedSession = sessions.ensure;
export const ensureAuthenticatedSessionWithPqKey = sessions.ensureWithPqKey;
export const clearAuthenticatedSession = sessions.clear;
