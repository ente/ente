import Page from "ente-accounts/pages/passkeys/finish";
import type { EffectCallback } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, expect, test, vi } from "vitest";

const effects = vi.hoisted(() => [] as EffectCallback[]);
const {
    replace,
    checkPasskeyVerificationStatus,
    saveCredentialsAndNavigateTo,
} = vi.hoisted(() => ({
    replace: vi.fn(),
    checkPasskeyVerificationStatus: vi.fn(),
    saveCredentialsAndNavigateTo: vi.fn(),
}));

vi.mock("react", async (importOriginal) => ({
    ...(await importOriginal<typeof import("react")>()),
    useEffect: (effect: EffectCallback) => effects.push(effect),
}));
vi.mock("next/router", () => ({ useRouter: () => ({ replace }) }));
vi.mock("ente-accounts/services/passkey", () => ({
    checkPasskeyVerificationStatus,
    saveCredentialsAndNavigateTo,
}));
vi.mock("ente-base/components/loaders", () => ({
    LoadingIndicator: () => null,
}));
vi.mock("ente-base/log", () => ({
    default: { info: vi.fn(), error: vi.fn() },
}));

beforeEach(() => {
    vi.clearAllMocks();
    effects.length = 0;
});

const open = async (search: string, inflightPasskeySessionID: string) => {
    vi.stubGlobal("window", { location: { search } });
    vi.stubGlobal("sessionStorage", {
        getItem: () => inflightPasskeySessionID,
    });
    renderToStaticMarkup(<Page />);
    effects.forEach((effect) => effect());
    await vi.waitFor(() => expect(replace).toHaveBeenCalled());
};

test.each([
    "?passkeySessionID=session-1",
    "?passkeySessionID=session-1&response=ignored",
])("fetches the result by session ID for %s", async (search) => {
    const response = { id: 1 };
    checkPasskeyVerificationStatus.mockResolvedValue(response);
    saveCredentialsAndNavigateTo.mockResolvedValue("/credentials");

    await open(search, "session-1");

    expect(checkPasskeyVerificationStatus).toHaveBeenCalledWith("session-1");
    expect(saveCredentialsAndNavigateTo).toHaveBeenCalledWith(response);
    expect(replace).toHaveBeenCalledWith("/credentials");
});

test("fetches nothing for a session this app did not start", async () => {
    await open("?passkeySessionID=session-2", "session-1");

    expect(checkPasskeyVerificationStatus).not.toHaveBeenCalled();
    expect(replace).toHaveBeenCalledWith("/");
});
