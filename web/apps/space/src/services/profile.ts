import { savedPartialLocalUser } from "ente-accounts/services/accounts-db";
import { clientPackageName, desktopAppVersion, isDesktop } from "ente-base/app";
import { isNamedError } from "ente-base/error";
import log from "ente-base/log";
import { apiOrigin, apiURL } from "ente-base/origins";
import {
    openSpaceAccountContext,
    type DecryptedSpaceProfile,
    type ProfileAvatarResponse,
    type SpaceAccountCtxHandle,
    type SpaceKeyResponse,
    type UpdateSpaceProfileResponse,
} from "ente-space-wasm";
import type {
    SetupProfile,
    SetupProfileInput,
} from "screens/SetupProfileScreen";
import {
    cachedSpaceMediaBlobURL,
    cachedSpaceMediaBlobURLIfPresent,
    rememberCachedSpaceMediaBlobURL,
    spaceProfileMediaCacheKey,
} from "services/media-cache";
import {
    restoreSpaceBrowserSessionIfNeeded,
    savedSpaceOwnedSpaces,
    savedSpaceProfileAvatar,
    savedSpaceSessionToken,
    saveSpaceOwnedSpaces,
    saveSpaceProfileAvatar,
} from "services/persistent-session";
import { spaceRootKeyFromSpaceSession } from "services/secure-session-storage";

const usernamePattern = /^[a-z0-9][a-z0-9._]*$/;
const minUsernameLength = 4;
const maxUsernameLength = 30;

type SpaceAvatar = Pick<ProfileAvatarResponse, "objectID" | "keyVersion">;

type SpaceCover = SpaceAvatar;

export type UsernameAvailability = "available" | "taken";

export const normalizeSpaceUsername = (username: string) =>
    username.trim().toLowerCase();

export const spaceUsernameValidationError = (username: string) => {
    const normalized = normalizeSpaceUsername(username);
    if (normalized.length < minUsernameLength) {
        return "Username must be at least 4 characters.";
    }
    if (normalized.length > maxUsernameLength) {
        return "Username must be 30 characters or less.";
    }
    if (!usernamePattern.test(normalized)) {
        return "Use lowercase letters, numbers, dots, or underscores.";
    }
    if (normalized.startsWith("ente")) {
        return "This username is reserved.";
    }
    return undefined;
};

const spaceProfilePayloadFor = (profile: SetupProfileInput) =>
    JSON.stringify({
        displayName: profile.fullName.trim(),
        fullName: profile.fullName.trim(),
        username: normalizeSpaceUsername(profile.username),
    });

export const isSpaceSessionUnauthorized = (error: unknown) =>
    isNamedError(error, "session_unauthorized");

const defaultOwnedSpace = (spaces: SpaceKeyResponse[]) => spaces[0];

const currentSpaceContextConfig = async () => {
    const sessionRestore = restoreSpaceBrowserSessionIfNeeded();
    const [, baseUrl] = await Promise.all([sessionRestore, apiOrigin()]);
    const spaceRootKeyB64 = spaceRootKeyFromSpaceSession();
    const user = savedPartialLocalUser();
    const spaceSessionToken = savedSpaceSessionToken();

    if (!spaceRootKeyB64 || !user?.id || !spaceSessionToken) {
        return undefined;
    }
    return {
        cacheKey: [user.id, baseUrl, spaceSessionToken].join(":"),
        input: {
            baseUrl,
            clientPackage: clientPackageName,
            clientVersion: isDesktop ? desktopAppVersion : undefined,
            ownedSpaces: savedSpaceOwnedSpaces(),
            spaceRootKeyB64,
            spaceSessionToken,
        },
    };
};

let currentSpaceContext:
    { cacheKey: string; ctx: SpaceAccountCtxHandle } | undefined;
let pendingCurrentSpaceContext:
    { cacheKey: string; promise: Promise<SpaceAccountCtxHandle> } | undefined;
let currentOwnedSpace:
    { cacheKey: string; space: SpaceKeyResponse } | undefined;
let pendingCurrentOwnedSpace:
    | { cacheKey: string; promise: Promise<SpaceKeyResponse | undefined> }
    | undefined;
let currentSpaceProfile:
    { cacheKey: string; profile: SetupProfile | null } | undefined;
let pendingCurrentSpaceProfile:
    { cacheKey: string; promise: Promise<SetupProfile | null> } | undefined;
let currentSpaceContextGeneration = 0;

const cloneSetupProfile = (profile: SetupProfile | null) =>
    profile ? { ...profile } : null;

const cloneOwnedSpace = (space: SpaceKeyResponse | undefined) =>
    space ? { ...space } : undefined;

const openCurrentSpaceContext = async () => {
    const config = await currentSpaceContextConfig();
    if (!config) return undefined;

    return await openSpaceAccountContext(config.input);
};

export const clearCurrentSpaceContext = () => {
    const cached = currentSpaceContext;
    currentSpaceContextGeneration += 1;
    currentSpaceContext = undefined;
    pendingCurrentSpaceContext = undefined;
    currentOwnedSpace = undefined;
    pendingCurrentOwnedSpace = undefined;
    currentSpaceProfile = undefined;
    pendingCurrentSpaceProfile = undefined;
    cached?.ctx.free();
};

export const ensureCurrentSpaceContext = async () => {
    const config = await currentSpaceContextConfig();
    if (!config) throw new Error("Please sign in again.");

    if (currentSpaceContext?.cacheKey == config.cacheKey) {
        return currentSpaceContext.ctx;
    }

    if (currentSpaceContext) {
        clearCurrentSpaceContext();
    }

    if (pendingCurrentSpaceContext?.cacheKey == config.cacheKey) {
        return await pendingCurrentSpaceContext.promise;
    }

    const generation = currentSpaceContextGeneration;
    const promise = openSpaceAccountContext(config.input)
        .then(async (ctx) => {
            await ctx
                .upgradeSpaceKeys()
                .catch((error: unknown) =>
                    log.error("Failed to upgrade Space keys", error),
                );
            if (
                currentSpaceContextGeneration != generation ||
                pendingCurrentSpaceContext?.cacheKey != config.cacheKey
            ) {
                ctx.free();
                throw new Error("Space context changed.");
            }
            currentSpaceContext = { cacheKey: config.cacheKey, ctx };
            pendingCurrentSpaceContext = undefined;
            return ctx;
        })
        .catch((error: unknown) => {
            if (pendingCurrentSpaceContext?.cacheKey == config.cacheKey) {
                pendingCurrentSpaceContext = undefined;
            }
            throw error;
        });

    pendingCurrentSpaceContext = { cacheKey: config.cacheKey, promise };
    return await promise;
};

export const releaseCurrentSpaceContext: (
    ctx: SpaceAccountCtxHandle,
) => void = () => {
    // Shared context is freed by clearCurrentSpaceContext on logout/session change.
};

const loadAndPersistOwnedSpaces = async (
    ctx: SpaceAccountCtxHandle,
    sessionToken: string,
) => {
    const spaces = await ctx.listOwnedSpaces();
    saveSpaceOwnedSpaces(sessionToken, spaces);
    return spaces;
};

export const persistCurrentOwnedSpaces = async (ctx: SpaceAccountCtxHandle) => {
    const sessionToken = savedSpaceSessionToken();
    if (sessionToken) {
        await loadAndPersistOwnedSpaces(ctx, sessionToken);
    }
};

const avatarURLForRemoteAvatar = async (
    ctx: SpaceAccountCtxHandle,
    spaceId: string,
    avatar: SpaceAvatar | undefined,
) => {
    if (!avatar?.objectID) return null;
    return await cachedSpaceMediaBlobURL(
        spaceProfileMediaCacheKey(
            spaceId,
            "avatar",
            avatar.objectID,
            avatar.keyVersion,
        ),
        () =>
            ctx.downloadSpaceAvatar(
                spaceId,
                spaceId,
                avatar.objectID,
                avatar.keyVersion,
            ),
    );
};

const coverURLForRemoteCover = async (
    ctx: SpaceAccountCtxHandle,
    spaceId: string,
    cover: SpaceCover | undefined,
) => {
    if (!cover?.objectID) return null;
    return await cachedSpaceMediaBlobURL(
        spaceProfileMediaCacheKey(
            spaceId,
            "cover",
            cover.objectID,
            cover.keyVersion,
        ),
        () =>
            ctx.downloadSpaceCover(
                spaceId,
                spaceId,
                cover.objectID,
                cover.keyVersion,
            ),
    );
};

const profileFromDecryptedSpaceProfile = (
    spaceProfile: DecryptedSpaceProfile,
): SetupProfile => {
    const payload = spaceProfile.profile;
    const fullName =
        payload?.fullName || payload?.displayName || spaceProfile.spaceSlug;

    return {
        avatarKeyVersion: spaceProfile.avatar?.keyVersion,
        avatarObjectID: spaceProfile.avatar?.objectID,
        avatarUpdatedAt: spaceProfile.avatar?.updatedAt,
        avatarUrl: null,
        coverKeyVersion: spaceProfile.cover?.keyVersion,
        coverObjectID: spaceProfile.cover?.objectID,
        coverUpdatedAt: spaceProfile.cover?.updatedAt,
        coverUrl: null,
        fullName,
        username: spaceProfile.spaceSlug,
        spaceId: spaceProfile.spaceId,
        spaceSlug: spaceProfile.spaceSlug,
    };
};

const persistSpaceProfileAvatar = (profile: SetupProfile) => {
    const sessionToken = savedSpaceSessionToken();
    if (!sessionToken) return;
    const { avatarKeyVersion, avatarObjectID, spaceId } = profile;
    saveSpaceProfileAvatar(
        sessionToken,
        avatarKeyVersion && avatarObjectID && spaceId
            ? {
                  keyVersion: avatarKeyVersion,
                  objectID: avatarObjectID,
                  spaceId,
              }
            : undefined,
    );
};

const loadExistingOwnedSpace = async () => {
    const config = await currentSpaceContextConfig();
    if (!config) return undefined;

    if (pendingCurrentOwnedSpace?.cacheKey == config.cacheKey) {
        return cloneOwnedSpace(await pendingCurrentOwnedSpace.promise);
    }
    if (currentOwnedSpace?.cacheKey == config.cacheKey) {
        return cloneOwnedSpace(currentOwnedSpace.space);
    }

    const promise = (async () => {
        const ctx = await ensureCurrentSpaceContext();
        const spaces = await loadAndPersistOwnedSpaces(
            ctx,
            config.input.spaceSessionToken,
        );
        return defaultOwnedSpace(spaces);
    })();
    const pendingSpace = { cacheKey: config.cacheKey, promise };
    pendingCurrentOwnedSpace = pendingSpace;

    try {
        const space = await promise;
        if (space && pendingCurrentOwnedSpace == pendingSpace) {
            currentOwnedSpace = { cacheKey: config.cacheKey, space };
        }
        return cloneOwnedSpace(space);
    } finally {
        if (pendingCurrentOwnedSpace == pendingSpace) {
            pendingCurrentOwnedSpace = undefined;
        }
    }
};

export const loadExistingSpaceId = async () =>
    (await loadExistingOwnedSpace())?.spaceId;

export const loadExistingSpaceProfile = async (options?: {
    force?: boolean;
}) => {
    const config = await currentSpaceContextConfig();
    if (!config) return null;

    if (pendingCurrentSpaceProfile?.cacheKey == config.cacheKey) {
        return cloneSetupProfile(await pendingCurrentSpaceProfile.promise);
    }
    if (!options?.force && currentSpaceProfile?.cacheKey == config.cacheKey) {
        return cloneSetupProfile(currentSpaceProfile.profile);
    }

    const promise = (async () => {
        const space = await loadExistingOwnedSpace();
        if (!space) return null;

        // Give the home screen, which shares this lookup, the first request slot.
        await new Promise<void>((resolve) => setTimeout(resolve, 0));
        const ctx = await ensureCurrentSpaceContext();
        const spaceProfile = await ctx.getSpaceProfile(
            space.spaceId,
            space.spaceId,
        );
        await persistCurrentOwnedSpaces(ctx);
        const profile = profileFromDecryptedSpaceProfile(spaceProfile);
        persistSpaceProfileAvatar(profile);
        return profile;
    })();

    const pendingProfile = { cacheKey: config.cacheKey, promise };
    pendingCurrentSpaceProfile = pendingProfile;
    try {
        const profile = await promise;
        if (pendingCurrentSpaceProfile == pendingProfile) {
            currentSpaceProfile = { cacheKey: config.cacheKey, profile };
        }
        return cloneSetupProfile(profile);
    } finally {
        if (pendingCurrentSpaceProfile == pendingProfile) {
            pendingCurrentSpaceProfile = undefined;
        }
    }
};

export const loadCachedCurrentSpaceAvatar = async () => {
    const avatar = savedSpaceProfileAvatar();
    if (!avatar) return undefined;
    const avatarUrl = await cachedSpaceMediaBlobURLIfPresent(
        spaceProfileMediaCacheKey(
            avatar.spaceId,
            "avatar",
            avatar.objectID,
            avatar.keyVersion,
        ),
    );
    return avatarUrl ? { ...avatar, avatarUrl } : undefined;
};

export const loadExistingSpaceAvatar = async (
    spaceId: string | undefined,
    avatarObjectID: string | undefined,
    avatarKeyVersion: number | undefined,
) => {
    if (!spaceId || !avatarObjectID || !avatarKeyVersion) return null;

    const ctx = await openCurrentSpaceContext();
    if (!ctx) return null;

    try {
        return await avatarURLForRemoteAvatar(ctx, spaceId, {
            keyVersion: avatarKeyVersion,
            objectID: avatarObjectID,
        });
    } finally {
        ctx.free();
    }
};

export const loadExistingSpaceCover = async (
    spaceId: string | undefined,
    coverObjectID: string | undefined,
    coverKeyVersion: number | undefined,
) => {
    if (!spaceId || !coverObjectID || !coverKeyVersion) return null;

    const ctx = await openCurrentSpaceContext();
    if (!ctx) return null;

    try {
        return await coverURLForRemoteCover(ctx, spaceId, {
            keyVersion: coverKeyVersion,
            objectID: coverObjectID,
        });
    } finally {
        ctx.free();
    }
};

export const spaceUsernameAvailability = async (
    username: string,
): Promise<UsernameAvailability> => {
    const validationError = spaceUsernameValidationError(username);
    if (validationError) return "taken";

    const slug = normalizeSpaceUsername(username);
    const response = await fetch(
        await apiURL(
            `/space/public/slug-availability/${encodeURIComponent(slug)}`,
        ),
    );
    if (!response.ok) {
        throw new Error("Username availability check failed.");
    }
    const { available } = (await response.json()) as { available?: unknown };
    return available === true ? "available" : "taken";
};

export const saveSpaceProfile = async (
    profile: SetupProfileInput,
    referredBySpaceId?: string,
    options?: { removeImage?: "avatar" | "cover" },
): Promise<SetupProfile> => {
    const username = normalizeSpaceUsername(profile.username);

    const ctx = await ensureCurrentSpaceContext();
    try {
        const spaces = await ctx.listOwnedSpaces();
        const sessionToken = savedSpaceSessionToken();
        if (sessionToken) saveSpaceOwnedSpaces(sessionToken, spaces);
        const existingSpace =
            (profile.spaceId &&
                spaces.find((space) => space.spaceId == profile.spaceId)) ||
            defaultOwnedSpace(spaces);
        if (
            normalizeSpaceUsername(existingSpace?.spaceSlug ?? "") != username
        ) {
            const usernameError = spaceUsernameValidationError(username);
            if (usernameError) throw new Error(usernameError);
        }
        const profilePayload = spaceProfilePayloadFor({ ...profile, username });

        let spaceId: string;
        let spaceSlug = username;
        let updateResponse: UpdateSpaceProfileResponse | undefined;

        if (existingSpace) {
            spaceId = existingSpace.spaceId;
            spaceSlug = existingSpace.spaceSlug;
            if (normalizeSpaceUsername(spaceSlug) != username) {
                const updatedSlug = await ctx.updateSpaceSlug(
                    spaceId,
                    username,
                );
                spaceSlug = updatedSlug.spaceSlug;
            }
        } else {
            const created = await ctx.createSpace(
                username,
                profilePayload,
                referredBySpaceId?.trim() || undefined,
            );
            spaceId = created.spaceId;
            spaceSlug = created.spaceSlug;
            const createdSpaces = await ctx.listOwnedSpaces();
            if (sessionToken) {
                saveSpaceOwnedSpaces(sessionToken, createdSpaces);
            }
        }

        let avatarUrl = profile.avatarUrl ?? null;
        let coverUrl = profile.coverUrl ?? null;
        if (profile.avatarFile) {
            const avatarBytes = new Uint8Array(
                await profile.avatarFile.arrayBuffer(),
            );
            updateResponse = await ctx.updateSpaceProfileWithAvatar(
                spaceId,
                profilePayload,
                avatarBytes,
            );
            avatarUrl = updateResponse.avatar?.objectID
                ? await rememberCachedSpaceMediaBlobURL(
                      spaceProfileMediaCacheKey(
                          spaceId,
                          "avatar",
                          updateResponse.avatar.objectID,
                          updateResponse.avatar.keyVersion,
                      ),
                      profile.avatarFile,
                  )
                : URL.createObjectURL(profile.avatarFile);
        } else if (profile.coverFile) {
            const coverBytes = new Uint8Array(
                await profile.coverFile.arrayBuffer(),
            );
            updateResponse = await ctx.updateSpaceProfileWithCover(
                spaceId,
                profilePayload,
                coverBytes,
            );
            coverUrl = updateResponse.cover?.objectID
                ? await rememberCachedSpaceMediaBlobURL(
                      spaceProfileMediaCacheKey(
                          spaceId,
                          "cover",
                          updateResponse.cover.objectID,
                          updateResponse.cover.keyVersion,
                      ),
                      profile.coverFile,
                  )
                : URL.createObjectURL(profile.coverFile);
        } else if (options?.removeImage == "avatar" && existingSpace) {
            updateResponse = await ctx.removeSpaceProfileAvatar(
                spaceId,
                profilePayload,
            );
            avatarUrl = null;
        } else if (options?.removeImage == "cover" && existingSpace) {
            updateResponse = await ctx.removeSpaceProfileCover(
                spaceId,
                profilePayload,
            );
            coverUrl = null;
        } else if (existingSpace) {
            updateResponse = await ctx.updateSpaceProfile(
                spaceId,
                profilePayload,
            );
        }

        const savedProfile = {
            avatarKeyVersion:
                options?.removeImage == "avatar"
                    ? undefined
                    : (updateResponse?.avatar?.keyVersion ??
                      profile.avatarKeyVersion),
            avatarObjectID:
                options?.removeImage == "avatar"
                    ? undefined
                    : (updateResponse?.avatar?.objectID ??
                      profile.avatarObjectID),
            avatarUpdatedAt:
                options?.removeImage == "avatar"
                    ? undefined
                    : (updateResponse?.avatar?.updatedAt ??
                      profile.avatarUpdatedAt),
            avatarUrl,
            coverKeyVersion:
                options?.removeImage == "cover"
                    ? undefined
                    : (updateResponse?.cover?.keyVersion ??
                      profile.coverKeyVersion),
            coverObjectID:
                options?.removeImage == "cover"
                    ? undefined
                    : (updateResponse?.cover?.objectID ??
                      profile.coverObjectID),
            coverUpdatedAt:
                options?.removeImage == "cover"
                    ? undefined
                    : (updateResponse?.cover?.updatedAt ??
                      profile.coverUpdatedAt),
            coverUrl,
            fullName: profile.fullName.trim(),
            username: spaceSlug,
            spaceId,
            spaceSlug,
        };
        persistSpaceProfileAvatar(savedProfile);
        currentSpaceProfile = undefined;
        pendingCurrentSpaceProfile = undefined;
        return savedProfile;
    } finally {
        releaseCurrentSpaceContext(ctx);
    }
};

export const removeSpaceProfileCover = async (profile: SetupProfile) =>
    await saveSpaceProfile(profile, undefined, { removeImage: "cover" });

export const removeSpaceProfileAvatar = async (profile: SetupProfile) =>
    await saveSpaceProfile(profile, undefined, { removeImage: "avatar" });

export const spaceProfileErrorMessage = (
    error: unknown,
    fallbackMessage = "Couldn't save your profile. Please try again.",
) => {
    if (!(error instanceof Error)) {
        return fallbackMessage;
    }
    if (error.name == "space_slug_already_exists")
        return "This username is already taken.";
    if (error.name == "space_slug_reserved")
        return "This username is reserved.";
    if (error.name == "space_limit_reached") {
        return "A Space already exists for this account. Please refresh and try again.";
    }
    if (error.name == "invalid_space_slug") {
        return "That username is not available. Please choose another.";
    }
    if (error.name == "session_unauthorized") {
        return "Your session expired. Please sign in again.";
    }
    if (error.name == "permission_denied") {
        return "You do not have access to update this profile.";
    }
    return fallbackMessage;
};
