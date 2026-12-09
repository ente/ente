import { clientPackageName, desktopAppVersion, isDesktop } from "ente-base/app";
import { apiOrigin } from "ente-base/origins";
import { savedAuthToken } from "ente-base/token";
import { saveKeyAttributes } from "./accounts-db";
import {
    ensureLocalUser,
    ensureSavedKeyAttributes,
    type KeyAttributes,
} from "./user";

interface Session {
    free(): void;
    updateAuthToken(authToken: string): void;
    readonly acceptsPq: boolean;
}

interface SessionInput {
    baseUrl: string;
    authToken: string;
    userID: number;
    masterKeyB64: string;
    keyAttributes: KeyAttributes;
    clientPackage: string;
    clientVersion: string | undefined;
}

export const createAuthenticatedSessionCache = <T extends Session>(
    openSession: (input: SessionInput) => Promise<T>,
    masterKeyFromSession: () => Promise<string | undefined>,
    onOpen?: (session: T) => void,
    requestPqKey?: (session: T) => Promise<KeyAttributes["pqKeyAttributes"]>,
) => {
    let current:
        | { key: string; opening: Promise<T>; withPqKey?: Promise<T> }
        | undefined;
    let generation = 0;

    const open = async (
        userID: number,
        authToken: string,
        masterKeyB64?: string,
        withPqKey = false,
    ): Promise<T> => {
        const startedGeneration = generation;
        const baseUrl = await apiOrigin();
        if (startedGeneration !== generation) {
            throw new Error("Authenticated session was cleared");
        }
        const key = `${baseUrl}:${userID}`;
        if (current?.key !== key) {
            const opening = (async () => {
                const keyAttributes = ensureSavedKeyAttributes();
                const masterKey =
                    masterKeyB64 ?? (await masterKeyFromSession());
                if (startedGeneration !== generation) {
                    throw new Error("Authenticated session was cleared");
                }
                if (!masterKey) throw new Error("Missing current master key");
                return openSession({
                    baseUrl,
                    authToken,
                    userID,
                    masterKeyB64: masterKey,
                    keyAttributes,
                    clientPackage: clientPackageName,
                    clientVersion: isDesktop ? desktopAppVersion : undefined,
                });
            })()
                .then((session) => {
                    if (current?.opening !== opening) {
                        session.free();
                        throw new Error("Authenticated session was cleared");
                    }
                    onOpen?.(session);
                    return session;
                })
                .catch((error: unknown) => {
                    if (current?.opening === opening) current = undefined;
                    throw error;
                });
            current = { key, opening };
        }

        const entry = current;
        const session = await entry.opening;
        if (current !== entry) {
            throw new Error("Authenticated session was cleared");
        }
        session.updateAuthToken(authToken);
        if (!withPqKey || !requestPqKey || session.acceptsPq) return session;
        entry.withPqKey ??= (async () => {
            const pqKeyAttributes = await requestPqKey(session);
            if (current !== entry || ensureLocalUser().id !== userID) {
                throw new Error("Authenticated session was cleared");
            }
            if (!pqKeyAttributes) return session;
            saveKeyAttributes({
                ...ensureSavedKeyAttributes(),
                pqKeyAttributes,
            });
            current = undefined;
            return ensure();
        })().catch((error: unknown) => {
            entry.withPqKey = undefined;
            throw error;
        });
        return entry.withPqKey;
    };

    const ensure = async (withPqKey = false) => {
        const startedGeneration = generation;
        const userID = ensureLocalUser().id;
        const authToken = await savedAuthToken();
        if (startedGeneration !== generation) {
            throw new Error("Authenticated session was cleared");
        }
        if (!authToken) throw new Error("Missing auth token");
        return open(userID, authToken, undefined, withPqKey);
    };

    return {
        open,
        ensure: () => ensure(),
        ensureWithPqKey: () => ensure(true),
        clear: () => {
            generation++;
            // In-flight calls may still borrow the handle; wasm-bindgen finalizes it.
            current = undefined;
        },
    };
};
