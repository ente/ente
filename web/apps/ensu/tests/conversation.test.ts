import type { EventCallback, EventName } from "@tauri-apps/api/event";
import assert from "node:assert/strict";
import test from "node:test";
import { setImmediate } from "node:timers/promises";
import {
    generateDesktopTurn,
    prepareDesktopConversation,
    stopDesktopTurn,
} from "../src/services/llm/conversation.ts";

const summary = {
    job_id: 4,
    prompt_tokens: 16,
    generated_tokens: 1,
    total_time_ms: 27,
};

const mockTransport = () => {
    const commands: [string, unknown][] = [];
    const handlers = new Map<string, (payload: unknown) => void>();
    return {
        commands,
        handlers,
        invoke: <T>(command: string, args?: unknown): Promise<T> => {
            commands.push([command, args]);
            switch (command) {
                case "llm_retrieval_epoch":
                    return Promise.resolve(1 as T);
                case "conversation_prepare":
                    return Promise.resolve({
                        preparationToken: "prepared",
                    } as T);
                case "conversation_generate":
                    return Promise.resolve(summary as T);
                case "conversation_stop":
                    return Promise.resolve(undefined as T);
                default:
                    return Promise.reject(
                        new Error(`Unexpected command ${command}`),
                    );
            }
        },
        listen: <T>(name: EventName, callback: EventCallback<T>) => {
            handlers.set(name, (payload) => {
                callback({ event: name, id: 0, payload: payload as T });
            });
            return Promise.resolve(() => {
                handlers.delete(name);
            });
        },
        emit: (name: string, payload: unknown) => {
            const handle = handlers.get(name);
            assert.ok(handle);
            handle(payload);
        },
    };
};

const prepare = async (
    transport: ReturnType<typeof mockTransport>,
    finish: (token: string, stopped: boolean) => Promise<null>,
) => {
    const prepared = await prepareDesktopConversation(
        {
            sessionUuid: "chat",
            path: ["message"],
            system: "System",
            current: "Hi",
        },
        {
            generateTurn: (token, sampling, onText) =>
                generateDesktopTurn(token, sampling, onText, transport),
            stopTurn: (token) => stopDesktopTurn(token, transport),
        },
        { isCurrent: () => true, onProgress: () => undefined },
        { invoke: transport.invoke, listen: transport.listen, finish },
    );
    assert.ok(prepared);
    return prepared;
};

void test("a prepared reply stops by token before any job event", async () => {
    const transport = mockTransport();
    const prepared = await prepare(transport, () => Promise.resolve(null));
    await prepared.stop();
    assert.deepEqual(transport.commands.at(-1), [
        "conversation_stop",
        { preparationToken: "prepared" },
    ]);
});

void test("a turn listens only for its own text and completion", async () => {
    const transport = mockTransport();
    const prepared = await prepare(transport, () => Promise.resolve(null));
    const texts: string[] = [];
    let finished = false;
    const generating = prepared
        .generate({ temperature: 0.7 }, (text) => texts.push(text))
        .then((result) => {
            finished = true;
            return result;
        });
    await setImmediate();
    transport.emit("conversation-event", {
        preparationToken: "elsewhere",
        type: "text",
        text: "Wrong window",
    });
    transport.emit("conversation-event", {
        preparationToken: "elsewhere",
        type: "done",
    });
    await setImmediate();
    assert.equal(finished, false);
    assert.deepEqual(texts, []);
    transport.emit("conversation-event", {
        preparationToken: "prepared",
        type: "text",
        text: "Hello",
    });
    transport.emit("conversation-event", {
        preparationToken: "prepared",
        type: "done",
    });
    assert.deepEqual(await generating, summary);
    assert.deepEqual(texts, ["Hello"]);
    assert.equal(transport.handlers.size, 0);
});

void test("a refused finish can be retried", async () => {
    const transport = mockTransport();
    const stoppedValues: boolean[] = [];
    const prepared = await prepare(transport, (token, stopped) => {
        assert.equal(token, "prepared");
        stoppedValues.push(stopped);
        if (stoppedValues.length === 1)
            return Promise.reject(new Error("Refused"));
        return Promise.resolve(null);
    });
    await assert.rejects(prepared.finish(false), /Refused/);
    assert.equal(await prepared.finish(true), null);
    assert.equal(await prepared.finish(false), null);
    assert.deepEqual(stoppedValues, [false, true]);
});
