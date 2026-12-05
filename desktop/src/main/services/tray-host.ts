import { execFile } from "node:child_process";
import { promisify } from "node:util";
import log from "../log";

export type TrayHostStatus = "present" | "absent" | "unknown";

const watcherName = "org.kde.StatusNotifierWatcher";
const watcherPath = "/StatusNotifierWatcher";

const execFileAsync = promisify(execFile);

interface DBusCall {
    dest: string;
    path: string;
    method: string;
    args: string[];
}

const nameHasOwnerCall: DBusCall = {
    dest: "org.freedesktop.DBus",
    path: "/org/freedesktop/DBus",
    method: "org.freedesktop.DBus.NameHasOwner",
    args: [watcherName],
};

const hostRegisteredCall: DBusCall = {
    dest: watcherName,
    path: watcherPath,
    method: "org.freedesktop.DBus.Properties.Get",
    args: [watcherName, "IsStatusNotifierHostRegistered"],
};

const commandsFor = (call: DBusCall): [string, string[]][] => [
    [
        "gdbus",
        [
            "call",
            "--session",
            "--dest",
            call.dest,
            "--object-path",
            call.path,
            "--method",
            call.method,
            ...call.args,
        ],
    ],
    [
        "dbus-send",
        [
            "--session",
            "--print-reply",
            `--dest=${call.dest}`,
            call.path,
            call.method,
            ...call.args.map((arg) => `string:${arg}`),
        ],
    ],
];

const parseBooleanReply = (stdout: string): boolean | undefined => {
    const match =
        /\(\s*<?\s*(true|false)\s*>?\s*,\s*\)|\bboolean\s+(true|false)\b/.exec(
            stdout,
        );
    const value = match?.[1] ?? match?.[2];
    return value === undefined ? undefined : value == "true";
};

const callBoolean = async (call: DBusCall): Promise<boolean | undefined> => {
    for (const [file, args] of commandsFor(call)) {
        try {
            const { stdout } = await execFileAsync(file, args, {
                timeout: 2000,
            });
            const value = parseBooleanReply(stdout);
            if (value !== undefined) return value;
            log.warn(`Unexpected ${file} output for ${call.method}`);
        } catch (e) {
            log.warn(`Could not call ${call.method} using ${file}`, e);
        }
    }
    return undefined;
};

export const detectTrayHost = async (): Promise<TrayHostStatus> => {
    const hasWatcher = await callBoolean(nameHasOwnerCall);
    if (hasWatcher === undefined) return "unknown";
    if (!hasWatcher) return "absent";

    const hasHost = await callBoolean(hostRegisteredCall);
    if (hasHost === undefined) return "unknown";
    return hasHost ? "present" : "absent";
};
