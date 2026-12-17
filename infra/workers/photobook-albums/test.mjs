import assert from "node:assert/strict";
import test from "node:test";
import worker from "./src/index.ts";

const origin = "https://photobook-albums.ente.com";
const headers = {
    "X-Auth-Access-Token": "photobook_fixture",
    "CF-Connecting-IP": "192.0.2.1",
};

for (const [path, kind] of [
    ["preview", "thumbnail"],
    ["download", "download"],
]) {
    test(`${path} authenticates with Museum and streams encrypted bytes from storage`, async (t) => {
        const storage = "https://storage.test/file";
        const requests = [];
        t.mock.method(globalThis, "fetch", async (input, init) => {
            const request = new Request(input, init);
            requests.push(request);
            return request.url === storage
                ? new Response("encrypted")
                : Response.json({ url: storage });
        });
        const response = await worker.fetch(
            new Request(`${origin}/${path}/?fileID=42`, { headers }),
        );
        assert.equal(await response.text(), "encrypted");
        assert.match(response.headers.get("Cache-Control"), /no-store/);
        assert.deepEqual(
            requests.map((r) => r.url),
            [`https://api.ente.com/photobook/files/${kind}/v3/42`, storage],
        );
        assert.equal(
            requests[0].headers.get("X-Auth-Access-Token"),
            "photobook_fixture",
        );
        assert.equal(requests[0].headers.get("X-Forwarded-For"), "192.0.2.1");
        assert.equal(requests[0].redirect, "manual");
        assert.equal(requests[1].headers.get("X-Auth-Access-Token"), null);
    });
}

test("a rejected token stops the download at Museum", async (t) => {
    const fetch = t.mock.method(
        globalThis,
        "fetch",
        async () => new Response(null, { status: 401 }),
    );
    const response = await worker.fetch(
        new Request(`${origin}/download/?fileID=42`, { headers }),
    );
    assert.equal(response.status, 401);
    assert.equal(response.headers.get("Access-Control-Allow-Origin"), "*");
    assert.equal(fetch.mock.callCount(), 1);
});

test("preflight allows the Photobook token and invalid requests stay local", async (t) => {
    const fetch = t.mock.method(globalThis, "fetch", () =>
        assert.fail("unexpected request"),
    );
    const url = `${origin}/preview/?fileID=42`;
    const preflight = await worker.fetch(
        new Request(url, { method: "OPTIONS" }),
    );
    assert.equal(preflight.status, 200);
    assert.match(
        preflight.headers.get("Access-Control-Allow-Headers"),
        /X-Auth-Access-Token/,
    );
    for (const [request, status] of [
        [new Request(url), 401],
        [new Request(url, { method: "POST", headers }), 405],
        [new Request(`${origin}/diff/?fileID=42`, { headers }), 404],
        [new Request(`${origin}/preview/?fileID=abc`, { headers }), 400],
    ]) {
        assert.equal((await worker.fetch(request)).status, status);
    }
    assert.equal(fetch.mock.callCount(), 0);
});
