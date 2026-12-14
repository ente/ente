import { ensureAuthenticatedSession } from "@/services/authenticated-session";
import * as wasm from "ente-photos-wasm";

export type { ReferralDetails, ReferralView } from "ente-photos-wasm";

export const getReferralView = async () =>
    wasm.getReferralView(await ensureAuthenticatedSession());

export const getReferralDetails = async (earned: number, cap?: number) =>
    wasm.getReferralDetails(await ensureAuthenticatedSession(), earned, cap);

export const changeReferralCode = async (code: string) =>
    wasm.changeReferralCode(await ensureAuthenticatedSession(), code);

export const claimReferralCode = async (code: string) =>
    wasm.claimReferralCode(await ensureAuthenticatedSession(), code);
