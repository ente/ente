import type {
    LegacyContactState,
    LegacyPublicKeys,
    Session,
} from "./pkg/ente_locker_wasm";

export type { LegacyPublicKeys } from "./pkg/ente_locker_wasm";

const wasm = () => import("./pkg/ente_locker_wasm");

export const getInfo = async (session: Session) =>
    (await wasm()).legacyGetInfo(session);

export const publicKeys = async (session: Session, email: string) =>
    (await wasm()).legacyPublicKeys(session, email);

export const verificationID = async (publicKey: string, pqPublicKey?: string) =>
    (await wasm()).legacyVerificationID(publicKey, pqPublicKey);

export const addContact = async (
    session: Session,
    email: string,
    publicKeys: LegacyPublicKeys,
    recoveryNoticeInDays?: number,
) =>
    (await wasm()).legacyAddContact(
        session,
        email,
        publicKeys,
        recoveryNoticeInDays,
    );

export const updateContact = async (
    session: Session,
    userID: number,
    emergencyContactID: number,
    state: LegacyContactState,
) =>
    (await wasm()).legacyUpdateContact(
        session,
        BigInt(userID),
        BigInt(emergencyContactID),
        state,
    );

export const updateRecoveryNotice = async (
    session: Session,
    emergencyContactID: number,
    recoveryNoticeInDays: number,
) =>
    (await wasm()).legacyUpdateRecoveryNotice(
        session,
        BigInt(emergencyContactID),
        recoveryNoticeInDays,
    );

export const startRecovery = async (
    session: Session,
    userID: number,
    emergencyContactID: number,
) =>
    (await wasm()).legacyStartRecovery(
        session,
        BigInt(userID),
        BigInt(emergencyContactID),
    );

export const stopRecovery = async (
    session: Session,
    recoveryID: string,
    userID: number,
    emergencyContactID: number,
) =>
    (await wasm()).legacyStopRecovery(
        session,
        recoveryID,
        BigInt(userID),
        BigInt(emergencyContactID),
    );

export const rejectRecovery = async (
    session: Session,
    recoveryID: string,
    userID: number,
    emergencyContactID: number,
) =>
    (await wasm()).legacyRejectRecovery(
        session,
        recoveryID,
        BigInt(userID),
        BigInt(emergencyContactID),
    );

export const changePassword = async (
    session: Session,
    recoveryID: string,
    userID: number,
    newPassword: string,
) =>
    (await wasm()).legacyChangePassword(
        session,
        recoveryID,
        BigInt(userID),
        newPassword,
    );
