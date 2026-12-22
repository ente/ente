import { codeFromURIString, type Code } from "@/services/code";
import { decryptBox, decryptMetadataJSON } from "ente-auth-wasm";
import {
    authenticatedRequestHeaders,
    ensureOk,
    HTTPError,
} from "ente-base/http";
import log from "ente-base/log";
import { apiURL } from "ente-base/origins";
import { ensureString } from "ente-utils/ensure";
import { z } from "zod";
import {
    applyDiffPage,
    AuthenticatorEntityDiffResponse,
    EncryptedEntity,
} from "./diff";

export interface AuthCodesAndTimeOffset {
    codes: Code[];
    timeOffset?: number;
}

export const getAuthenticatorKey = async (masterKey: string) => {
    const remote = await getAuthenticatorEntityKey();
    return remote ? decryptAuthenticatorKey(remote, masterKey) : null;
};

export const getAuthCodesAndTimeOffset = async (
    authenticatorKey: string | null,
): Promise<AuthCodesAndTimeOffset> => {
    if (authenticatorKey === null) return { codes: [] };

    return decryptAuthCodes(authenticatorKey, await authenticatorEntityDiff());
};

export const AuthSnapshot = z.object({
    entities: z.array(EncryptedEntity),
    sinceTime: z.number().int().nonnegative(),
    timeOffset: z.number().optional(),
});

export type AuthSnapshot = z.infer<typeof AuthSnapshot>;

const authenticatorEntityDiffBatchSize = 2500;

export const authenticatorEntityDiff = async (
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
            // The remote timestamp is in epoch microseconds, while Date.now
            // and timeOffset are in epoch milliseconds.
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

export const decryptAuthCodes = async (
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

    const codes = entities
        .map((entity) => {
            try {
                return codeFromURIString(entity.id, ensureString(entity.data));
            } catch (e) {
                log.error(`Failed to parse codeID ${entity.id}`, e);
                return undefined;
            }
        })
        .filter((f) => f !== undefined)
        .filter((f) => !f.codeDisplay?.trashed)
        .sort((a, b) => {
            if (a.codeDisplay?.pinned && !b.codeDisplay?.pinned) return -1;
            if (!a.codeDisplay?.pinned && b.codeDisplay?.pinned) return 1;
            if (a.issuer && b.issuer) {
                return a.issuer.localeCompare(b.issuer);
            }
            if (a.issuer) {
                return -1;
            }
            if (b.issuer) {
                return 1;
            }
            return 0;
        });

    return { codes, timeOffset };
};

export const AuthenticatorEntityKey = z.object({
    encryptedKey: z.string(),
    header: z.string(),
});

export type AuthenticatorEntityKey = z.infer<typeof AuthenticatorEntityKey>;

export const getAuthenticatorEntityKey = async (): Promise<
    AuthenticatorEntityKey | undefined
> => {
    const res = await fetch(await apiURL("/authenticator/key"), {
        headers: await authenticatedRequestHeaders(),
    });
    if (!res.ok) {
        if (res.status == 404) return undefined;
        throw new HTTPError(res);
    }
    return AuthenticatorEntityKey.parse(await res.json());
};

export const decryptAuthenticatorKey = async (
    remote: AuthenticatorEntityKey,
    masterKey: string,
) =>
    decryptBox(
        {
            encryptedData: remote.encryptedKey,
            // Remote calls this field the header, but it really is the nonce.
            nonce: remote.header,
        },
        masterKey,
    );
