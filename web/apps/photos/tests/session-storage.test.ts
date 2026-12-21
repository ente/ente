import {
    clearSessionStorage,
    createSessionStorage,
    haveMasterKeyInSession,
} from "ente-base/session-storage";
import { afterEach, expect, test, vi } from "vitest";

afterEach(() => vi.unstubAllGlobals());

test("Desktop saves and restores keys without writing to Chromium storage", async () => {
    const setItem = vi.fn();
    vi.stubGlobal("sessionStorage", { clear: vi.fn(), setItem });
    vi.stubGlobal("localStorage", { setItem });
    const electron = {
        saveMasterKeyInSafeStorage: vi.fn(),
        masterKeyFromSafeStorage: vi.fn().mockResolvedValue("master-key"),
        holdKeyEncryptionKey: vi.fn(),
        consumeHeldKeyEncryptionKey: vi
            .fn()
            .mockResolvedValue("key-encryption-key"),
        clearHeldKeyEncryptionKey: vi.fn(),
    };
    vi.stubGlobal("electron", electron);

    const storage = createSessionStorage({
        encryptBox: vi.fn(),
        decryptBox: vi.fn(),
        generateKey: vi.fn(),
    });

    await storage.saveMasterKeyInSessionAndSafeStore("master-key");
    expect(electron.saveMasterKeyInSafeStorage).toHaveBeenCalledWith(
        "master-key",
    );
    expect(await storage.masterKeyFromSession()).toBe("master-key");
    clearSessionStorage();
    expect(haveMasterKeyInSession()).toBe(false);

    await storage.updateSessionFromElectronSafeStorageIfNeeded();
    expect(await storage.masterKeyFromSession()).toBe("master-key");

    await storage.stashKeyEncryptionKeyInSessionStore("key-encryption-key");
    expect(electron.holdKeyEncryptionKey).toHaveBeenCalledWith(
        "key-encryption-key",
    );
    expect(await storage.unstashKeyEncryptionKeyFromSession()).toBe(
        "key-encryption-key",
    );
    clearSessionStorage();
    expect(electron.clearHeldKeyEncryptionKey).toHaveBeenCalled();
    expect(setItem).not.toHaveBeenCalled();
});
