import type { Collection, CollectionUser } from "ente-media/collection";

const sameUser = (a: CollectionUser, b: CollectionUser) =>
    a.id === b.id && a.email === b.email && a.role === b.role;

export const reconcileSharingCollection = (
    previous: Collection,
    incoming: Collection,
    current: Collection,
): Collection => {
    if (previous.id !== incoming.id || current.id !== incoming.id)
        return incoming;
    const sameParticipants =
        previous.sharees.length === incoming.sharees.length &&
        previous.sharees.every((user, i) =>
            sameUser(user, incoming.sharees[i]!),
        );
    return {
        ...incoming,
        owner: sameUser(previous.owner, incoming.owner)
            ? current.owner
            : incoming.owner,
        sharees: sameParticipants ? current.sharees : incoming.sharees,
    };
};
