import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import test from "node:test";
import worker from "./src/index.ts";

const origin = "https://photobooks.ente.com";
const host = "https://orders.example";
const orderId = "gid://shopify/Order/123";
const variant = "gid://shopify/ProductVariant/22";

function fixture(
    t,
    orderCurrency = "USD",
    originalAmount = "99.00",
    discountedAmount = originalAmount,
) {
    const records = new Map();
    const jobs = [];
    const calls = { drafts: [], prints: [], fulfillments: [] };
    let bookId;
    const env = {
        BOOK_SECRET: "signing",
        SHOPIFY_CLIENT_ID: "client",
        SHOPIFY_CLIENT_SECRET: "secret",
        SHOPIFY_WEBHOOK_SECRET: "webhook",
        PRODIGI_LIVE_KEY: "live_fixture",
        SHOPIFY_SHOP_DOMAIN: "example.myshopify.com",
        PUBLIC_ORIGIN: host,
        SHOPIFY_LAYFLAT_VARIANT_ID: "22",
        SHOPIFY_SOFTCOVER_VARIANT_ID: "11",
        EVENTS: {
            async send(event) {
                jobs.push(event);
            },
        },
        BOOKS: {
            async head(key) {
                const record = records.get(key);
                if (!record) return;
                const metadata = { ...record };
                delete metadata.body;
                return metadata;
            },
            async get(key, options) {
                const record = records.get(key);
                if (!options?.range || !record?.body) return record;
                const {
                    offset = 0,
                    length = record.size,
                    suffix,
                } = options.range;
                const start =
                    suffix === undefined
                        ? offset
                        : Math.max(0, record.size - suffix);
                const body = record.body.slice(start, start + length);
                return { ...record, body, arrayBuffer: async () => body };
            },
            async delete(key) {
                records.delete(key);
            },
            async put(key, value, { onlyIf }) {
                const prior = records.get(key);
                if (onlyIf?.etagMatches && prior?.etag !== onlyIf.etagMatches)
                    return null;
                if (onlyIf instanceof Headers && prior) return null;
                const object = {
                    etag: crypto.randomUUID(),
                    json: async () => JSON.parse(value),
                };
                records.set(key, object);
                return object;
            },
            async createMultipartUpload(key, { customMetadata }) {
                const uploadId = crypto.randomUUID();
                bookId = key.split("/")[1].split(".")[0];
                records.set(uploadId, { customMetadata, key });
                return { uploadId };
            },
            resumeMultipartUpload(key, uploadId) {
                const upload = records.get(uploadId);
                assert.equal(upload.key, key);
                return {
                    async uploadPart(partNumber, body) {
                        upload.bytes = await new Response(body).arrayBuffer();
                        return { partNumber, etag: "part" };
                    },
                    async complete() {
                        const pdf = {
                            size: upload.bytes.byteLength,
                            arrayBuffer: async () => upload.bytes,
                            customMetadata: upload.customMetadata,
                            body: upload.bytes,
                            httpEtag: '"pdf"',
                        };
                        records.set(key, pdf);
                        return pdf;
                    },
                    async abort() {
                        records.delete(uploadId);
                    },
                };
            },
        },
    };
    const line = () => ({
        id: "line",
        currentQuantity: 1,
        variant: { id: variant },
        customAttributes: [
            { key: "_book_id", value: bookId },
            { key: "Pages", value: "24" },
        ],
        originalUnitPriceSet: {
            presentmentMoney: {
                amount: originalAmount,
                currencyCode: orderCurrency,
            },
        },
        discountedUnitPriceAfterAllDiscountsSet: {
            presentmentMoney: {
                amount: discountedAmount,
                currencyCode: orderCurrency,
            },
        },
    });
    t.mock.method(globalThis, "fetch", async (url, init) => {
        if (url.endsWith("/oauth/access_token"))
            return Response.json({ access_token: "mock" });
        if (url.endsWith("/graphql.json")) {
            const { query, variables } = JSON.parse(init.body);
            if (query.includes("mutation PhotobookCheckout")) {
                calls.drafts.push(variables.input);
                return Response.json({
                    data: {
                        draftOrderCreate: {
                            userErrors: [],
                            draftOrder: {
                                id: "draft",
                                invoiceUrl: "https://shop.example/pay",
                            },
                        },
                    },
                });
            }
            if (query.includes("query PaidPhotobook"))
                return Response.json({
                    data: {
                        draftOrder: {
                            order: {
                                id: orderId,
                                test: false,
                                displayFinancialStatus: "PAID",
                                lineItems: { nodes: [line()] },
                            },
                        },
                    },
                });
            if (query.includes("query OrderForShipment"))
                return Response.json({
                    data: {
                        order: {
                            name: "#200",
                            displayFinancialStatus: "PAID",
                            lineItems: { nodes: [line()] },
                            fulfillmentOrders: {
                                nodes: [
                                    {
                                        id: "fo",
                                        supportedActions: [
                                            { action: "CREATE_FULFILLMENT" },
                                        ],
                                        lineItems: {
                                            nodes: [
                                                {
                                                    id: "fo-line",
                                                    remainingQuantity: 1,
                                                    lineItem: { id: "line" },
                                                },
                                            ],
                                        },
                                    },
                                ],
                            },
                            fulfillments: calls.fulfillments.map(
                                ({ trackingInfo }) => ({
                                    id: "f",
                                    status: "SUCCESS",
                                    trackingInfo: [trackingInfo],
                                    fulfillmentLineItems: {
                                        nodes: [{ lineItem: { id: "line" } }],
                                    },
                                }),
                            ),
                        },
                    },
                });
            assert.match(query, /mutation ShipBook/);
            calls.fulfillments.push(variables.input);
            return Response.json({
                data: {
                    fulfillmentCreate: {
                        fulfillment: { id: "f" },
                        userErrors: [],
                    },
                },
            });
        }
        assert.equal(init.headers["X-API-Key"], "live_fixture");
        if (url === "https://api.prodigi.com/v5/orders") {
            assert.equal(init.headers["Idempotency-Key"], "ente-shopify-123");
            calls.prints.push(JSON.parse(init.body));
            return Response.json({ data: { id: "456" } });
        }
        assert.equal(url, "https://api.prodigi.com/v5/orders/456");
        return Response.json({
            data: {
                id: "456",
                merchantReference: "ente-shopify-123",
                status: "shipped",
                items: [
                    {
                        id: "item",
                        sku: calls.prints[0].items[0].sku,
                        quantity: 1,
                    },
                ],
                shipments: [
                    {
                        status: "shipped",
                        trackingNumber: "TRACK",
                        trackingUrl: "https://carrier.example/track",
                        carrier: "Carrier",
                    },
                ],
            },
        });
    });
    const request = (path, method, body, headers = {}, country) =>
        worker.fetch(
            Object.assign(
                new Request(new URL(path, host), {
                    headers: { Origin: origin, ...headers },
                    method,
                    body,
                }),
                { cf: country ? { country } : undefined },
            ),
            env,
        );
    const webhook = (edit, signature) => {
        const body = JSON.stringify({
            admin_graphql_api_id: orderId,
            financial_status: "paid",
            test: false,
            tags: "ente-photobook",
            shipping_address: {
                name: "Customer",
                address1: "1 Example St",
                city: "Cupertino",
                zip: "95014",
                country_code: "US",
            },
            line_items: [
                {
                    quantity: 1,
                    properties: [{ name: "_book_id", value: bookId }],
                },
            ],
            ...edit,
        });
        return request("/shopify/orders-paid", "POST", body, {
            "X-Shopify-Hmac-Sha256":
                signature ??
                createHmac("sha256", env.SHOPIFY_WEBHOOK_SECRET)
                    .update(body)
                    .digest("base64"),
            "X-Shopify-Shop-Domain": env.SHOPIFY_SHOP_DOMAIN,
            "X-Shopify-Topic": "orders/paid",
        });
    };
    const consume = async (body) => {
        let acknowledged = false;
        await worker.queue(
            {
                messages: [
                    {
                        body,
                        attempts: 1,
                        ack() {
                            acknowledged = true;
                        },
                        retry() {},
                    },
                ],
            },
            env,
        );
        assert.ok(acknowledged);
    };
    return { env, request, calls, jobs, webhook, consume, records };
}

function exportedTail(pages) {
    const header = "%PDF-1.6\n";
    const kids = Array.from(
        { length: pages },
        (_, i) => 7 + 3 * i + " 0 R",
    ).join(" ");
    const tree =
        "2 0 obj\n<< /Type /Pages /Kids [" +
        kids +
        "] /Count " +
        pages +
        " >>\nendobj\n";
    const table =
        "xref\n0 3\n0000000000 65535 f \n0000000000 00000 n \n" +
        String(header.length).padStart(10, "0") +
        " 00000 n \n";
    return (
        header +
        tree +
        table +
        "trailer\n<< /Root 1 0 R >>\nstartxref\n" +
        (header.length + tree.length) +
        "\n%%EOF\n"
    );
}

async function upload(request, pdf, cover = "layflat", title = "Italy Trip") {
    const start = await request(
        "/uploads",
        "POST",
        JSON.stringify({
            pages: 24,
            cover,
            title,
            bytes: pdf.length,
        }),
    );
    assert.equal(start.status, 200);
    const { id, uploadId, token } = await start.json();
    const path = "/uploads/" + id + "?uploadId=" + uploadId;
    const headers = { "X-Upload-Token": token };
    const part = await request(path + "&part=1", "PUT", pdf, {
        ...headers,
        "content-length": String(pdf.length),
    });
    assert.equal(part.status, 200);
    const complete = await request(
        path,
        "POST",
        JSON.stringify([await part.json()]),
        headers,
    );
    assert.equal((await complete.json()).bytes, pdf.length);
    return { id, headers, checkout: "/uploads/" + id + "/checkout" };
}

test("paid draft submits the uploaded book once, dispatch notifies Shopify once, and the PDF and spine title are removed", async (t) => {
    const { request, jobs, webhook, consume, calls, records } = fixture(t);
    const pdf = exportedTail(24);
    const { id, checkout, headers } = await upload(request, pdf);
    assert.equal((await request(checkout, "POST")).status, 403);
    for (let i = 0; i < 2; i++)
        assert.equal(
            (await (await request(checkout, "POST", null, headers)).json())
                .checkout,
            "https://shop.example/pay",
        );
    assert.equal(calls.drafts.length, 1);
    assert.equal(calls.drafts[0].lineItems[0].variantId, variant);
    assert.deepEqual(calls.drafts[0].lineItems[0].priceOverride, {
        amount: "99.00",
        currencyCode: "USD",
    });
    assert.equal(calls.drafts[0].allowDiscountCodesInCheckout, true);
    assert.equal(calls.drafts[0].acceptAutomaticDiscounts, false);
    const draftKey = `orders/${id}/draft.json`;
    const ticket = await records.get(draftKey).json();
    assert.equal(ticket.title, "Italy Trip");
    assert.equal(calls.prints.length, 0);
    assert.equal((await webhook({}, "wrong")).status, 401);
    for (const edit of [
        { test: true },
        { tags: "merch" },
        { financial_status: "pending" },
    ])
        await webhook(edit);
    assert.equal(jobs.length, 0);
    await webhook({});
    const paid = jobs.shift();
    await consume({ ...paid, orderId: "gid://shopify/Order/999" });
    assert.equal(calls.prints.length, 0);
    await consume(paid);
    await consume(paid);
    assert.equal(calls.prints.length, 1);
    const order = calls.prints[0];
    assert.equal(order.submit, true);
    assert.equal(order.items[0].sku, "BOOK-FE-8_3-SQ-LF-G");
    const spine = order.items[0].spineDetails.dynamicSpineDetails;
    assert.equal(spine.spineText, "Italy Trip");
    assert.equal(spine.spineTextFont, "Brandon");
    assert.equal(spine.spineTextSize, 20);
    assert.equal(order.recipient.address.postalOrZipCode, "95014");
    const pdfUrl = new URL(order.items[0].assets[0].url);
    assert.ok(pdfUrl.pathname.includes(id));
    assert.equal((await request(pdfUrl.pathname, "GET")).status, 403);
    assert.equal(await (await request(pdfUrl, "GET")).text(), pdf);
    for (const eventId of ["dispatch", "dispatch", "complete"]) {
        const callback = await request(
            order.callbackUrl,
            "POST",
            JSON.stringify({
                id: eventId,
                type: "com.prodigi.order.status.stage.changed#Complete",
                data: { order: { merchantReference: order.merchantReference } },
            }),
        );
        assert.equal(callback.status, 204);
        await consume(jobs.shift());
    }
    assert.equal(calls.fulfillments.length, 1);
    assert.equal(calls.fulfillments[0].notifyCustomer, true);
    assert.equal(
        calls.fulfillments[0].trackingInfo.url,
        "https://carrier.example/track",
    );
    assert.equal((await request(pdfUrl, "GET")).status, 404);
    delete ticket.title;
    assert.deepEqual(await records.get(draftKey).json(), ticket);
    await consume(paid);
    assert.equal(calls.prints.length, 1);
    assert.deepEqual(await records.get(draftKey).json(), ticket);
});

test("shipment checks preserve the PDF and spine title before dispatch", async (t) => {
    const { request, webhook, consume, jobs, calls, records } = fixture(t);
    const { id, checkout, headers } = await upload(request, exportedTail(24));
    await request(checkout, "POST", null, headers);
    await webhook({});
    await consume(jobs.shift());
    const fetch = globalThis.fetch;
    t.mock.method(globalThis, "fetch", async (url, init) => {
        const response = await fetch(url, init);
        if (url !== "https://api.prodigi.com/v5/orders/456") return response;
        const value = await response.json();
        value.data.status = "in_progress";
        value.data.shipments = [];
        return Response.json(value);
    });
    await consume({
        type: "shipment",
        bookId: id,
        reference: "ente-shopify-123",
        event: { id: "processing", dispatch: false },
    });
    assert.equal(records.has(`books/${id}.pdf`), true);
    assert.equal(
        (await records.get(`orders/${id}/draft.json`).json()).title,
        "Italy Trip",
    );
    assert.equal(calls.fulfillments.length, 0);
});

for (const failure of [
    "PDF deletion failure",
    "title read failure",
    "title write failure",
    "concurrent change",
    "lost write response",
]) {
    test(`shipment cleanup recovers from ${failure} without repeating fulfillment`, async (t) => {
        const { env, request, jobs, webhook, consume, calls, records } =
            fixture(t);
        const { id, checkout, headers } = await upload(
            request,
            exportedTail(24),
        );
        await request(checkout, "POST", null, headers);
        await webhook({});
        await consume(jobs.shift());
        const draftKey = `orders/${id}/draft.json`;
        const pdfKey = `books/${id}.pdf`;
        const expectedTicket = await records.get(draftKey).json();
        delete expectedTicket.title;
        const get = env.BOOKS.get.bind(env.BOOKS);
        const put = env.BOOKS.put.bind(env.BOOKS);
        const remove = env.BOOKS.delete.bind(env.BOOKS);
        let fail = true;
        t.mock.method(env.BOOKS, "delete", async (key) => {
            if (key === pdfKey && fail && failure === "PDF deletion failure") {
                fail = false;
                throw new Error("Bucket unavailable");
            }
            return remove(key);
        });
        t.mock.method(env.BOOKS, "get", async (key, options) => {
            if (
                key === draftKey &&
                !records.has(pdfKey) &&
                fail &&
                failure === "title read failure"
            ) {
                fail = false;
                throw new Error("Bucket unavailable");
            }
            return get(key, options);
        });
        t.mock.method(env.BOOKS, "put", async (key, value, options) => {
            if (key === draftKey && fail) {
                fail = false;
                if (failure === "title write failure")
                    throw new Error("Bucket unavailable");
                if (failure === "lost write response") {
                    await put(key, value, options);
                    throw new Error("Response lost");
                }
                const ticket = await records.get(key).json();
                await put(key, JSON.stringify({ ...ticket, updated: true }), {
                    onlyIf: { etagMatches: records.get(key).etag },
                });
            }
            return put(key, value, options);
        });
        const shipment = {
            type: "shipment",
            bookId: id,
            reference: "ente-shopify-123",
            event: { id: "dispatch", dispatch: true },
        };
        let acknowledged = false;
        let retry;
        await worker.queue(
            {
                messages: [
                    {
                        body: shipment,
                        attempts: 1,
                        ack() {
                            acknowledged = true;
                        },
                        retry(options) {
                            retry = options;
                        },
                    },
                ],
            },
            env,
        );
        assert.equal(acknowledged, false);
        assert.deepEqual(retry, { delaySeconds: 30 });
        assert.equal(records.has(pdfKey), failure === "PDF deletion failure");
        assert.equal(
            (await records.get(draftKey).json()).title,
            failure === "lost write response" ? undefined : "Italy Trip",
        );
        await consume(shipment);
        await consume(shipment);
        const ticket = await records.get(draftKey).json();
        assert.equal(Object.hasOwn(ticket, "title"), false);
        if (failure === "concurrent change") expectedTicket.updated = true;
        assert.deepEqual(ticket, expectedTicket);
        assert.equal(records.has(pdfKey), false);
        assert.equal(calls.fulfillments.length, 1);
        assert.equal(calls.prints.length, 1);
    });
}

for (const [name, title] of [
    ["empty", ""],
    ["whitespace-only", " \t\n "],
]) {
    test(`${name} spine titles complete checkout and print without spine text`, async (t) => {
        const { request, jobs, webhook, consume, calls, records } = fixture(t);
        const { id, checkout, headers } = await upload(
            request,
            exportedTail(24),
            "layflat",
            title,
        );
        assert.equal(records.get(`books/${id}.pdf`).customMetadata.title, "");
        assert.equal(
            (await request(checkout, "POST", null, headers)).status,
            200,
        );
        await webhook({});
        await consume(jobs.shift());
        assert.equal(calls.prints.length, 1);
        const spine = calls.prints[0].items[0].spineDetails.dynamicSpineDetails;
        assert.equal(Object.hasOwn(spine, "spineText"), false);
        assert.equal(spine.spineColorHex, "#FFFFFF");
        await consume({
            type: "shipment",
            bookId: id,
            reference: "ente-shopify-123",
            event: { id: "dispatch", dispatch: true },
        });
        assert.equal(records.has(`books/${id}.pdf`), false);
        assert.equal(
            Object.hasOwn(
                await records.get(`orders/${id}/draft.json`).json(),
                "title",
            ),
            false,
        );
    });
}

test("creates and fulfills a fixed EUR checkout regardless of shipping country", async (t) => {
    const { request, calls, records, webhook, jobs, consume } = fixture(
        t,
        "EUR",
    );
    const { id, checkout, headers } = await upload(request, exportedTail(24));
    const destination = {
        countryCode: "US",
        postalCode: "10001",
    };
    assert.equal(
        (
            await request(
                checkout,
                "POST",
                JSON.stringify(destination),
                headers,
                "DE",
            )
        ).status,
        200,
    );
    assert.equal(calls.drafts[0].presentmentCurrencyCode, "EUR");
    assert.deepEqual(calls.drafts[0].lineItems[0].priceOverride, {
        amount: "99.00",
        currencyCode: "EUR",
    });
    assert.equal(
        (await records.get(`orders/${id}/draft.json`).json()).currency,
        "EUR",
    );
    assert.equal(
        (
            await request(
                checkout,
                "POST",
                JSON.stringify({ ...destination, currency: "USD" }),
                headers,
            )
        ).status,
        200,
    );
    assert.equal(calls.drafts.length, 1);
    await webhook({});
    const paid = jobs.shift();
    await consume(paid);
    await consume(paid);
    assert.equal(calls.prints.length, 1);
});

for (const [country, clientCurrency, expectedCurrency] of [
    ["DE", "USD", "EUR"],
    ["GB", "USD", "EUR"],
    ["CH", "USD", "EUR"],
    ["CY", "USD", "EUR"],
    ["US", "EUR", "USD"],
    ["IN", "EUR", "USD"],
    ["XX", "EUR", "USD"],
    [undefined, "EUR", "USD"],
    ["DE", undefined, "EUR"],
    [undefined, "GBP", "USD"],
]) {
    test(`uses ${expectedCurrency} for Cloudflare country ${country} despite client currency ${clientCurrency}`, async (t) => {
        const { request, calls, records } = fixture(t);
        const { id, checkout, headers } = await upload(
            request,
            exportedTail(24),
        );
        const destination = {
            countryCode: expectedCurrency === "EUR" ? "US" : "DE",
            postalCode: "10001",
            currency: clientCurrency,
        };
        assert.equal(
            (
                await request(
                    checkout,
                    "POST",
                    JSON.stringify(destination),
                    headers,
                    country,
                )
            ).status,
            200,
        );
        assert.equal(calls.drafts[0].presentmentCurrencyCode, expectedCurrency);
        assert.deepEqual(calls.drafts[0].lineItems[0].priceOverride, {
            amount: "99.00",
            currencyCode: expectedCurrency,
        });
        assert.equal(
            (await records.get(`orders/${id}/draft.json`).json()).currency,
            expectedCurrency,
        );
    });
}

test("fulfills existing USD tickets without a saved currency", async (t) => {
    const { request, records, webhook, jobs, consume, calls } = fixture(t);
    const { id, checkout, headers } = await upload(request, exportedTail(24));
    await request(checkout, "POST", null, headers);
    const record = records.get(`orders/${id}/draft.json`);
    const ticket = await record.json();
    delete ticket.currency;
    record.json = async () => ticket;
    await webhook({});
    await consume(jobs.shift());
    assert.equal(calls.prints.length, 1);
});

for (const [currency, discountedAmount] of [
    ["USD", "79.20"],
    ["USD", "0.00"],
    ["EUR", "79.20"],
    ["EUR", "0.00"],
]) {
    test(`prints a paid ${currency} 99.00 book discounted to ${discountedAmount} once`, async (t) => {
        const { request, webhook, jobs, consume, calls } = fixture(
            t,
            currency,
            "99.00",
            discountedAmount,
        );
        const { checkout, headers } = await upload(request, exportedTail(24));
        assert.equal(
            (
                await request(
                    checkout,
                    "POST",
                    null,
                    headers,
                    currency === "EUR" ? "DE" : "US",
                )
            ).status,
            200,
        );
        await webhook({});
        const paid = jobs.shift();
        await consume(paid);
        await consume(paid);
        assert.equal(calls.prints.length, 1);
    });
}

for (const [currency, orderCurrency, originalAmount, discountedAmount] of [
    ["EUR", "USD", "99.00"],
    ["USD", "EUR", "99.00"],
    ["EUR", "EUR", "98.99"],
    ["USD", "USD", "100.00", "99.00"],
]) {
    test(`does not print a ${currency} 99.00 book with original price ${orderCurrency} ${originalAmount}`, async (t) => {
        const { env, request, webhook, jobs, calls } = fixture(
            t,
            orderCurrency,
            originalAmount,
            discountedAmount,
        );
        const { checkout, headers } = await upload(request, exportedTail(24));
        await request(
            checkout,
            "POST",
            JSON.stringify({
                countryCode: "DE",
                postalCode: "10115",
            }),
            headers,
            currency === "EUR" ? "DE" : "US",
        );
        await webhook({});
        const ack = t.mock.fn();
        const retry = t.mock.fn();
        await worker.queue(
            { messages: [{ body: jobs.shift(), attempts: 1, ack, retry }] },
            env,
        );
        assert.equal(ack.mock.callCount(), 0);
        assert.equal(retry.mock.callCount(), 1);
        assert.equal(calls.prints.length, 0);
    });
}

for (const status of ["PENDING", "PARTIALLY_PAID", "AUTHORIZED"]) {
    test(`does not print a discounted book when Shopify reports ${status}`, async (t) => {
        const { env, request, webhook, jobs, calls } = fixture(
            t,
            "USD",
            "99.00",
            "79.20",
        );
        const { checkout, headers } = await upload(request, exportedTail(24));
        await request(checkout, "POST", null, headers);
        await webhook({});
        const fetch = globalThis.fetch;
        t.mock.method(globalThis, "fetch", async (url, init) => {
            const response = await fetch(url, init);
            if (!url.endsWith("/graphql.json")) return response;
            const value = await response.json();
            value.data.draftOrder.order.displayFinancialStatus = status;
            return Response.json(value);
        });
        const ack = t.mock.fn();
        const retry = t.mock.fn();
        await worker.queue(
            { messages: [{ body: jobs.shift(), attempts: 1, ack, retry }] },
            env,
        );
        assert.equal(ack.mock.callCount(), 0);
        assert.equal(retry.mock.callCount(), 1);
        assert.equal(calls.prints.length, 0);
    });
}

test("reports prices and validates the live key and page count before charging", async (t) => {
    const { env, request, calls } = fixture(t);
    const spec = { cover: "softcover", pages: 100, bytes: 123, title: "Trip" };
    assert.deepEqual(await (await request("/checkout", "GET")).json(), {
        prices: { layflat: "99.00", softcover: "49.00" },
    });
    assert.equal(
        (
            await request(
                "/uploads",
                "POST",
                JSON.stringify({ ...spec, cover: "layflat", pages: 22 }),
            )
        ).status,
        400,
    );
    assert.equal(
        (
            await request(
                "/uploads",
                "POST",
                JSON.stringify({ ...spec, pages: 102 }),
            )
        ).status,
        400,
    );
    const bad = await upload(request, exportedTail(26), "softcover");
    assert.equal(
        (await request(bad.checkout, "POST", null, bad.headers)).status,
        422,
    );
    const good = await upload(request, exportedTail(24), "softcover");
    assert.equal(
        (await request(good.checkout, "POST", null, bad.headers)).status,
        403,
    );
    const destination = { countryCode: "NL", postalCode: "1012 JS" };
    assert.equal(
        (
            await request(
                good.checkout,
                "POST",
                JSON.stringify(destination),
                good.headers,
            )
        ).status,
        200,
    );
    assert.deepEqual(calls.drafts[0].shippingAddress, {
        countryCode: "NL",
        zip: "1012 JS",
    });
    assert.equal(
        calls.drafts[0].lineItems[0].variantId,
        "gid://shopify/ProductVariant/" + env.SHOPIFY_SOFTCOVER_VARIANT_ID,
    );
    assert.equal(calls.drafts[0].lineItems[0].priceOverride.amount, "49.00");
    env.PRODIGI_LIVE_KEY = "sandbox_fixture";
    assert.equal(
        (await request("/uploads", "POST", JSON.stringify(spec))).status,
        503,
    );
    assert.equal(calls.prints.length, 0);
});

test("delivery check requires a Standard quote for the selected book and distinguishes outages", async (t) => {
    const { request, records } = fixture(t);
    const body = JSON.stringify({
        cover: "softcover",
        pages: 36,
        destination: { countryCode: "NL", postalCode: "1012 JS" },
    });
    let quote = Response.json({ data: { options: [{ method: "Standard" }] } });
    t.mock.method(globalThis, "fetch", async (url, init) => {
        assert.equal(url, "https://api.prodigi.com/v5/quotes/shipping");
        assert.equal(init.headers["X-API-Key"], "live_fixture");
        assert.deepEqual(JSON.parse(init.body), {
            destination: { countryCode: "NL", postalOrZipCode: "1012 JS" },
            items: [
                {
                    catalogueVariantId: "BOOK-FE-8_3-SQ-SOFT-G",
                    quantity: 1,
                    assets: [{ printArea: "default", pageCount: 36 }],
                },
            ],
        });
        return quote;
    });
    assert.equal((await request("/checkout", "POST", body)).status, 204);
    quote = Response.json({ data: { options: [{ method: "Express" }] } });
    assert.equal((await request("/checkout", "POST", body)).status, 422);
    quote = Response.json({ type: "quote_unavailable" }, { status: 422 });
    assert.equal((await request("/checkout", "POST", body)).status, 422);
    quote = Response.json({}, { status: 503 });
    assert.equal((await request("/checkout", "POST", body)).status, 503);
    assert.equal(records.size, 0);
});

function cleanupFixture(t) {
    const { env, records, jobs, consume } = fixture(t);
    const scheduledTime = Date.UTC(2026, 10, 17, 3);
    const cutoff = "2026-11-10T03:00:00.000Z";
    const drafts = new Map();
    const ids = [];
    const deleted = [];
    const deleteResponses = new Map();
    function addDraft(overrides = {}) {
        const id = "gid://shopify/DraftOrder/" + (ids.length + 1);
        const bookId = crypto.randomUUID();
        const draftKey = "orders/" + bookId + "/draft.json";
        const pdfKey = "books/" + bookId + ".pdf";
        ids.push(id);
        drafts.set(id, {
            id,
            createdAt: cutoff,
            status: "OPEN",
            order: null,
            tags: ["ente-photobook"],
            lineItems: {
                nodes: [
                    { customAttributes: [{ key: "_book_id", value: bookId }] },
                ],
            },
            ...overrides,
        });
        records.set(draftKey, {
            json: async () => ({
                shop: env.SHOPIFY_SHOP_DOMAIN,
                draftId: id,
                title: "Italy Trip",
            }),
        });
        records.set(pdfKey, {});
        return { id, bookId, draftKey, pdfKey };
    }
    t.mock.method(globalThis, "fetch", async (url, init) => {
        if (url.endsWith("/oauth/access_token"))
            return Response.json({ access_token: "mock" });
        const { query, variables } = JSON.parse(init.body);
        if (query.includes("query AbandonedPhotobooks(")) {
            assert.ok(variables.filter.includes(cutoff));
            assert.ok(variables.filter.includes("tag:ente-photobook"));
            const start = ids.indexOf(variables.after) + 1;
            const page = ids
                .slice(start)
                .filter((id) => drafts.has(id))
                .slice(0, 2);
            return Response.json({
                data: {
                    draftOrders: {
                        nodes: page.map((id) => ({ id })),
                        pageInfo: {
                            hasNextPage: page.length === 2,
                            endCursor: page.at(-1),
                        },
                    },
                },
            });
        }
        if (query.includes("query AbandonedPhotobook(")) {
            return Response.json({
                data: { draftOrder: drafts.get(variables.id) ?? null },
            });
        }
        assert.match(query, /mutation DeleteAbandonedPhotobook/);
        if (deleteResponses.has(variables.id))
            return Response.json({
                data: { draftOrderDelete: deleteResponses.get(variables.id) },
            });
        assert.ok(drafts.delete(variables.id));
        deleted.push(variables.id);
        return Response.json({
            data: {
                draftOrderDelete: { deletedId: variables.id, userErrors: [] },
            },
        });
    });
    return {
        env,
        records,
        jobs,
        consume,
        deleteResponses,
        deleted,
        addDraft,
        run: () => worker.scheduled({ scheduledTime }, env),
    };
}

test("daily cleanup deletes only confirmed unpaid photobook drafts aged seven days across pages", async (t) => {
    const { records, deleted, addDraft, run } = cleanupFixture(t);
    const open = addDraft();
    const invoiced = addDraft({ status: "INVOICE_SENT" });
    const keep = [
        addDraft({ createdAt: "2026-11-10T03:00:00.001Z" }),
        addDraft({ status: "COMPLETED" }),
        addDraft({ order: { id: orderId } }),
        addDraft({ tags: ["merch"] }),
        addDraft({ order: undefined }),
    ];
    const paid = addDraft();
    records.set("orders/" + paid.bookId + "/result.json", {});
    const foreign = addDraft();
    records.set(foreign.draftKey, {
        json: async () => ({
            shop: "elsewhere.myshopify.com",
            draftId: foreign.id,
        }),
    });
    const copied = addDraft();
    records.set(copied.draftKey, {
        json: async () => ({
            shop: "example.myshopify.com",
            draftId: foreign.id,
        }),
    });
    await run();
    assert.deepEqual(deleted, [open.id, invoiced.id]);
    for (const { draftKey, pdfKey } of [open, invoiced]) {
        assert.ok(!records.has(pdfKey) && !records.has(draftKey));
    }
    for (const { draftKey, pdfKey } of [...keep, paid, foreign, copied]) {
        assert.ok(records.has(pdfKey) && records.has(draftKey));
    }
    await run();
    assert.deepEqual(deleted, [open.id, invoiced.id]);
});

test("unconfirmed Shopify deletion preserves both files and cleanup continues with the next draft", async (t) => {
    const { records, deleteResponses, addDraft, deleted, run } =
        cleanupFixture(t);
    const first = addDraft();
    const second = addDraft();
    const wrongId = addDraft();
    deleteResponses.set(first.id, {
        deletedId: null,
        userErrors: [{ message: "Draft could not be deleted" }],
    });
    deleteResponses.set(wrongId.id, { deletedId: first.id, userErrors: [] });
    await assert.rejects(run, /cleanup failed for 2/);
    assert.ok(records.has(first.draftKey) && records.has(first.pdfKey));
    assert.ok(records.has(wrongId.draftKey) && records.has(wrongId.pdfKey));
    assert.deepEqual(deleted, [second.id]);
    assert.ok(!records.has(second.draftKey) && !records.has(second.pdfKey));
});

test("a bucket failure after Shopify confirms deletion retries only the matching files", async (t) => {
    const { env, records, jobs, consume, deleted, addDraft, run } =
        cleanupFixture(t);
    const draft = addDraft();
    t.mock.method(env.BOOKS, "delete").mock.mockImplementationOnce(() => {
        throw new Error("Bucket unavailable");
    }, 1);
    await assert.rejects(run, /cleanup failed for 1/);
    assert.deepEqual(deleted, [draft.id]);
    assert.ok(records.has(draft.draftKey) && !records.has(draft.pdfKey));
    assert.equal(jobs.length, 1);
    await consume(jobs[0]);
    await consume(jobs[0]);
    assert.ok(!records.has(draft.draftKey) && !records.has(draft.pdfKey));
    assert.deepEqual(deleted, [draft.id]);
});

test("editor requests enforce origins, preflight headers, and invalid book inputs", async (t) => {
    const { env, request, records } = fixture(t);
    assert.equal(
        (
            await request("/checkout", "GET", undefined, {
                Origin: "https://other.example",
            })
        ).status,
        403,
    );
    assert.equal(
        (await worker.fetch(new Request(host + "/checkout"), env)).status,
        403,
    );
    const preflight = await request("/uploads", "OPTIONS");
    assert.equal(preflight.status, 204);
    assert.equal(preflight.headers.get("Access-Control-Allow-Origin"), origin);
    assert.equal(
        preflight.headers.get("Access-Control-Allow-Headers"),
        "Content-Type, X-Upload-Token",
    );
    for (const input of [
        "{",
        "null",
        "{}",
        "[]",
        JSON.stringify({ cover: "unknown", pages: 24 }),
        JSON.stringify({ cover: "layflat", pages: 24, bytes: 123 }),
        JSON.stringify({
            cover: "layflat",
            pages: 24,
            bytes: 123,
            title: null,
        }),
        JSON.stringify({ cover: "layflat", pages: 24, bytes: 123, title: 123 }),
        JSON.stringify({
            cover: "layflat",
            pages: 24,
            bytes: 123,
            title: "x".repeat(151),
        }),
        JSON.stringify({
            cover: "layflat",
            pages: 24,
            bytes: 2 * 1024 ** 3 + 1,
            title: "Trip",
        }),
    ]) {
        assert.equal(
            (await request("/uploads", "POST", input)).status,
            400,
            input,
        );
    }
    for (const input of [
        "{",
        "null",
        "{}",
        JSON.stringify({ cover: "layflat", pages: 24, destination: null }),
    ]) {
        assert.equal(
            (await request("/checkout", "POST", input)).status,
            400,
            input,
        );
    }
    assert.equal(records.size, 0);
});

test("multipart uploads reject invalid tokens, lengths, and incomplete parts, and support cancellation", async (t) => {
    const { request, records } = fixture(t);
    const pdf = exportedTail(24);
    const start = await request(
        "/uploads",
        "POST",
        JSON.stringify({
            cover: "layflat",
            pages: 24,
            bytes: pdf.length,
            title: "Trip",
        }),
    );
    const { id, uploadId, token } = await start.json();
    const path = `/uploads/${id}?uploadId=${uploadId}`;
    const headers = { "X-Upload-Token": token };
    assert.equal((await request(path, "POST", "[]")).status, 403);
    assert.equal(
        (await request(path, "POST", "[]", { "X-Upload-Token": "0.123.bad" }))
            .status,
        403,
    );
    assert.equal(
        (
            await request(path + "&part=0", "PUT", pdf, {
                ...headers,
                "Content-Length": String(pdf.length),
            })
        ).status,
        400,
    );
    assert.equal(
        (
            await request(path + "&part=1", "PUT", pdf, {
                ...headers,
                "Content-Length": "1",
            })
        ).status,
        400,
    );
    assert.equal((await request(path, "POST", "[]", headers)).status, 400);
    assert.equal(
        (await request(path, "POST", '[{"partNumber":1}]', headers)).status,
        400,
    );
    assert.equal(
        (await request(path, "DELETE", undefined, headers)).status,
        204,
    );
    assert.equal(records.has(uploadId), false);
});

test("signed PDFs support HEAD and byte ranges and reject expired or modified links", async (t) => {
    const { request, webhook, consume, jobs, calls } = fixture(t);
    const pdf = exportedTail(24);
    const { checkout, headers } = await upload(request, pdf);
    await request(checkout, "POST", null, headers);
    await webhook({});
    await consume(jobs.shift());
    const url = new URL(calls.prints[0].items[0].assets[0].url);
    const head = await request(url, "HEAD");
    assert.equal(head.status, 200);
    assert.equal(head.headers.get("Content-Length"), String(pdf.length));
    assert.equal(await head.text(), "");
    for (const [range, expected, start] of [
        ["bytes=0-7", pdf.slice(0, 8), 0],
        ["bytes=-6", pdf.slice(-6), pdf.length - 6],
        ["bytes=7-", pdf.slice(7), 7],
    ]) {
        const response = await request(url, "GET", undefined, { Range: range });
        assert.equal(response.status, 206);
        assert.equal(
            response.headers.get("Content-Range"),
            `bytes ${start}-${start + expected.length - 1}/${pdf.length}`,
        );
        assert.equal(await response.text(), expected);
    }
    for (const range of [
        "bytes=999999-",
        "bytes=9-1",
        "bytes=0-1,4-5",
        "bad",
    ]) {
        assert.equal(
            (await request(url, "GET", undefined, { Range: range })).status,
            416,
        );
    }
    const expired = new URL(url);
    expired.searchParams.set("expires", "0000000000");
    assert.equal((await request(expired, "GET")).status, 403);
    const modified = new URL(url);
    modified.searchParams.set("sig", "0".repeat(64));
    assert.equal((await request(modified, "GET")).status, 403);
    modified.searchParams.delete("sig");
    assert.equal((await request(modified, "GET")).status, 403);
});

test("checkout leases prevent duplicates and failed Shopify creation releases the lease", async (t) => {
    const { request, records, calls } = fixture(t);
    const { id, checkout, headers } = await upload(request, exportedTail(24));
    const key = `orders/${id}/draft.json`;
    records.set(key, {
        etag: "pending",
        json: async () => ({ until: Date.now() + 60000 }),
    });
    assert.equal((await request(checkout, "POST", null, headers)).status, 409);
    assert.equal(calls.drafts.length, 0);
    records.delete(key);
    const fetch = globalThis.fetch;
    let fail = true;
    t.mock.method(globalThis, "fetch", async (url, init) => {
        if (
            fail &&
            String(url).endsWith("/graphql.json") &&
            JSON.parse(init.body).query.includes("mutation PhotobookCheckout")
        ) {
            return Response.json({
                data: {
                    draftOrderCreate: {
                        draftOrder: null,
                        userErrors: [{ message: "Shopify unavailable" }],
                    },
                },
            });
        }
        return fetch(url, init);
    });
    assert.equal((await request(checkout, "POST", null, headers)).status, 503);
    assert.deepEqual(await records.get(key).json(), {});
    fail = false;
    assert.equal((await request(checkout, "POST", null, headers)).status, 200);
    assert.equal(calls.drafts.length, 1);
});

test("paid webhooks ignore missing book IDs and retry missing delivery addresses", async (t) => {
    const { request, webhook, jobs, calls } = fixture(t);
    const { checkout, headers } = await upload(request, exportedTail(24));
    await request(checkout, "POST", null, headers);
    assert.equal(
        (await webhook({ line_items: [{ quantity: 1, properties: [] }] }))
            .status,
        204,
    );
    assert.equal(jobs.length, 0);
    assert.equal((await webhook({ shipping_address: null })).status, 503);
    assert.equal(jobs.length, 0);
    assert.equal(calls.prints.length, 0);
});

test("shipment callbacks use authenticated legacy tracking and update an existing fulfillment", async (t) => {
    const { request, webhook, consume, jobs, calls } = fixture(t);
    const { checkout, headers } = await upload(request, exportedTail(24));
    await request(checkout, "POST", null, headers);
    await webhook({});
    await consume(jobs.shift());
    const fetch = globalThis.fetch;
    let trackingNumber = "FIRST";
    const updates = [];
    t.mock.method(globalThis, "fetch", async (url, init) => {
        if (url instanceof URL) {
            assert.equal(
                url.origin + url.pathname,
                "https://api.prodigi.com/v4.0/orders",
            );
            assert.equal(
                url.searchParams.get("merchantReferences"),
                "ente-shopify-123",
            );
            assert.equal(init.headers["X-API-Key"], "fixture");
            return Response.json({
                hasMore: false,
                orders: [
                    {
                        merchantReference: "ente-shopify-123",
                        items: [
                            {
                                id: "item",
                                sku: calls.prints[0].items[0].sku,
                                copies: 1,
                            },
                        ],
                        shipments: [
                            {
                                status: "Shipped",
                                items: [{ itemId: "item" }],
                                carrier: { name: "Carrier" },
                                tracking: {
                                    number: trackingNumber,
                                    url: `https://carrier.example/${trackingNumber}`,
                                },
                            },
                        ],
                    },
                ],
            });
        }
        if (url.endsWith("/graphql.json")) {
            const { query, variables } = JSON.parse(init.body);
            if (query.includes("mutation TrackBook")) {
                updates.push(variables);
                calls.fulfillments[0].trackingInfo = variables.tracking;
                return Response.json({
                    data: {
                        fulfillmentTrackingInfoUpdate: {
                            fulfillment: { id: "f" },
                            userErrors: [],
                        },
                    },
                });
            }
        }
        const response = await fetch(url, init);
        if (url === "https://api.prodigi.com/v5/orders/456") {
            const value = await response.json();
            value.data.shipments = [{ status: "shipped" }];
            return Response.json(value);
        }
        return response;
    });
    const callbackUrl = calls.prints[0].callbackUrl;
    for (const number of ["FIRST", "SECOND"]) {
        trackingNumber = number;
        assert.equal(
            (
                await request(
                    callbackUrl,
                    "POST",
                    JSON.stringify({
                        id: number,
                        type: "com.prodigi.order.shipments.shipment#Complete",
                        data: {
                            order: { merchantReference: "ente-shopify-123" },
                        },
                    }),
                )
            ).status,
            204,
        );
        await consume(jobs.shift());
    }
    assert.equal(calls.fulfillments.length, 1);
    assert.equal(updates.length, 1);
    assert.equal(updates[0].id, "f");
    assert.deepEqual(updates[0].tracking, {
        number: "SECOND",
        company: "Carrier",
        url: "https://carrier.example/SECOND",
    });
    const invalid = new URL(callbackUrl);
    invalid.searchParams.delete("sig");
    assert.equal((await request(invalid, "POST", "{}")).status, 403);
    for (const body of ["{", "null", "{}", '{"id":"event","type":"other"}']) {
        assert.equal((await request(callbackUrl, "POST", body)).status, 400);
    }
});

test("shipment work with a pending receipt is retried without acknowledging or printing", async (t) => {
    const { env, calls } = fixture(t);
    let acknowledged = false;
    let retry;
    await worker.queue(
        {
            messages: [
                {
                    body: {
                        type: "shipment",
                        bookId: crypto.randomUUID(),
                        reference: "ente-shopify-123",
                        event: { id: "dispatch", dispatch: true },
                    },
                    attempts: 3,
                    ack() {
                        acknowledged = true;
                    },
                    retry(options) {
                        retry = options;
                    },
                },
            ],
        },
        env,
    );
    assert.equal(acknowledged, false);
    assert.deepEqual(retry, { delaySeconds: 120 });
    assert.equal(calls.prints.length, 0);
    assert.equal(calls.fulfillments.length, 0);
});
