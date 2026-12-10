import Page, {
    type VerifyEmailPresentationProps,
} from "ente-accounts/pages/verify";
import { namedError } from "ente-base/error";
import type { EffectCallback } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, expect, test, vi } from "vitest";

const { effects, state, form, sendOTT, emailCodeResendSeconds } = vi.hoisted(
    () => ({
        effects: [] as EffectCallback[],
        state: { values: [] as unknown[], next: 0 },
        form: { props: undefined as VerifyEmailPresentationProps | undefined },
        sendOTT: vi.fn(),
        emailCodeResendSeconds: vi.fn(),
    }),
);

vi.mock("react", async (importOriginal) => ({
    ...(await importOriginal<typeof import("react")>()),
    useEffect: (effect: EffectCallback) => effects.push(effect),
    useState: (initial: unknown) => {
        const i = state.next++;
        if (!(i in state.values)) state.values[i] = initial;
        return [state.values[i], (value: unknown) => (state.values[i] = value)];
    },
}));
vi.mock("i18next", () => ({ t: (key: string) => key }));
vi.mock("next/router", () => ({ useRouter: () => ({}) }));
vi.mock("ente-accounts/components/auth/AuthPageProvider", () => ({
    useAuthPageConfig: () => ({
        Shell: ({ children }: React.PropsWithChildren) => children,
    }),
}));
vi.mock("ente-accounts/components/auth/VerifyEmailForm", () => ({
    VerifyEmailForm: (props: VerifyEmailPresentationProps) => {
        form.props = props;
        return null;
    },
}));
vi.mock("ente-accounts/components/LoginComponents", () => ({
    VerifyingPasskey: () => null,
}));
vi.mock("ente-accounts/components/SecondFactorChoice", () => ({
    SecondFactorChoice: () => null,
}));
vi.mock("ente-accounts/components/utils/second-factor-choice", () => ({
    useSecondFactorChoiceIfNeeded: () => ({}),
}));
vi.mock("ente-accounts/services/accounts-db", () => ({
    savedPartialLocalUser: () => ({ email: "user@example.org" }),
    savedKeyAttributes: () => undefined,
    savedSRPAttributes: () => undefined,
}));
vi.mock("ente-accounts/services/passkey", () => ({}));
vi.mock("ente-accounts/services/redirect", () => ({
    stashedRedirect: () => undefined,
}));
vi.mock("ente-accounts/services/srp", () => ({}));
vi.mock("ente-accounts/services/user", () => ({
    sendOTT,
    emailCodeResendSeconds,
}));
vi.mock("ente-base/components/loaders", () => ({
    LoadingIndicator: () => null,
}));
vi.mock("ente-base/context", () => ({ useBaseContext: () => ({}) }));
vi.mock("ente-base/log", () => ({ default: { error: vi.fn() } }));
vi.mock("ente-base/session-storage", () => ({}));
vi.mock("ente-base/token", () => ({}));

const render = () => {
    state.next = 0;
    effects.length = 0;
    renderToStaticMarkup(<Page />);
    return form.props!;
};

beforeEach(async () => {
    vi.clearAllMocks();
    state.values = [];
    form.props = undefined;
    emailCodeResendSeconds.mockReturnValue(0);
    render();
    effects.forEach((effect) => effect());
    await vi.waitFor(() => expect(render()).toBeDefined());
});

test("a rate-limited resend shows the reason and can be retried", async () => {
    sendOTT.mockRejectedValue(namedError("email_code_rate_limited", ""));

    render().onResend();

    await vi.waitFor(() =>
        expect(render()).toMatchObject({
            resend: "enable",
            resendError: "email_code_rate_limited",
        }),
    );
});

test("a successful resend starts the countdown", async () => {
    sendOTT.mockImplementation(() => {
        emailCodeResendSeconds.mockReturnValue(30);
        return Promise.resolve();
    });

    render().onResend();

    expect(sendOTT).toHaveBeenCalledWith("user@example.org", undefined);
    await vi.waitFor(() =>
        expect(render()).toMatchObject({
            resend: "sent",
            resendSeconds: 30,
            resendError: undefined,
        }),
    );
});

test("resend is blocked only while the countdown is running", () => {
    emailCodeResendSeconds.mockReturnValue(12);
    render().onResend();
    expect(sendOTT).not.toHaveBeenCalled();

    emailCodeResendSeconds.mockReturnValue(0);
    render().onResend();
    expect(sendOTT).toHaveBeenCalledOnce();
});
