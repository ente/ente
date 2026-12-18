import { z } from "zod";
import type { AuthenticatorEntityDiffResponse } from "./remote";

export const EncryptedEntity = z.object({
    id: z.string(),
    encryptedData: z.string(),
    header: z.string(),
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
