import * as cast from "ente-cast-wasm";
import * as locker from "ente-locker-wasm";
import * as legacy from "ente-locker-wasm/legacy";
import * as photos from "ente-photos-wasm";
import { deriveKey, encryptBox, generateKey } from "ente-prelogin-wasm";
import { afterEach, describe, expect, test, vi } from "vitest";
import { lockerPrepareFileLinkPayload } from "../locker/pkg/ente_locker_wasm";

afterEach(() => vi.unstubAllGlobals());

test("Photos deletion keeps summary fallback and decrypts the challenge in Rust", async () => {
    const masterKey = await generateKey();
    const input = await sessionKeyAttributes(masterKey);
    let encryptedChallenge = sealedToFixturePublicKey.validChallenge;
    const summary = {
        photosAndVideosCount: 12,
        authenticatorCodesCount: 3,
        lockerRecordsCount: 4,
    };
    let summaryStatus = 404;
    let feedback: string | undefined;
    let deletions = 0;
    mockFetch(async (request) => {
        expect(request.headers.get("X-Auth-Token")).toBe("test-token");
        switch (new URL(request.url).pathname) {
            case "/users/deletion-summary":
                return summaryStatus == 200
                    ? Response.json(summary)
                    : new Response(null, { status: summaryStatus });
            case "/users/delete-challenge":
                return Response.json({ encryptedChallenge });
            case "/users/delete":
                expect(request.method).toBe("DELETE");
                expect(await request.json()).toStrictEqual({
                    challenge: "deletion-jwt",
                    reasonCategory: "not_listed",
                    ...(feedback && { feedback }),
                });
                deletions++;
                return Response.json({});
            default:
                throw new Error(`Unexpected request: ${request.url}`);
        }
    });
    const session = await photos.openSession({
        baseUrl: "http://localhost",
        authToken: "test-token",
        masterKeyB64: masterKey,
        ...input,
    });
    try {
        expect(await photos.getAccountDeletionSummary(session)).toBeUndefined();
        summaryStatus = 200;
        expect(await photos.getAccountDeletionSummary(session)).toStrictEqual(
            summary,
        );
        summaryStatus = 500;
        await expect(photos.getAccountDeletionSummary(session)).rejects.toThrow(
            "HTTP 500",
        );
        const challenge = await photos.getAccountDeleteChallenge(session);
        expect(challenge).toBe("deletion-jwt");
        for (feedback of ["Feedback", undefined]) {
            await photos.deleteAccount(
                session,
                challenge,
                "not_listed",
                feedback,
            );
        }
        for (encryptedChallenge of [
            sealedToFixturePublicKey.tokenWithoutPrefix,
            sealedToFixturePublicKey.prefixWithoutToken,
            sealedToFixturePublicKey.authToken,
        ]) {
            await expect(
                photos.getAccountDeleteChallenge(session),
            ).rejects.toThrow("Invalid challenge");
        }
        expect(deletions).toBe(2);
    } finally {
        session.free();
    }
});

test("Photos seals an album key only when it opens the album's name", async () => {
    const masterKey = await generateKey();
    const recoveryKey = await generateKey();
    const input = await sessionKeyAttributes(masterKey, recoveryKey);
    const session = await photos.openSession({
        baseUrl: "http://localhost",
        authToken: "test-token",
        masterKeyB64: masterKey,
        ...input,
    });
    try {
        const name = Buffer.from("Trip").toString("base64");
        const key = await generateKey();
        const encryptedName = await encryptBox(name, key);
        const shared = { collectionID: 9, ownerID: 7 };
        const sealed = await photos.sealCollectionKey(
            session,
            9,
            key,
            encryptedName.encryptedData,
            encryptedName.nonce,
            input.keyAttributes.publicKey,
            undefined,
        );
        expect(sealed.pqEncryptedKey).toBeUndefined();
        expect(
            await photos.openCollectionKey(session, { ...shared, ...sealed }),
        ).toBe(key);
        expect(
            await photos.openCollectionKey(session, {
                ...shared,
                ...(await photos.sealCollectionKeyForSelf(session, 9, key)),
            }),
        ).toBe(key);
        const { kekEncryptedKey, ...locked } = await photos.lockCollectionKey(
            session,
            key,
        );
        for (const stored of [locked, { ...locked, kekEncryptedKey }]) {
            expect(
                await photos.openCollectionKey(session, {
                    collectionID: 9,
                    ownerID: 42,
                    ...stored,
                }),
            ).toBe(key);
        }

        const forgedName = await encryptBox(name, recoveryKey);
        for (const [badKey, badName] of [
            [recoveryKey, forgedName],
            [await generateKey(), encryptedName],
        ] as const) {
            await expect(
                photos.ensureCollectionKeyShareable(
                    session,
                    9,
                    badKey,
                    badName.encryptedData,
                    badName.nonce,
                ),
            ).rejects.toMatchObject({ name: "CollectionKeyNotShareable" });
        }
        await expect(
            photos.sealCollectionKey(
                session,
                9,
                key,
                undefined,
                undefined,
                input.keyAttributes.publicKey,
                undefined,
            ),
        ).rejects.toMatchObject({ name: "CollectionKeyNotShareable" });
    } finally {
        session.free();
    }
});

test("Photos gets its PQ key and reopens with it from the key attributes", async () => {
    const masterKey = await generateKey();
    const input = await sessionKeyAttributes(masterKey);
    const open = (
        pqKeyAttributes?: Awaited<ReturnType<typeof photos.requestPqKey>>,
    ) =>
        photos.openSession({
            baseUrl: "http://localhost",
            authToken: "test-token",
            masterKeyB64: masterKey,
            userID: input.userID,
            keyAttributes: {
                ...input.keyAttributes,
                ...(pqKeyAttributes && { pqKeyAttributes }),
            },
        });
    let museumHasPqKeys = false;
    mockFetch(async (request) => {
        expect(new URL(request.url).pathname).toBe("/users/pq-key");
        if (!museumHasPqKeys) return new Response(null, { status: 404 });
        if (request.method == "GET")
            return Response.json({
                encryptedChallenge: sealedToFixturePublicKey.pqKeyChallenge,
            });
        const body: unknown = await request.json();
        expect(body).toMatchObject({ challenge: "jwt" });
        return Response.json(body);
    });
    const session = await open();
    let relaunched: Awaited<ReturnType<typeof open>> | undefined;
    try {
        expect(await photos.requestPqKey(session)).toBeUndefined();
        museumHasPqKeys = true;
        const saved = await photos.requestPqKey(session);

        vi.unstubAllGlobals();
        relaunched = await open(saved);
        expect(relaunched.acceptsPq).toBe(true);
        const key = await generateKey();
        const sealed = await photos.sealCollectionKeyForSelf(
            relaunched,
            9,
            key,
        );
        expect(sealed.encryptedKey).toBeDefined();
        expect(
            await photos.openCollectionKey(relaunched, {
                collectionID: 9,
                ownerID: 7,
                pqEncryptedKey: sealed.pqEncryptedKey!,
            }),
        ).toBe(key);
    } finally {
        session.free();
        relaunched?.free();
    }
});

test("Photos plans and executes duplicate removal in one WASM call", async () => {
    const masterKey = await generateKey();
    const input = await sessionKeyAttributes(masterKey);
    const albumKey = await generateKey();
    const fileKey = await generateKey();
    const requests: string[] = [];
    const progress: number[][] = [];
    mockFetch(async (request) => {
        expect(request.headers.get("X-Auth-Token")).toBe("test-token");
        const path = new URL(request.url).pathname;
        requests.push(path);
        const body = (await request.json()) as {
            collectionID: number;
            files: {
                id: number;
                encryptedKey: string;
                keyDecryptionNonce: string;
            }[];
        };
        if (path === "/collections/add-files") {
            expect(body.collectionID).toBe(11);
            expect(body.files).toHaveLength(1);
            expect(body.files[0]!.id).toBe(2);
            expect(
                await photos.decryptBox(
                    {
                        encryptedData: body.files[0]!.encryptedKey,
                        nonce: body.files[0]!.keyDecryptionNonce,
                    },
                    albumKey,
                ),
            ).toBe(fileKey);
        } else {
            expect(path).toBe("/files/trash");
            expect(requests).toEqual([
                "/collections/add-files",
                "/files/trash",
            ]);
            expect(body).toEqual({ items: [{ fileID: 1, collectionID: 11 }] });
        }
        return Response.json({});
    });
    const session = await photos.openSession({
        baseUrl: "http://localhost",
        authToken: "test-token",
        masterKeyB64: masterKey,
        ...input,
    });
    const removal = {
        groups: [
            [
                {
                    fileId: 1,
                    collectionIds: [11],
                    caption: undefined,
                    editedName: undefined,
                    editedTime: undefined,
                },
                {
                    fileId: 2,
                    collectionIds: [12],
                    caption: "keep",
                    editedName: undefined,
                    editedTime: undefined,
                },
            ],
        ],
        collections: [
            { id: 11, key: albumKey },
            { id: 99, key: await generateKey() },
        ],
        files: [
            { id: 1, collectionId: 11, key: await generateKey() },
            { id: 2, collectionId: 12, key: fileKey },
        ],
    };
    try {
        expect(
            await photos.executeDuplicateRemoval(
                session,
                removal,
                (completed, total) => progress.push([completed, total]),
            ),
        ).toEqual({ trashIds: [1] });
        expect(requests).toEqual(["/collections/add-files", "/files/trash"]);
        expect(progress).toEqual([
            [1, 2],
            [2, 2],
        ]);
        requests.length = 0;
        const invalid = structuredClone(removal);
        invalid.groups[0]![0]!.fileId = Number.MAX_SAFE_INTEGER + 1;
        await expect(
            photos.executeDuplicateRemoval(session, invalid, vi.fn()),
        ).rejects.toBeInstanceOf(Error);
        expect(requests).toEqual([]);
        expect(
            await photos.executeDuplicateRemoval(
                session,
                { groups: [], collections: [], files: [] },
                vi.fn(),
            ),
        ).toEqual({ trashIds: [] });
        expect(requests).toEqual([]);
    } finally {
        session.free();
    }
});

test.each(["classical", "post-quantum"])(
    "Photos %s Cast payloads round-trip and enforce safe collection IDs",
    async (encryption) => {
        const receiver = await cast.createCastReceiver();
        const collectionKey = await generateKey();
        try {
            for (const collectionID of [
                Number.MAX_SAFE_INTEGER,
                Number.MAX_SAFE_INTEGER + 1,
            ]) {
                const { castToken, encryptedPayload } =
                    await photos.prepareCastPayload(
                        receiver.publicKey,
                        encryption === "post-quantum"
                            ? receiver.pqPublicKey
                            : undefined,
                        collectionID,
                        collectionKey,
                    );
                if (Number.isSafeInteger(collectionID)) {
                    expect(
                        cast.openCastPayload(receiver, encryptedPayload),
                    ).toStrictEqual({ castToken, collectionID, collectionKey });
                } else {
                    expect(() =>
                        cast.openCastPayload(receiver, encryptedPayload),
                    ).toThrow(Error);
                }
            }
        } finally {
            receiver.free();
        }
    },
);

for (const [name, api] of [
    ["Photos", photos],
    ["Locker", locker],
] as const) {
    describe(name, () => {
        test("returns decrypted contacts and picture bytes as plain values", async () => {
            const fixture = await encryptedContact();
            mockFetch((request) => {
                switch (new URL(request.url).pathname) {
                    case "/contacts/diff":
                        return Response.json({
                            diff: Array.from({ length: 2 }, (_, i) => ({
                                ...fixture.contact,
                                id: `ct_${i}`,
                            })),
                        });
                    case "/contacts/ct_test":
                        return Response.json(fixture.contact);
                    case "/attachments/profile_picture/att_test":
                        return Response.json({
                            url: "http://localhost/picture",
                        });
                    case "/picture":
                        return new Response(fixture.encryptedPicture);
                    default:
                        throw new Error(`Unexpected request: ${request.url}`);
                }
            });

            const session = await api.openSession({
                baseUrl: "http://localhost",
                authToken: "test-token",
                masterKeyB64: fixture.masterKey,
                ...(await sessionKeyAttributes(fixture.masterKey)),
            });
            try {
                const diff = await api.contactsGetDiff(
                    session,
                    fixture.wrappedRootContactKey,
                    0,
                    2,
                );
                expect(diff).toStrictEqual({
                    records: Array.from({ length: 2 }, (_, i) => ({
                        id: `ct_${i}`,
                        contactUserId: 42,
                        email: "friend@example.com",
                        name: "Zoë 🦋",
                        profilePictureAttachmentID: "att_test",
                        isDeleted: false,
                        updatedAt: 1725000000000000,
                    })),
                    wrappedRootContactKey: fixture.wrappedRootContactKey,
                });

                const picture = await api.contactsGetProfilePicture(
                    session,
                    fixture.wrappedRootContactKey,
                    "ct_test",
                );
                expect(picture.bytes).toBeInstanceOf(Uint8Array);
                expect(picture).toStrictEqual({
                    bytes: fixture.picture,
                    wrappedRootContactKey: fixture.wrappedRootContactKey,
                });
            } finally {
                session.free();
            }
        });

        test("preserves tombstone optionals and rejects failures as Errors", async () => {
            const contact = {
                id: "ct_deleted",
                contactUserID: 42,
                isDeleted: true,
                createdAt: 100,
                updatedAt: 200,
            };
            mockFetch(() => Response.json({ diff: [contact] }));

            const masterKey = await generateKey();
            const session = await api.openSession({
                baseUrl: "http://localhost",
                authToken: "test-token",
                masterKeyB64: masterKey,
                ...(await sessionKeyAttributes(masterKey)),
            });
            try {
                expect(
                    await api.contactsGetDiff(session, undefined, 0, 1000),
                ).toStrictEqual({
                    records: [
                        {
                            id: "ct_deleted",
                            contactUserId: 42,
                            email: undefined,
                            name: undefined,
                            profilePictureAttachmentID: undefined,
                            isDeleted: true,
                            updatedAt: 200,
                        },
                    ],
                    wrappedRootContactKey: undefined,
                });

                contact.updatedAt = Number.MAX_SAFE_INTEGER + 1;
                await expect(
                    api.contactsGetDiff(session, undefined, 0, 1000),
                ).rejects.toBeInstanceOf(Error);

                mockFetch(() => new Response(null, { status: 500 }));
                await expect(
                    api.contactsGetDiff(session, undefined, 0, 1000),
                ).rejects.toBeInstanceOf(Error);
            } finally {
                session.free();
            }
        });
    });
}

test("Locker file-link payload survives cloning and unlocks its file key", async () => {
    const fileKey = await generateKey();
    const prepared = lockerPrepareFileLinkPayload(fileKey);
    const payload = structuredClone(prepared);
    expect(payload).toStrictEqual(prepared);

    const key = await deriveKey(
        payload.fragment,
        payload.kdfNonce,
        payload.kdfOpsLimit,
        payload.kdfMemLimit,
    );
    expect(
        await locker.decryptBox(
            {
                encryptedData: payload.encryptedFileKey,
                nonce: payload.encryptedFileKeyNonce,
            },
            key,
        ),
    ).toBe(fileKey);
});

describe("Locker Legacy", () => {
    test("returns plain information and sends typed updates through a reused session", async () => {
        const user = { id: 42, email: "owner@example.com" };
        const emergencyContact = { id: 43, email: "friend@example.com" };
        const contact = {
            user,
            emergencyContact,
            state: "ACCEPTED",
            recoveryNoticeInDays: 14,
        };
        const recovery = {
            id: "recovery-id",
            user,
            emergencyContact,
            status: "WAITING",
            waitTill: 14 * 86400 * 1000000,
            createdAt: 1725000000000000,
        };
        const info = {
            contacts: [contact],
            recoverSessions: [recovery],
            othersEmergencyContact: [{ ...contact, state: "INVITED" }],
            othersRecoverySession: [{ ...recovery, status: "READY" }],
        };
        let updateBody: unknown;
        let recoveryErrorBody: object = { code: "ACTIVE_RECOVERY_SESSION" };
        mockFetch(async (request) => {
            switch (new URL(request.url).pathname) {
                case "/emergency-contacts/info":
                    return Response.json(info);
                case "/emergency-contacts/update":
                    expect(request.headers.get("X-Auth-Token")).toBe(
                        "rotated-token",
                    );
                    updateBody = await request.json();
                    return new Response(null, { status: 204 });
                case "/emergency-contacts/update-recovery-notice":
                    return Response.json(recoveryErrorBody, { status: 400 });
                default:
                    throw new Error(`Unexpected request: ${request.url}`);
            }
        });
        const masterKey = await generateKey();
        const session = await locker.openSession({
            baseUrl: "http://localhost",
            authToken: "token",
            masterKeyB64: masterKey,
            ...(await sessionKeyAttributes(masterKey)),
        });
        try {
            expect(await legacy.getInfo(session)).toStrictEqual(info);
            session.updateAuthToken("rotated-token");
            await legacy.updateContact(session, 42, 43, "CONTACT_LEFT");
            expect(updateBody).toStrictEqual({
                userID: 42,
                emergencyContactID: 43,
                state: "CONTACT_LEFT",
            });
            await expect(
                legacy.updateRecoveryNotice(session, 43, 30),
            ).rejects.toMatchObject({ name: "active_recovery_session" });
            recoveryErrorBody = {
                code: "BAD_REQUEST",
                message: "Cannot update during an active recovery session",
            };
            await expect(
                legacy.updateRecoveryNotice(session, 43, 30),
            ).rejects.not.toMatchObject({ name: "active_recovery_session" });
            recovery.createdAt = Number.MAX_SAFE_INTEGER + 1;
            await expect(legacy.getInfo(session)).rejects.toBeInstanceOf(Error);
        } finally {
            session.free();
        }
    });
});

const mockFetch = (
    respond: (request: Request) => Response | Promise<Response>,
) =>
    vi.stubGlobal("fetch", async (request: Request) => {
        const response = await respond(request);
        // reqwest reads the response URL, which constructed Responses omit.
        Object.defineProperty(response, "url", { value: request.url });
        return response;
    });

const sealedToFixturePublicKey = {
    validChallenge:
        "YWlZpcld4+t1RiUM6/pYywu54eDDL4giQiyQ0ifAOk+UnmUJFi7N2u4bNYDLUeq4xFf4Cicvbo4Bk/Z58Fxft6csVYIsiA==",
    tokenWithoutPrefix:
        "WF6VG8kTSBHQl5ItCXAivZ0bnG349iULTWJ9fFdP8yAKifdWCXdOZu7T991RRgh9X/z9DaQrNfs4ylqK",
    prefixWithoutToken:
        "WE3+f/hgUCMihhp1WCr51COnVZ1ZNishevVJic0ualastE2JNbbl4dkjrd+Uc7b6zvdZdfl3CAAj8A==",
    authToken:
        "3t0RIDX0QCLUkaTQRyrIJNGvOkum+GsT42NvSSbT4DSd6wmc3/2mJcaV4MRihWqausgm2Cuyj9UMPtpg5g32EmJQsEaaTu6YWLFnekpswx1UtDSeS5Bx/vpk",
    pqKeyChallenge:
        "xoQX/yq95ewGoPJAKOI8Y14S9CbdoaJJfUTcOcy2CgyjXxZ0XxR6k7fxOtq6AC9LVh6gXA7uURacNQncjw==",
};

const sessionKeyAttributes = async (
    masterKey: string,
    recoveryKey?: string,
) => {
    const publicKey = "W/Vcc7guviK+gPNDBmevVw+uJVamQV5rMNQGUwCqlH0=";
    const privateKey = "UEatwduoOIZ7K7v90MNCPli1eXC1JnqQ9XlgkkqH8ZY=";
    const encryptedSecretKey = await encryptBox(privateKey, masterKey);
    const encryptedRecoveryKey = await encryptBox(
        recoveryKey ?? (await generateKey()),
        masterKey,
    );
    return {
        userID: 42,
        keyAttributes: {
            publicKey,
            encryptedSecretKey: encryptedSecretKey.encryptedData,
            secretKeyDecryptionNonce: encryptedSecretKey.nonce,
            recoveryKeyEncryptedWithMasterKey:
                encryptedRecoveryKey.encryptedData,
            recoveryKeyDecryptionNonce: encryptedRecoveryKey.nonce,
        },
    };
};

const encryptedContact = async () => {
    const masterKey = await generateKey();
    const rootKey = await generateKey();
    const contactKey = await generateKey();
    const wrappedRootKey = await encryptBox(rootKey, masterKey);
    const wrappedContactKey = await encryptBox(contactKey, rootKey);
    const data = await locker.encryptBlob(
        Buffer.from(JSON.stringify({ contactUserId: 42, name: "Zoë 🦋" })),
        contactKey,
    );
    const picture = Uint8Array.from({ length: 4096 }, (_, i) => i % 256);
    const encryptedPicture = await locker.encryptBlob(picture, contactKey);
    const fixture = {
        masterKey,
        wrappedRootContactKey: {
            encryptedKey: wrappedRootKey.encryptedData,
            header: wrappedRootKey.nonce,
        },
        contact: {
            id: "ct_test",
            contactUserID: 42,
            email: "friend@example.com",
            profilePictureAttachmentID: "att_test",
            encryptedKey: combined(
                wrappedContactKey.nonce,
                wrappedContactKey.encryptedData,
            ).toString("base64"),
            encryptedData: combined(
                data.decryptionHeader,
                data.encryptedData,
            ).toString("base64"),
            isDeleted: false,
            createdAt: 100,
            updatedAt: 1725000000000000,
        },
        picture,
        encryptedPicture: combined(
            encryptedPicture.decryptionHeader,
            encryptedPicture.encryptedData,
        ),
    };
    return fixture;
};

const combined = (header: string, ciphertext: string) =>
    Buffer.concat([
        Buffer.from(header, "base64"),
        Buffer.from(ciphertext, "base64"),
    ]);

test("Photos location radius checks and distances match the Rust crate", async () => {
    const isWithinRadius = await photos.isWithinRadiusKm();
    const equator = { latitude: 0, longitude: 0 };
    expect(isWithinRadius(equator, equator, 111.16)).toBe(true);
    expect(
        isWithinRadius({ latitude: 0.999, longitude: 0 }, equator, 111.16),
    ).toBe(true);
    expect(
        isWithinRadius({ latitude: 1.001, longitude: 0 }, equator, 111.16),
    ).toBe(false);
    expect(
        isWithinRadius({ latitude: 0, longitude: -1 }, equator, 111.16),
    ).toBe(true);
    expect(
        isWithinRadius({ latitude: 0, longitude: 1.001 }, equator, 111.16),
    ).toBe(false);
    const north = { latitude: 60, longitude: 0 };
    expect(
        isWithinRadius({ latitude: 61.5, longitude: 0 }, north, 111.16),
    ).toBe(false);
    expect(
        isWithinRadius({ latitude: 60, longitude: 1.5 }, north, 111.16),
    ).toBe(true);
    expect(isWithinRadius(equator, equator, 0)).toBe(false);
});

test("Photos country grouping resolves disputes for the caller's region", async () => {
    const index = await photos.createCountryIndex(
        countryGrid([
            { latitude: 20.5, longitude: 78.5, code: "IN" },
            { latitude: 46.5, longitude: 2.5, code: "FR" },
        ]),
        disputeIndex(),
    );
    const coordinates = [
        { latitude: 20.5, longitude: 78.5 },
        { latitude: 46.5, longitude: 2.5 },
        { latitude: 35.5, longitude: 79.5 },
        { latitude: 20.9, longitude: 78.1 },
        { latitude: 0.5, longitude: 0.5 },
        { latitude: 91, longitude: 0 },
    ];
    const groups = (region?: string) =>
        index
            .groupCountries({ coordinates, ...(region && { region }) })
            .groups.map(({ code, coordinateIndices }) => [
                code,
                Array.from(coordinateIndices),
            ]);
    try {
        expect(groups()).toStrictEqual([
            ["CN", [2]],
            ["FR", [1]],
            ["IN", [0, 3]],
        ]);
        expect(groups("IN")).toStrictEqual([
            ["FR", [1]],
            ["IN", [0, 2, 3]],
        ]);
        expect(groups("CN")).toStrictEqual(groups());
        expect(() => groups("in")).toThrow("uppercase ASCII letters");
        await expect(
            photos.createCountryIndex(new Uint8Array(48), disputeIndex()),
        ).rejects.toThrow("invalid magic");
    } finally {
        index.free();
    }
});

const writeHeader = (
    bytes: Uint8Array,
    magic: string,
    u16s: number[],
    u32s: number[],
) => {
    const view = new DataView(bytes.buffer);
    bytes.set(Buffer.from(magic));
    u16s.forEach((value, i) => view.setUint16(4 + i * 2, value, true));
    u32s.forEach((value, i) => view.setUint32(16 + i * 4, value, true));
    return view;
};

const countryGrid = (
    cells: { latitude: number; longitude: number; code: string }[],
) => {
    const codes = [...new Set(cells.map(({ code }) => code))];
    const sorted = cells
        .map(({ latitude, longitude, code }) => ({
            index:
                Math.floor(90 - latitude) * 360 + Math.floor(longitude + 180),
            code: codes.indexOf(code),
        }))
        .sort((a, b) => a.index - b.index);
    const blockCount = Math.ceil(64800 / 64);
    const blocks = 48 + codes.length * 2;
    const offsets = blocks + blockCount * 12;
    const cellData = offsets + (sorted.length + 1) * 4;
    const bytes = new Uint8Array(cellData + sorted.length * 3);
    const view = writeHeader(
        bytes,
        "CTRY",
        [1, 48, 360, 180, codes.length, 64],
        [
            64800,
            blockCount,
            sorted.length,
            48,
            blocks,
            offsets,
            cellData,
            bytes.length,
        ],
    );
    bytes.set(Buffer.from(codes.join("")), 48);
    sorted.forEach(({ index, code }, i) => {
        const bit = index % 64;
        bytes[blocks + Math.floor(index / 64) * 12 + (bit >> 3)]! |=
            1 << (bit & 7);
        view.setUint32(offsets + (i + 1) * 4, (i + 1) * 3, true);
        bytes.set([1, code, 0], cellData + i * 3);
    });
    for (let block = 0; block < blockCount; block++)
        view.setUint32(
            blocks + block * 12 + 8,
            sorted.filter(({ index }) => index < block * 64).length,
            true,
        );
    return bytes;
};

const disputeIndex = () => {
    const name = Buffer.from("Aksai Chin");
    const catalog = [
        ...Buffer.from("INCN"),
        0,
        ...[8, 0, ...Buffer.from("AC"), 1, 2, 0, 0, 0, 0, name.length, 0],
        ...[0, 1],
        0,
        ...name,
    ];
    const geometry = countryGrid([
        { latitude: 35.5, longitude: 79.5, code: "AC" },
    ]);
    const geometryOffset = 64 + catalog.length;
    const bytes = new Uint8Array(geometryOffset + geometry.length);
    writeHeader(
        bytes,
        "DSPT",
        [1, 64, 1, 1, 2, 12],
        [64, 68, 69, 81, 83, 84, geometryOffset, bytes.length],
    );
    bytes.set(catalog, 64);
    bytes.set(geometry, geometryOffset);
    return bytes;
};
