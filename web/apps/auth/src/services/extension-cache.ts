import { logoutClearStateAgain } from "ente-accounts/services/logout";
import { decryptMetadataJSON } from "ente-auth-wasm";
import {
    authenticatedRequestHeaders,
    ensureOk,
    isHTTP401Error,
} from "ente-base/http";
import log from "ente-base/log";
import { apiURL } from "ente-base/origins";
import { z } from "zod";
import {
    clearExtensionUnlock,
    extensionSession,
    extensionStorage,
    isExtensionLogoutPending,
    setExtensionLogoutPending,
    withSignInLock,
    type PopupSession,
} from "./extension";
import { applyDiffPage, EncryptedEntity } from "./extension-diff";
import {
    authCodesFromEntities,
    authenticatorEntityDiffBatchSize,
    AuthenticatorEntityDiffResponse,
    AuthenticatorEntityKey,
    getAuthenticatorEntityKey,
    type AuthCodesAndTimeOffset,
} from "./remote";

const AuthSnapshot = z.object({
    entities: z.array(EncryptedEntity),
    sinceTime: z.number().int().nonnegative(),
    timeOffset: z.number().optional(),
});

type AuthSnapshot = z.infer<typeof AuthSnapshot>;

const Cache = AuthSnapshot.extend({
    owner: z.string(),
    wrappedKey: AuthenticatorEntityKey.nullable(),
});

export const clearAuthCache = () =>
    extensionStorage().local.remove("authCache");

export const expireExtensionSession = () =>
    setExtensionLogoutPending(true)
        .finally(clearExtensionUnlock)
        .catch(async (e: unknown) => {
            log.error("Failed to mark Auth session expired", e);
            await logoutClearStateAgain();
            await clearAuthCache().catch((error: unknown) =>
                log.error("Failed to clear expired Auth cache", error),
            );
        });

export const readAuthCache = async (owner: string) => {
    const { authCache } = await extensionStorage().local.get("authCache");
    if (!authCache) return;
    const parsed = Cache.safeParse(authCache);
    if (parsed.success && parsed.data.owner === owner) return parsed.data;
    await clearAuthCache();
    return undefined;
};

type PopupResult = AuthCodesAndTimeOffset | "login" | "unlock";
interface CachedCodes {
    snapshot: AuthSnapshot;
    result: AuthCodesAndTimeOffset;
}

const syncCooldownMs = 3 * 60 * 1000;
const timeOffsetWriteThresholdMs = 1000;

export const popupCodes = async (
    showCached: (result: AuthCodesAndTimeOffset) => void,
): Promise<PopupResult> => {
    const session = await extensionSession();
    if (typeof session === "string") return session;
    const cached = await readCachedCodes(session);
    if (cached) {
        const age = Date.now() - (session.syncedAt ?? 0);
        if (session.syncedAt && age >= 0 && age < syncCooldownMs)
            return cached.result;
        showCached(cached.result);
    }

    return navigator.locks.request("auth-sync", async () => {
        const current = await currentSession(session.id);
        if (typeof current === "string") return current;
        if (current.syncedAt !== session.syncedAt) {
            const fresh = await readCachedCodes(current);
            if (fresh) return fresh.result;
        }
        return syncPopupCodes(current, cached);
    });
};

const readCachedCodes = async ({
    owner,
    authenticatorKey: { key, wrappedKey },
}: PopupSession): Promise<CachedCodes | undefined> => {
    const snapshot = await readAuthCache(owner);
    if (!snapshot) return;
    if (!sameKey(snapshot.wrappedKey, wrappedKey)) {
        await clearAuthCache();
        return;
    }
    try {
        const result = key
            ? await decryptAuthCodes(key, snapshot)
            : { codes: [] };
        return { snapshot, result };
    } catch (e) {
        log.warn("Could not decrypt saved Auth codes", e);
        return undefined;
    }
};

const currentSession = async (id: string) => {
    const current = await extensionSession();
    if (typeof current === "string") return current;
    if (current.id !== id || (await isExtensionLogoutPending()))
        return "unlock" as const;
    return current;
};

const syncPopupCodes = async (
    { id, authenticatorKey: { key } }: PopupSession,
    cached?: CachedCodes,
): Promise<PopupResult> => {
    let snapshot: AuthSnapshot;
    let result: AuthCodesAndTimeOffset;
    try {
        if (!key) {
            if (await getAuthenticatorEntityKey()) {
                const current = await currentSession(id);
                if (typeof current === "string") return current;
                await clearAuthCache();
                await clearExtensionUnlock();
                return "unlock";
            }
            snapshot = cached?.snapshot ?? { entities: [], sinceTime: 0 };
            result = { codes: [] };
        } else {
            snapshot = await authenticatorEntityDiff(cached?.snapshot);
            result =
                cached?.snapshot.sinceTime === snapshot.sinceTime
                    ? {
                          codes: cached.result.codes,
                          timeOffset: snapshot.timeOffset,
                      }
                    : await decryptAuthCodes(key, snapshot);
        }
    } catch (e) {
        const current = await currentSession(id);
        if (typeof current === "string") return current;
        if (isHTTP401Error(e)) {
            await expireExtensionSession();
            throw e;
        }
        if (!cached) throw e;
        log.warn("Could not sync Auth codes", e);
        return cached.result;
    }

    return withSignInLock(async (): Promise<PopupResult> => {
        const active = await currentSession(id);
        if (typeof active === "string") return active;
        const { local, session } = extensionStorage();
        if (
            snapshot.sinceTime !== cached?.snapshot.sinceTime ||
            Math.abs(
                (snapshot.timeOffset ?? 0) - (cached.snapshot.timeOffset ?? 0),
            ) >= timeOffsetWriteThresholdMs
        ) {
            const {
                owner,
                authenticatorKey: { wrappedKey },
            } = active;
            try {
                await local.set({
                    authCache: { owner, wrappedKey, ...snapshot },
                });
            } catch (e) {
                log.warn("Could not save Auth codes", e);
                return result;
            }
        }
        await session.set({ authSession: { ...active, syncedAt: Date.now() } });
        return result;
    });
};

const sameKey = (
    a: AuthenticatorEntityKey | null,
    b: AuthenticatorEntityKey | null,
) => a?.encryptedKey === b?.encryptedKey && a?.header === b?.header;

const authenticatorEntityDiff = async (
    previous?: AuthSnapshot,
): Promise<AuthSnapshot> => {
    let entities = new Map(previous?.entities.map((e) => [e.id, e]));
    let sinceTime = previous?.sinceTime ?? 0;
    let timeOffset = previous?.timeOffset;

    while (true) {
        const res = await fetch(
            await apiURL("/authenticator/entity/diff", {
                sinceTime,
                limit: authenticatorEntityDiffBatchSize,
            }),
            { headers: await authenticatedRequestHeaders() },
        );
        ensureOk(res);

        const { diff, timestamp } = AuthenticatorEntityDiffResponse.parse(
            await res.json(),
        );

        if (timestamp) {
            timeOffset = Math.floor(timestamp / 1e3) - Date.now();
        }

        const page = applyDiffPage(
            entities,
            diff,
            sinceTime,
            authenticatorEntityDiffBatchSize,
        );
        entities = page.entities;
        sinceTime = page.nextCursor;
        if (!page.hasMore) break;
    }
    return { entities: [...entities.values()], sinceTime, timeOffset };
};

const decryptAuthCodes = async (
    key: string,
    { entities: encrypted, timeOffset }: AuthSnapshot,
): Promise<AuthCodesAndTimeOffset> => {
    const entities = await Promise.all(
        encrypted.map(async ({ id, encryptedData, header }) => ({
            id,
            data: await decryptMetadataJSON(
                { encryptedData, decryptionHeader: header },
                key,
            ),
        })),
    );

    return authCodesFromEntities({ entities, timeOffset });
};
