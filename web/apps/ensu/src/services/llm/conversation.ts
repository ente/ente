import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import type { FinishedReply } from "../chat/store";
import type { LlmProvider } from "./provider";
import type { GenerateSummary, Sampling } from "./types";

export interface PreparedReply {
    generate: (
        sampling: Sampling,
        onText: (text: string) => void,
    ) => Promise<GenerateSummary>;
    stop: () => Promise<void>;
    finish: (stopped: boolean) => Promise<FinishedReply | null>;
}

type ConversationEvent = { preparationToken: string } & (
    { type: "text"; text: string } | { type: "done" }
);

interface ConversationTransport {
    invoke: typeof invoke;
    listen: typeof listen;
}

export const generateDesktopTurn = async (
    preparationToken: string,
    sampling: Sampling,
    onText: (text: string) => void,
    transport: ConversationTransport = { invoke, listen },
): Promise<GenerateSummary> => {
    let resolveDone!: () => void;
    const done = new Promise<void>((resolve) => {
        resolveDone = resolve;
    });
    const unlisten = await transport.listen<ConversationEvent>(
        "conversation-event",
        ({ payload }) => {
            if (payload.preparationToken !== preparationToken) return;
            if (payload.type === "text") onText(payload.text);
            else resolveDone();
        },
    );
    try {
        const summary = await transport.invoke<GenerateSummary>(
            "conversation_generate",
            { preparationToken, sampling },
        );
        await done;
        return summary;
    } finally {
        unlisten();
    }
};

export const stopDesktopTurn = (
    preparationToken: string,
    transport: Pick<ConversationTransport, "invoke"> = { invoke },
): Promise<void> => transport.invoke("conversation_stop", { preparationToken });

export const prepareDesktopConversation = async (
    input: {
        sessionUuid: string;
        path: string[];
        system: string;
        current: string;
        historyQuery?: string;
        groundingCandidates?: unknown;
        resolutionToken?: string;
    },
    provider: Pick<LlmProvider, "generateTurn" | "stopTurn">,
    callbacks: { isCurrent: () => boolean; onProgress: () => void },
    dependencies: Partial<ConversationTransport> & {
        finish: (
            preparationToken: string,
            stopped: boolean,
        ) => Promise<FinishedReply | null>;
    },
): Promise<PreparedReply | undefined> => {
    const {
        invoke: command = invoke,
        listen: watch = listen,
        finish,
    } = dependencies;
    const preparationToken = crypto.randomUUID();
    const cancellationEpoch = await command<number>("llm_retrieval_epoch");
    if (!callbacks.isCurrent()) return;
    const unlisten = await watch<{ preparationToken: string }>(
        "conversation-progress",
        ({ payload }) => {
            if (
                payload.preparationToken === preparationToken &&
                callbacks.isCurrent()
            ) {
                callbacks.onProgress();
            }
        },
    );
    try {
        if (!callbacks.isCurrent()) return;
        const result = await command<{ preparationToken: string }>(
            "conversation_prepare",
            {
                input: {
                    ...input,
                    expectedUserText: input.current,
                    preparationToken,
                    cancellationEpoch,
                },
            },
        );
        if (!callbacks.isCurrent()) return;
        let saved: Promise<FinishedReply | null> | undefined;
        return {
            generate: (sampling, onText) =>
                provider.generateTurn(
                    result.preparationToken,
                    sampling,
                    onText,
                ),
            stop: () => provider.stopTurn(result.preparationToken),
            finish: (stopped) =>
                (saved ??= finish(result.preparationToken, stopped).catch(
                    (error: unknown) => {
                        saved = undefined;
                        throw error;
                    },
                )),
        };
    } finally {
        unlisten();
    }
};

export const resolveDesktopSourceFollowup = (input: {
    sessionUuid: string;
    path: string[];
    question: string;
    enabledStableIds: string[];
    enabledNoteCollectionIds: string[];
    cancellationEpoch: number;
    candidates?: unknown;
}): Promise<string> =>
    invoke<string>("conversation_resolve_followup", {
        input: { ...input, token: crypto.randomUUID() },
    });
