import type {
    EncryptedBox,
    ExecuteDuplicateRemovalInput,
    FindDuplicatesInput,
    LocationIndex,
    OpenSessionInput,
    Session,
    StoredCollectionKey,
    WrappedRootContactKey,
} from "./pkg/ente_photos_wasm";

export type {
    AccountDeletionSummary,
    LocationCityGroup,
    OpenSessionInput,
    ReferralDetails,
    ReferralView,
    SealedCollectionKey,
    Session,
    StoredCollectionKey,
} from "./pkg/ente_photos_wasm";

const wasm = () => import("./pkg/ente_photos_wasm");

export const findDuplicates = async (input: FindDuplicatesInput) =>
    (await wasm()).photosFindDuplicates(input);

export const executeDuplicateRemoval = async (
    session: Session,
    input: ExecuteDuplicateRemovalInput,
    onProgress: (completed: number, total: number) => void,
) => (await wasm()).photosExecuteDuplicateRemoval(session, input, onProgress);

export interface Coordinate {
    latitude: number;
    longitude: number;
}

export type IsWithinRadiusKm = (
    point: Coordinate,
    center: Coordinate,
    radiusKm: number,
) => boolean;

export const isWithinRadiusKm = async (): Promise<IsWithinRadiusKm> => {
    const { locationIsWithinRadiusKm } = await wasm();
    return (point, center, radiusKm) =>
        locationIsWithinRadiusKm(
            point.latitude,
            point.longitude,
            center.latitude,
            center.longitude,
            radiusKm,
        );
};

export const createLocationIndex = async (
    cities: Uint8Array,
    urbanCenters: Uint8Array,
): Promise<LocationIndex> =>
    new (await wasm()).LocationIndex(cities, urbanCenters);

export const openSession = async (input: OpenSessionInput): Promise<Session> =>
    (await wasm()).openSession(input);

export const getReferralView = async (session: Session) =>
    (await wasm()).getReferralView(session);

export const getReferralDetails = async (
    session: Session,
    earned: number,
    cap?: number,
) =>
    (await wasm()).getReferralDetails(
        session,
        BigInt(earned),
        cap === undefined ? undefined : BigInt(cap),
    );

export const changeReferralCode = async (session: Session, code: string) =>
    (await wasm()).changeReferralCode(session, code);

export const claimReferralCode = async (session: Session, code: string) =>
    (await wasm()).claimReferralCode(session, code);

export const getAccountDeletionSummary = async (session: Session) =>
    (await wasm()).getAccountDeletionSummary(session);

export const getAccountDeleteChallenge = async (session: Session) =>
    (await wasm()).getAccountDeleteChallenge(session);

export const deleteAccount = async (
    session: Session,
    challenge: string,
    reason: string,
    feedback?: string,
) => (await wasm()).deleteAccount(session, challenge, reason, feedback);

export const recoveryKeyMnemonic = async (session: Session) =>
    (await wasm()).authRecoveryKeyMnemonic(session);

export const generateKey = async () => (await wasm()).cryptoGenerateKey();

export const encryptBox = async (dataB64: string, keyB64: string) =>
    (await wasm()).cryptoEncryptBox(dataB64, keyB64);

export const decryptBox = async (box: EncryptedBox, keyB64: string) =>
    (await wasm()).cryptoDecryptBox(box.encryptedData, box.nonce, keyB64);

export const contactsGetDiff = async (
    session: Session,
    wrappedRootContactKey: WrappedRootContactKey | undefined,
    sinceTime: number,
    limit: number,
) =>
    (await wasm()).contactsGetDiff(
        session,
        wrappedRootContactKey?.encryptedKey,
        wrappedRootContactKey?.header,
        BigInt(sinceTime),
        limit,
    );

export const contactsGetProfilePicture = async (
    session: Session,
    wrappedRootContactKey: WrappedRootContactKey | undefined,
    contactID: string,
) =>
    (await wasm()).contactsGetProfilePicture(
        session,
        wrappedRootContactKey?.encryptedKey,
        wrappedRootContactKey?.header,
        contactID,
    );

export const requestPqKey = async (session: Session) =>
    (await wasm()).requestPqKey(session);

export const openCollectionKey = async (
    session: Session,
    stored: StoredCollectionKey,
) => (await wasm()).collectionsOpenKey(session, stored);

export const lockCollectionKey = async (
    session: Session,
    collectionKey: string,
) => (await wasm()).collectionsLockKey(session, collectionKey);

export const createPhotobookImportLink = async (
    session: Session,
    collectionID: number,
    collectionKey: string,
    encryptedName: string | undefined,
    nameDecryptionNonce: string | undefined,
    editorOrigin: string,
) =>
    (await wasm()).createPhotobookImportLink(
        session,
        BigInt(collectionID),
        collectionKey,
        encryptedName,
        nameDecryptionNonce,
        editorOrigin,
    );

export const ensureCollectionKeyShareable = async (
    session: Session,
    collectionID: number,
    collectionKey: string,
    encryptedName: string | undefined,
    nameDecryptionNonce: string | undefined,
) =>
    (await wasm()).collectionsEnsureKeyShareable(
        session,
        BigInt(collectionID),
        collectionKey,
        encryptedName,
        nameDecryptionNonce,
    );

export const sealCollectionKey = async (
    session: Session,
    collectionID: number,
    collectionKey: string,
    encryptedName: string | undefined,
    nameDecryptionNonce: string | undefined,
    recipientPublicKey: string,
    recipientPqPublicKey: string | undefined,
) =>
    (await wasm()).collectionsSealKey(
        session,
        BigInt(collectionID),
        collectionKey,
        encryptedName,
        nameDecryptionNonce,
        recipientPublicKey,
        recipientPqPublicKey,
    );

export const sealCollectionKeyForSelf = async (
    session: Session,
    collectionID: number,
    collectionKey: string,
) =>
    (await wasm()).collectionsSealKeyForSelf(
        session,
        BigInt(collectionID),
        collectionKey,
    );

export const pendingCollectionFiles = async (
    session: Session,
    collectionID: number,
    collectionKey: string,
) =>
    (await wasm()).photosPendingFiles(
        session,
        BigInt(collectionID),
        collectionKey,
    );

export const reviewPendingCollectionFiles = async (
    session: Session,
    collectionID: number,
    review: "approve" | "reject",
    fileIDs: number[],
) =>
    (await wasm()).collectionsReviewPendingFiles(
        session,
        BigInt(collectionID),
        review == "approve",
        BigInt64Array.from(fileIDs, BigInt),
    );

export const decryptPendingShare = async (session: Session, share: unknown) =>
    (await wasm()).collectionsDecryptPendingShare(session, share);

export const respondToCollectionShareRequest = async (
    session: Session,
    inviterUserID: number,
    collectionID: number,
    decision: "accept" | "decline",
    autoAcceptFuture: boolean,
) =>
    (await wasm()).collectionsRespondToShareRequest(
        session,
        BigInt(inviterUserID),
        BigInt(collectionID),
        decision == "accept",
        autoAcceptFuture,
    );

export const prepareCastPayload = async (
    publicKey: string,
    pqPublicKey: string | undefined,
    collectionID: number,
    collectionKey: string,
) =>
    (await wasm()).castPreparePayload(
        publicKey,
        pqPublicKey,
        BigInt(collectionID),
        collectionKey,
    );
