import { fromB64 } from "ente-base/crypto";
import { authenticatedRequestHeaders, ensureOk } from "ente-base/http";
import {
    clearJoinAlbumContext,
    getJoinAlbumContext,
} from "ente-base/join-album";
import log from "ente-base/log";
import { apiURL } from "ente-base/origins";
import {
    sealCollectionKeyForSelf,
    type SealedCollectionKey,
} from "ente-photos-wasm";
import { ensureAuthenticatedSessionWithPqKey } from "./authenticated-session";

// libsodium secretbox keys are 32 bytes.
const collectionKeyBytes = 32;

const joinPublicAlbum = async (
    accessToken: string,
    collectionID: number,
    sealedKey: SealedCollectionKey,
    accessTokenJWT?: string,
): Promise<void> => {
    const authHeaders = await authenticatedRequestHeaders();
    const url = await apiURL("/collections/join-link");

    const headers = {
        "Content-Type": "application/json",
        ...authHeaders,
        "X-Auth-Access-Token": accessToken,
        ...(accessTokenJWT && { "X-Auth-Access-Token-JWT": accessTokenJWT }),
    };

    const response = await fetch(url, {
        method: "POST",
        headers,
        body: JSON.stringify({ collectionID, ...sealedKey }),
    });

    ensureOk(response);
};

export const processPendingAlbumJoin = async (): Promise<number | null> => {
    const context = getJoinAlbumContext();

    if (!context) {
        return null;
    }

    try {
        const collectionID = context.collectionID;

        const collectionKeyBytes_ = await fromB64(context.collectionKey);
        if (collectionKeyBytes_.length !== collectionKeyBytes) {
            log.warn("Invalid collection key length in join album context");
            clearJoinAlbumContext();
            return null;
        }

        const sealedKey = await sealCollectionKeyForSelf(
            await ensureAuthenticatedSessionWithPqKey(),
            collectionID,
            context.collectionKey,
        );

        await joinPublicAlbum(
            context.accessToken,
            collectionID,
            sealedKey,
            context.accessTokenJWT,
        );

        clearJoinAlbumContext();

        return collectionID;
    } catch (error) {
        // Do not retry a failed join on every login.
        clearJoinAlbumContext();
        log.error("Failed to process pending album join", {
            collectionID: context.collectionID,
            error,
        });
        throw error;
    }
};
