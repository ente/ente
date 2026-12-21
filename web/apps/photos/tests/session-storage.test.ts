import {
    clearSessionStorage,
    createSessionStorage,
    haveMasterKeyInSession,
} from "ente-base/session-storage";
import { afterEach, expect, test, vi } from "vitest";

const setup = () => {
    const values = new Map<string, string>();
    vi.stubGlobal("sessionStorage", {
        setItem: vi.fn((key: string, value: string) => values.set(key, value)),
        getItem: (key: string) => values.get(key),
        removeItem: (key: string) => values.delete(key),
        clear: () => values.clear(),
    });
    const generateKey = vi.fn().mockResolvedValue("wrapper");
    const storage = createSessionStorage({
        generateKey,
        encryptBox: vi
            .fn()
            .mockResolvedValue({ encryptedData: "box", nonce: "nonce" }),
        decryptBox: vi.fn().mockResolvedValue("secret"),
    });
    return { storage, generateKey, values };
};

afterEach(() => {
    clearSessionStorage();
    vi.unstubAllGlobals();
});

test("Desktop skips wrapping and Chromium storage for both keys", async () => {
    const { storage, generateKey, values } = setup();
    const electron = {
        saveMasterKeyInSafeStorage: vi.fn(),
        masterKeyFromSafeStorage: vi.fn().mockResolvedValue("master"),
        stashLoginKEK: vi.fn(),
        takeLoginKEK: vi.fn().mockResolvedValue("kek"),
        clearLoginKEK: vi.fn(),
    };
    vi.stubGlobal("electron", electron);

    await storage.saveMasterKeyInSessionAndSafeStore("master");
    expect(electron.saveMasterKeyInSafeStorage).toHaveBeenCalledWith("master");
    expect(await storage.masterKeyFromSession()).toBe("master");
    await storage.stashKeyEncryptionKeyInSessionStore("kek");
    expect(electron.stashLoginKEK).toHaveBeenCalledWith("kek");
    expect(await storage.unstashKeyEncryptionKeyFromSession()).toBe("kek");
    expect(values.size).toBe(0);

    clearSessionStorage();
    expect(electron.clearLoginKEK).toHaveBeenCalled();
    expect(haveMasterKeyInSession()).toBe(false);
    await storage.updateSessionFromElectronSafeStorageIfNeeded();
    expect(await storage.masterKeyFromSession()).toBe("master");
    expect(generateKey).not.toHaveBeenCalled();
    expect(values.size).toBe(0);
});

test("a pending safeStorage read cannot restore a cleared session", async () => {
    const { storage } = setup();
    vi.stubGlobal("electron", {
        masterKeyFromSafeStorage: vi.fn().mockResolvedValue("old"),
        clearLoginKEK: vi.fn(),
    });
    const restore = storage.updateSessionFromElectronSafeStorageIfNeeded();
    clearSessionStorage();
    await restore;
    expect(await storage.masterKeyFromSession()).toBeUndefined();
});

test("web still wraps both keys and consumes the KEK once", async () => {
    const { storage, generateKey } = setup();
    await storage.saveMasterKeyInSessionAndSafeStore("secret");
    await storage.stashKeyEncryptionKeyInSessionStore("secret");
    expect(generateKey).toHaveBeenCalledTimes(2);
    expect(await storage.masterKeyFromSession()).toBe("secret");
    expect(await storage.unstashKeyEncryptionKeyFromSession()).toBe("secret");
    expect(await storage.unstashKeyEncryptionKeyFromSession()).toBeUndefined();
});
