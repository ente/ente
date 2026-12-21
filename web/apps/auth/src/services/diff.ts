import { nullToUndefined } from "ente-utils/transform";
import { z } from "zod";

export const EncryptedEntity = z.object({
    id: z.string(),
    encryptedData: z.string(),
    header: z.string(),
});

const RemoteAuthenticatorEntityChange = z.object({
    id: z.string(),
    encryptedData: z.string().nullable(),
    header: z.string().nullable(),
    isDeleted: z.boolean(),
    updatedAt: z.number(),
});

export const AuthenticatorEntityDiffResponse = z.object({
    diff: z.array(RemoteAuthenticatorEntityChange),
    timestamp: z.number().nullish().transform(nullToUndefined),
});

export const applyDiffPage = (
    previous: ReadonlyMap<string, z.infer<typeof EncryptedEntity>>,
    diff: z.infer<typeof AuthenticatorEntityDiffResponse>["diff"],
    sinceTime: number,
    limit: number,
) => {
    const entities = new Map(previous);
    let newest = sinceTime;
    for (const change of diff) {
        if (
            !Number.isSafeInteger(change.updatedAt) ||
            change.updatedAt <= sinceTime
        )
            throw new Error("Invalid Auth sync cursor");
        newest = Math.max(newest, change.updatedAt);
        if (change.isDeleted) entities.delete(change.id);
        else entities.set(change.id, EncryptedEntity.parse(change));
    }

    const hasMore = diff.length >= limit;
    if (hasMore && diff.every((change) => change.updatedAt === newest))
        throw new Error("Auth sync page shares a single timestamp");
    return { entities, nextCursor: hasMore ? newest - 1 : newest, hasMore };
};
