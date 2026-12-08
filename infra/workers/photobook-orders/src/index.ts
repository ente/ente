interface Env {
    BOOKS: R2Bucket;
    EVENTS: Queue<BookEvent>;
    PUBLIC_ORIGIN: string;
    BOOK_SECRET: string;
    SHOPIFY_SHOP_DOMAIN: string;
    SHOPIFY_CLIENT_ID: string;
    SHOPIFY_CLIENT_SECRET: string;
    SHOPIFY_WEBHOOK_SECRET: string;
    SHOPIFY_LAYFLAT_VARIANT_ID: string;
    SHOPIFY_SOFTCOVER_VARIANT_ID: string;
    PRODIGI_LIVE_KEY: string;
}

interface Product {
    sku: string;
    minPages: number;
    price: string;
}

interface Destination {
    countryCode: string;
    postalCode: string;
}

interface Book {
    cover: string;
    pages: number;
    bytes: number;
    title: string;
}

interface BookMetadata {
    cover: string;
    pages: string;
    bytes: string;
    title: string;
}

interface Ticket {
    checkout: string;
    draftId: string;
    shop: string;
    cover: string;
    variantId: string;
    pages: number;
    price: string;
    currency?: "USD" | "EUR";
    title?: string;
}

interface Receipt {
    shopifyOrderId: string;
    prodigiOrderId: string;
    reference: string;
    sku: string;
    pages: number;
    bookId: string;
}

interface Address {
    name: string;
    line1: string;
    line2: string | undefined;
    townOrCity: string;
    stateOrCounty: string | undefined;
    postalOrZipCode: string;
    countryCode: string;
}

interface ShipmentEvent {
    id: string;
    dispatch: boolean;
    trackingNumber: string | undefined;
    trackingUrl: string | undefined;
}

type BookEvent =
    | { type: "paid"; bookId: string; orderId: string; address: Address }
    | { type: "deleted-draft"; bookId: string; draftId: string }
    | {
          type: "shipment";
          bookId: string;
          reference: string | undefined;
          event: ShipmentEvent;
      };

interface ShipmentState {
    until?: number;
    lastEventId?: string | undefined;
    fulfillmentId?: string | undefined;
    done?: boolean;
    busy?: boolean;
    message?: string;
}

interface TrackingInfo {
    number: string;
    company?: string;
    url?: string;
}

interface ShopifyLine {
    id: string;
    currentQuantity: number;
    variant: { id: string } | null;
    customAttributes: { key: string; value: string }[];
    discountedUnitPriceAfterAllDiscountsSet: {
        presentmentMoney: { amount: string; currencyCode: string };
    };
}

interface ShopifyOrder {
    id: string;
    name: string;
    test: boolean;
    cancelledAt: string | null;
    displayFinancialStatus: string;
    lineItems: { nodes: ShopifyLine[] };
    fulfillmentOrders: {
        nodes: {
            id: string;
            supportedActions: { action: string }[];
            lineItems: {
                nodes: {
                    id: string;
                    remainingQuantity: number;
                    lineItem: { id: string };
                }[];
            };
        }[];
    };
    fulfillments: {
        id: string;
        status: string;
        trackingInfo: TrackingInfo[];
        fulfillmentLineItems: { nodes: { lineItem: { id: string } }[] };
    }[];
}

interface ShopifyDraft {
    id: string;
    createdAt: string;
    status: string;
    tags: string[];
    order: { id: string } | null;
    lineItems: {
        nodes: { customAttributes: { key: string; value: string }[] }[];
    };
}

interface APIError {
    message: string;
}

interface DraftOrdersResult {
    draftOrders: {
        nodes: { id: string }[];
        pageInfo: { hasNextPage: boolean; endCursor: string | null };
    };
}

type ShopifyQuery = <T>(
    query: string,
    variables: Record<string, unknown>,
) => Promise<T>;

interface FulfillmentChange {
    fulfillment: { id: string } | null;
    userErrors: APIError[];
}

interface ProdigiShipment {
    status: string;
    dispatchedAt?: string;
    deliveredAt?: string;
    items?: { itemId: string }[];
    trackingNumber?: string;
    trackingUrl?: string;
    carrier?: string;
}

interface ProdigiOrder {
    id: string;
    merchantReference: string;
    status: string;
    items: {
        id: string;
        sku: string;
        quantity: number;
        assets?: { printArea: string; status: string }[];
    }[];
    shipments?: ProdigiShipment[];
    issues?: { code?: string }[];
}

interface DispatchShipment {
    status: string;
    dispatchDate?: string;
    items?: { itemId: string }[];
    tracking?: { number: string; url?: string };
    carrier?: { name: string };
}

interface DispatchOrder {
    merchantReference: string;
    items: { id: string; sku: string; copies: number }[];
    shipments?: DispatchShipment[];
}

interface ProdigiCallback {
    id: string;
    type: string;
    data?: {
        order?: { merchantReference?: string; shipments?: DispatchShipment[] };
    };
}

interface PaidWebhook {
    admin_graphql_api_id: string;
    test: boolean;
    cancelled_at?: string;
    financial_status: string;
    tags: string;
    line_items: {
        quantity: number;
        properties: { name: string; value: string }[];
    }[];
    shipping_address?: {
        name: string;
        first_name: string;
        last_name: string;
        address1: string;
        address2: string;
        city: string;
        province_code: string;
        province: string;
        zip: string;
        country_code: string;
    };
}

const partBytes = 16 * 1024 * 1024;

const editorOrigins = new Set([
    "https://photobooks.ente.com",
    "http://localhost:3014",
    "http://127.0.0.1:3014",
]);
const europeanCountries = new Set([
    "AD",
    "AL",
    "AT",
    "AX",
    "BA",
    "BE",
    "BG",
    "BY",
    "CH",
    "CY",
    "CZ",
    "DE",
    "DK",
    "EE",
    "ES",
    "FI",
    "FO",
    "FR",
    "GB",
    "GG",
    "GI",
    "GR",
    "HR",
    "HU",
    "IE",
    "IM",
    "IS",
    "IT",
    "JE",
    "LI",
    "LT",
    "LU",
    "LV",
    "MC",
    "MD",
    "ME",
    "MK",
    "MT",
    "NL",
    "NO",
    "PL",
    "PT",
    "RO",
    "RS",
    "RU",
    "SE",
    "SI",
    "SJ",
    "SK",
    "SM",
    "UA",
    "VA",
    "XK",
]);
const textEncoder = new TextEncoder();

async function hmacKey(secret: string) {
    return crypto.subtle.importKey(
        "raw",
        textEncoder.encode(secret),
        { name: "HMAC", hash: "SHA-256" },
        false,
        ["sign", "verify"],
    );
}

async function sign(secret: string, message: string) {
    const bytes = new Uint8Array(
        await crypto.subtle.sign(
            "HMAC",
            await hmacKey(secret),
            textEncoder.encode(message),
        ),
    );
    return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

async function validSignature(
    secret: string,
    message: string,
    signature: string | null | undefined,
) {
    if (!signature || !/^[a-f0-9]{64}$/.test(signature)) return false;
    const bytes = Uint8Array.from(signature.match(/../g)!, (hex) =>
        parseInt(hex, 16),
    );
    return crypto.subtle.verify(
        "HMAC",
        await hmacKey(secret),
        bytes,
        textEncoder.encode(message),
    );
}

function downloadMessage(url: URL, key: string, expires: string) {
    return ["read-pdf", url.origin, url.pathname, key, expires].join("\n");
}

const orderLinkSeconds = 7 * 24 * 60 * 60;

async function signedLink(origin: string, secret: string, id: string) {
    const url = new URL("/prodigi-source/books/" + id + ".pdf", origin);
    const expires = String(Math.floor(Date.now() / 1000) + orderLinkSeconds);
    url.searchParams.set("expires", expires);
    url.searchParams.set(
        "sig",
        await sign(
            secret,
            downloadMessage(url, "books/" + id + ".pdf", expires),
        ),
    );
    return url.href;
}

async function download(request: Request, env: Env, url: URL, id: string) {
    if (!["GET", "HEAD"].includes(request.method))
        return new Response(null, { status: 405 });
    const expires = url.searchParams.get("expires");
    const key = "books/" + id + ".pdf";
    const secret = env.BOOK_SECRET;
    if (
        !secret ||
        !expires ||
        !/^\d{10}$/.test(expires) ||
        Number(expires) <= Date.now() / 1000 ||
        !(await validSignature(
            secret,
            downloadMessage(url, key, expires),
            url.searchParams.get("sig"),
        ))
    ) {
        return new Response("Invalid or expired download link.", {
            status: 403,
            headers: { "Cache-Control": "no-store" },
        });
    }
    const headers = new Headers({
        "Content-Type": "application/pdf",
        "Accept-Ranges": "bytes",
        "Cache-Control": "private, no-store",
        "Referrer-Policy": "no-referrer",
        "Content-Disposition": 'inline; filename="photobook.pdf"',
    });
    const metadata = await env.BOOKS.head(key);
    if (!metadata) return new Response("PDF missing.", { status: 404 });
    const size = metadata.size;
    const range = request.method === "GET" && request.headers.get("Range");
    let options;
    if (range) {
        const match = /^bytes=(\d*)-(\d*)$/i.exec(range);
        const start =
            match && match[1]
                ? Number(match[1])
                : Math.max(0, size - Number(match?.[2]));
        const end =
            match && match[1] && match[2]
                ? Math.min(size - 1, Number(match[2]))
                : size - 1;
        if (
            !match ||
            !(match[1] || match[2]) ||
            !Number.isSafeInteger(start) ||
            start < 0 ||
            start > end
        ) {
            headers.set("Content-Range", "bytes */" + size);
            return new Response(null, { status: 416, headers });
        }
        options = { range: { offset: start, length: end - start + 1 } };
        headers.set("Content-Range", "bytes " + start + "-" + end + "/" + size);
    }
    const object: (R2Object & Partial<R2ObjectBody>) | null =
        request.method === "HEAD"
            ? metadata
            : await env.BOOKS.get(key, options);
    if (!object || object.size !== size)
        return new Response("PDF missing.", { status: 404 });
    headers.set("Content-Length", String(options?.range.length ?? object.size));
    headers.set("ETag", object.httpEtag);
    return new Response(object.body ?? null, {
        headers,
        status: options ? 206 : 200,
    });
}

const products = new Map<string, Product>([
    ["layflat", { sku: "BOOK-FE-8_3-SQ-LF-G", minPages: 24, price: "99.00" }],
    [
        "softcover",
        { sku: "BOOK-FE-8_3-SQ-SOFT-G", minPages: 24, price: "49.00" },
    ],
]);
const orderApi = "https://api.prodigi.com/v5/orders";

function variantIdFor(cover: string, env: Env) {
    return cover === "layflat"
        ? env.SHOPIFY_LAYFLAT_VARIANT_ID
        : env.SHOPIFY_SOFTCOVER_VARIANT_ID;
}

function validPageCount(
    product: Product | undefined,
    pages: number,
): product is Product {
    return (
        !!product &&
        Number.isInteger(pages) &&
        pages >= product.minPages &&
        pages <= 100 &&
        pages % 2 === 0
    );
}

function validDestination(
    destination: Partial<Destination> | null | undefined,
): destination is Destination {
    return (
        typeof destination?.countryCode === "string" &&
        /^[A-Z]{2}$/.test(destination.countryCode) &&
        typeof destination.postalCode === "string" &&
        destination.postalCode.length <= 20
    );
}

async function checkDelivery(request: Request, env: Env) {
    const input = await request
        .json<{ cover: string; pages: number; destination: Destination }>()
        .catch(() => null);
    const product = products.get(input?.cover ?? "");
    if (
        !input ||
        !validPageCount(product, input.pages) ||
        !validDestination(input?.destination)
    ) {
        return new Response("Check the book and delivery details.", {
            status: 400,
        });
    }
    const { countryCode, postalCode } = input.destination;
    const unavailable = () =>
        new Response(
            "Standard delivery is unavailable for this book at this destination.",
            { status: 422 },
        );
    const response = await fetch("https://api.prodigi.com/v5/quotes/shipping", {
        method: "POST",
        redirect: "manual",
        signal: AbortSignal.timeout(60000),
        headers: {
            "Content-Type": "application/json",
            "X-API-Key": env.PRODIGI_LIVE_KEY,
        },
        body: JSON.stringify({
            destination: {
                countryCode,
                postalOrZipCode: postalCode.trim() || undefined,
            },
            items: [
                {
                    catalogueVariantId: product.sku,
                    quantity: 1,
                    assets: [{ printArea: "default", pageCount: input.pages }],
                },
            ],
        }),
    });
    const quote = await response.json<{
        type?: string;
        data?: { options?: { method?: string }[] };
    }>();
    if (response.status === 422 && quote.type === "quote_unavailable")
        return unavailable();
    if (!response.ok || !Array.isArray(quote.data?.options)) {
        return new Response(
            "Couldn’t check delivery right now. Please try again.",
            { status: 503 },
        );
    }
    return quote.data.options.some(
        (option) => option.method?.toLowerCase() === "standard",
    )
        ? new Response(null, { status: 204 })
        : unavailable();
}

function printItem(
    sku: string,
    pdfUrl: string,
    book: Pick<Ticket, "pages" | "title">,
) {
    return {
        sku,
        quantity: 1,
        assets: [{ printArea: "default", url: pdfUrl, pageCount: book.pages }],
        spineDetails: {
            dynamicSpineDetails: {
                spineText: book.title || undefined,
                spineTextFont: "Brandon",
                spineTextSize: 20,
                spineTextColor: "#000000",
                spineColorHex: "#FFFFFF",
            },
        },
    };
}

async function shopifyAdmin(env: Env): Promise<ShopifyQuery> {
    const shop = env.SHOPIFY_SHOP_DOMAIN?.trim();
    if (
        !/^[a-z0-9][a-z0-9-]*\.myshopify\.com$/.test(shop ?? "") ||
        !env.SHOPIFY_CLIENT_ID ||
        !env.SHOPIFY_CLIENT_SECRET
    ) {
        throw new Error(
            "Check the Shopify domain and app credentials in the Worker settings.",
        );
    }
    const auth = await fetch("https://" + shop + "/admin/oauth/access_token", {
        method: "POST",
        redirect: "manual",
        signal: AbortSignal.timeout(15000),
        body: new URLSearchParams({
            grant_type: "client_credentials",
            client_id: env.SHOPIFY_CLIENT_ID,
            client_secret: env.SHOPIFY_CLIENT_SECRET,
        }),
    });
    if (!auth.ok)
        throw new Error(
            "Shopify authentication HTTP " +
                auth.status +
                ". Check the app installation and credentials.",
        );
    const { access_token } = await auth.json<{ access_token: string }>();
    if (!access_token) throw new Error("Shopify returned no access token.");
    return async <T>(
        query: string,
        variables: Record<string, unknown>,
    ): Promise<T> => {
        const result = await fetch(
            "https://" + shop + "/admin/api/2026-10/graphql.json",
            {
                method: "POST",
                redirect: "manual",
                signal: AbortSignal.timeout(15000),
                headers: {
                    "Content-Type": "application/json",
                    "X-Shopify-Access-Token": access_token,
                },
                body: JSON.stringify({ query, variables }),
            },
        );
        if (!result.ok)
            throw new Error("Shopify Admin API HTTP " + result.status);
        const { data, errors } = await result.json<{
            data: T;
            errors?: APIError[];
        }>();
        if (errors?.length)
            throw new Error(errors.map((error) => error.message).join("\n"));
        return data;
    };
}

const fulfillmentQuery = `query OrderForShipment($id: ID!) {
    order(id: $id) {
        name cancelledAt displayFinancialStatus
        lineItems(first: 2) { nodes { id currentQuantity variant { id } customAttributes { key value } } }
        fulfillmentOrders(first: 20) { nodes {
            id supportedActions { action }
            lineItems(first: 2) { nodes { id remainingQuantity lineItem { id } } }
        } }
        fulfillments(first: 20) {
            id status trackingInfo { company number url }
            fulfillmentLineItems(first: 2) { nodes { lineItem { id } } }
        }
    }
}`;

async function readDispatch(receipt: Receipt, key: string) {
    const url = new URL("https://api.prodigi.com/v4.0/orders");
    url.searchParams.set("merchantReferences", receipt.reference);
    url.searchParams.set("top", "2");
    const response = await fetch(url, {
        headers: {
            "X-API-Key": key.slice("live_".length),
            Accept: "application/json",
        },
        redirect: "manual",
        signal: AbortSignal.timeout(15000),
    });
    if (!response.ok)
        throw new Error(
            "Prodigi fulfillment lookup returned HTTP " + response.status + ".",
        );
    const { orders, hasMore } = await response.json<{
        orders: DispatchOrder[];
        hasMore: boolean;
    }>();
    if (!Array.isArray(orders))
        throw new Error("Prodigi did not return a fulfillment order list.");
    if (!orders.length) return;
    const order = orders[0]!;
    if (
        hasMore ||
        orders.length !== 1 ||
        order.merchantReference !== receipt.reference ||
        order.items?.length !== 1 ||
        order.items[0]!.sku?.toUpperCase() !== receipt.sku ||
        order.items[0]!.copies !== 1
    ) {
        throw new Error(
            "Fulfillment order does not uniquely match the receipt.",
        );
    }
    const shipped = (order.shipments ?? []).filter(
        (s) =>
            s.status !== "Cancelled" &&
            (s.status === "Shipped" || s.dispatchDate) &&
            (!s.items?.length ||
                s.items.some((i) => i.itemId === order.items[0]!.id)),
    );
    if (shipped.length > 1)
        throw new Error("Multiple dispatched shipments for the book.");
    return shipped[0];
}

async function syncOneShipment(
    env: Env,
    prefix: string,
    bookId: string,
    receipt: Receipt,
    priorFulfillmentId: string | undefined,
    event: ShipmentEvent,
): Promise<ShipmentState> {
    const ticket = await (await env.BOOKS.get(
        prefix + "draft.json",
    ))!.json<Ticket>();
    const key = env.PRODIGI_LIVE_KEY?.trim();
    if (!/^live_\S+$/.test(key ?? ""))
        throw new Error("Shipment sync requires PRODIGI_LIVE_KEY.");
    const expectedSku = products.get(ticket.cover)?.sku;
    if (
        ticket.shop !== env.SHOPIFY_SHOP_DOMAIN?.trim() ||
        expectedSku !== receipt.sku ||
        receipt.reference !== "ente-shopify-" + receipt.shopifyOrderId
    )
        throw new Error("Mismatched receipt.");
    const result = await fetch(
        orderApi + "/" + encodeURIComponent(receipt.prodigiOrderId),
        {
            headers: { "X-API-Key": key, Accept: "application/json" },
            redirect: "manual",
            signal: AbortSignal.timeout(15000),
        },
    );
    if (!result.ok)
        throw new Error(
            "Prodigi order " +
                receipt.prodigiOrderId +
                " returned HTTP " +
                result.status,
        );
    const { data: printed } = await result.json<{ data: ProdigiOrder }>();
    const item = printed?.items?.[0]!;
    if (
        printed?.id !== receipt.prodigiOrderId ||
        printed.merchantReference !== receipt.reference ||
        printed.items?.length !== 1 ||
        item.sku !== receipt.sku ||
        item.quantity !== 1
    ) {
        throw new Error("Prodigi order does not match the R2 receipt.");
    }
    const label = "Prodigi " + printed.id;
    if (["cancelled", "failed"].includes(printed.status))
        return { done: true, message: label + " is " + printed.status + "." };
    const parcels = (printed.shipments ?? []).filter(
        (s) =>
            s.status !== "cancelled" &&
            (!s.items?.length || s.items.some((i) => i.itemId === item.id)),
    );
    const shipped = parcels.filter(
        (s) =>
            s.dispatchedAt ||
            s.deliveredAt ||
            ["dispatched", "in_transit", "shipped", "delivered"].includes(
                s.status,
            ),
    );
    const wholeOrderShipped = ["shipped", "completed"].includes(printed.status);
    if (shipped.length > 1 || (!shipped.length && parcels.length > 1))
        throw new Error(
            label + " has multiple parcels for one book. Check the order.",
        );
    const parcel = shipped[0] ?? parcels[0];
    const dispatched = wholeOrderShipped || shipped.length > 0;
    const needsTracking =
        (dispatched && (!parcel?.trackingNumber || !parcel?.trackingUrl)) ||
        (event?.trackingNumber &&
            event.trackingNumber !== parcel?.trackingNumber) ||
        (event?.trackingUrl && event.trackingUrl !== parcel?.trackingUrl);
    const fulfillmentShipment =
        needsTracking || (event?.dispatch && !dispatched)
            ? await readDispatch(receipt, key)
            : undefined;
    if (!dispatched && !fulfillmentShipment) {
        if (event?.dispatch)
            throw new Error(
                "Dispatch callback arrived before the order showed dispatch.",
            );
        const artwork =
            item.assets?.find((asset) => asset.printArea === "default")
                ?.status ?? "unknown";
        const issueCodes = (printed.issues ?? []).map(
            (issue) => issue.code ?? "unspecified",
        );
        const message = [
            label + " is " + printed.status + ". Awaiting dispatch.",
            "Artwork: " + artwork,
            "Shipments: " + parcels.length,
            "Issues: " + (issueCodes.join(", ") || "none reported"),
        ].join(" · ");
        return { done: false, message };
    }
    const number =
        fulfillmentShipment?.tracking?.number || parcel?.trackingNumber;
    const sameNumber = number && number === parcel?.trackingNumber;
    const tracking: TrackingInfo | null = number ? { number } : null;
    const carrier =
        fulfillmentShipment?.carrier?.name || (sameNumber && parcel.carrier);
    const carrierUrl =
        (fulfillmentShipment?.tracking?.number === number &&
            fulfillmentShipment?.tracking?.url) ||
        (sameNumber && parcel.trackingUrl);
    if (tracking && carrier) tracking.company = carrier;
    if (tracking && carrierUrl && /^https?:\/\//i.test(carrierUrl))
        tracking.url = carrierUrl;
    if (
        (event?.trackingNumber && !tracking) ||
        (event?.trackingUrl && !tracking?.url)
    ) {
        throw new Error(
            label +
                " has not exposed the callback's tracking number or link on its authenticated order lookups yet.",
        );
    }

    const query = await shopifyAdmin(env);
    const { order } = await query<{ order: ShopifyOrder | null }>(
        fulfillmentQuery,
        { id: "gid://shopify/Order/" + receipt.shopifyOrderId },
    );
    if (!order)
        throw new Error(
            "Shopify did not return the order. Check read_orders access.",
        );
    if (order.cancelledAt)
        return {
            done: true,
            message: "Shopify " + order.name + " was cancelled.",
        };
    const lines = order.lineItems.nodes;
    const attrs = new Map(
        (lines[0]?.customAttributes ?? []).map((a) => [a.key, a.value]),
    );
    if (
        order.displayFinancialStatus !== "PAID" ||
        lines.length !== 1 ||
        lines[0]!.currentQuantity !== 1 ||
        attrs.get("_book_id") !== bookId ||
        attrs.get("Pages") !== String(receipt.pages) ||
        lines[0]!.variant?.id !== ticket.variantId
    ) {
        throw new Error(
            "Shopify " + order.name + " no longer matches the paid book.",
        );
    }
    const lineId = lines[0]!.id;
    const existing = order.fulfillments.filter(
        (f) =>
            f.status !== "CANCELLED" &&
            f.fulfillmentLineItems.nodes.some((l) => l.lineItem.id === lineId),
    );
    if (existing.length > 1)
        throw new Error(
            "Review multiple fulfillments for Shopify " + order.name + ".",
        );
    const fulfillment = existing[0];
    let fulfillmentId = fulfillment?.id;
    let change;
    if (!fulfillment) {
        if (priorFulfillmentId)
            throw new Error(
                "Previously recorded Shopify fulfillment is not visible for " +
                    order.name +
                    ".",
            );
        const eligible = order.fulfillmentOrders.nodes.filter((f) =>
            f.supportedActions.some((a) => a.action === "CREATE_FULFILLMENT"),
        );
        const candidates = eligible.flatMap((f) =>
            f.lineItems.nodes
                .filter(
                    (l) =>
                        l.lineItem.id === lineId && l.remainingQuantity === 1,
                )
                .map((l) => ({
                    fulfillmentOrderId: f.id,
                    fulfillmentOrderLineItems: [{ id: l.id, quantity: 1 }],
                })),
        );
        if (candidates.length !== 1)
            throw new Error(
                "No single fulfillable book line for " +
                    order.name +
                    ". Check its assigned location, holds, and the app's merchant-managed fulfillment permission.",
            );
        const input: {
            lineItemsByFulfillmentOrder: typeof candidates;
            notifyCustomer: boolean;
            trackingInfo?: TrackingInfo;
        } = { lineItemsByFulfillmentOrder: candidates, notifyCustomer: true };
        if (tracking) input.trackingInfo = tracking;
        const data = await query<{ fulfillmentCreate: FulfillmentChange }>(
            `mutation ShipBook($input: FulfillmentInput!) {
            fulfillmentCreate(fulfillment: $input) { fulfillment { id } userErrors { message } }
        }`,
            { input },
        );
        change = data.fulfillmentCreate;
    } else {
        if (fulfillment.status !== "SUCCESS")
            throw new Error(
                "Shopify fulfillment for " +
                    order.name +
                    " is " +
                    fulfillment.status +
                    ".",
            );
        const current = fulfillment.trackingInfo.find(
            (t) => t.number === tracking?.number,
        );
        if (
            tracking &&
            (!current ||
                (tracking.url && current.url !== tracking.url) ||
                (tracking.company &&
                    current.company?.toLowerCase() !==
                        tracking.company.toLowerCase()))
        ) {
            const data = await query<{
                fulfillmentTrackingInfoUpdate: FulfillmentChange;
            }>(
                `mutation TrackBook($id: ID!, $tracking: FulfillmentTrackingInput!) {
                fulfillmentTrackingInfoUpdate(fulfillmentId: $id, trackingInfoInput: $tracking, notifyCustomer: true) {
                    fulfillment { id } userErrors { message }
                }
            }`,
                { id: fulfillment.id, tracking },
            );
            change = data.fulfillmentTrackingInfoUpdate;
        }
    }
    if (change) {
        if (change.userErrors.length)
            throw new Error(change.userErrors.map((e) => e.message).join("\n"));
        fulfillmentId = change.fulfillment?.id;
    }
    if (!fulfillmentId)
        throw new Error(
            "Shopify did not confirm fulfillment for " + order.name + ".",
        );
    const terminal =
        printed.status === "completed" ||
        parcel?.status === "delivered" ||
        Boolean(parcel?.deliveredAt);
    return {
        done: terminal || Boolean(tracking?.url),
        fulfillmentId,
        message:
            "Shopify " +
            order.name +
            " fulfilled · " +
            label +
            (tracking
                ? " · Tracking " + tracking.number
                : " · No carrier tracking number supplied."),
    };
}

async function syncShipment(
    env: Env,
    bookId: string,
    receipt: Receipt,
    event: ShipmentEvent,
): Promise<ShipmentState> {
    const prefix = "orders/" + bookId + "/";
    const stateKey = prefix + "shipment-sync.json";
    const prior = await env.BOOKS.get(stateKey);
    const state = prior ? await prior.json<ShipmentState>() : {};
    if (event && event.id === state.lastEventId) return state;
    if (state.until && state.until > Date.now())
        return { busy: true, message: "Shipment check in progress." };
    const lease = await env.BOOKS.put(
        stateKey,
        JSON.stringify({
            ...state,
            until: Date.now() + 180000,
            run: crypto.randomUUID(),
        }),
        {
            onlyIf: prior
                ? { etagMatches: prior.etag }
                : new Headers({ "If-None-Match": "*" }),
        },
    );
    if (!lease) return { busy: true, message: "Shipment check in progress." };
    let next;
    try {
        next = await syncOneShipment(
            env,
            prefix,
            bookId,
            receipt,
            state.fulfillmentId,
            event,
        );
    } catch (error) {
        await env.BOOKS.put(stateKey, JSON.stringify({ ...state, until: 0 }), {
            onlyIf: { etagMatches: lease.etag },
        });
        throw error;
    }
    next.lastEventId = event?.id ?? state.lastEventId;
    next.fulfillmentId ??= state.fulfillmentId;
    const saved = await env.BOOKS.put(stateKey, JSON.stringify(next), {
        onlyIf: { etagMatches: lease.etag },
    });
    if (!saved)
        throw new Error(
            "Shipment check changed concurrently. Retry this check.",
        );
    return next;
}

async function prodigiCallback(
    request: Request,
    env: Env,
    bookId: string,
    url: URL,
) {
    if (request.method !== "POST")
        return new Response(null, { status: 405, headers: { Allow: "POST" } });
    if (!env.BOOK_SECRET)
        return new Response("Missing signing secret.", { status: 503 });
    if (
        !(await validSignature(
            env.BOOK_SECRET,
            "prodigi-callback:" + bookId,
            url.searchParams.get("sig"),
        ))
    ) {
        return new Response("Invalid callback signature.", { status: 403 });
    }
    let body: ProdigiCallback;
    try {
        body = await request.json<ProdigiCallback>();
    } catch {
        return new Response("Invalid callback JSON.", { status: 400 });
    }
    if (
        typeof body?.id !== "string" ||
        !body.id ||
        typeof body.type !== "string" ||
        !body.type.startsWith("com.prodigi.")
    ) {
        return new Response("Expected a Prodigi CloudEvent.", { status: 400 });
    }
    const reported = body.data?.order;
    const parcels = Array.isArray(reported?.shipments)
        ? reported.shipments
        : [];
    const tracking = parcels.find(
        (s) => s?.status !== "Cancelled" && s?.tracking?.number,
    )?.tracking;
    await env.EVENTS.send({
        type: "shipment",
        bookId,
        reference: reported?.merchantReference,
        event: {
            id: body.id,
            dispatch:
                body.type === "com.prodigi.order.shipments.shipment#Complete" ||
                body.type ===
                    "com.prodigi.order.status.stage.changed#Complete" ||
                parcels.some((s) => s?.dispatchDate),
            trackingNumber: tracking?.number,
            trackingUrl: tracking?.url,
        },
    });
    return new Response(null, { status: 204 });
}

const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const maxBytes = 2 * 1024 ** 3;
const createOnly = () => new Headers({ "If-None-Match": "*" });

function ready(env: Env, cover: string) {
    return (
        env.BOOKS &&
        env.EVENTS &&
        env.PUBLIC_ORIGIN &&
        env.BOOK_SECRET &&
        env.SHOPIFY_WEBHOOK_SECRET &&
        env.SHOPIFY_CLIENT_ID &&
        env.SHOPIFY_CLIENT_SECRET &&
        env.SHOPIFY_SHOP_DOMAIN &&
        /^live_\S+$/.test(env.PRODIGI_LIVE_KEY ?? "") &&
        /^\d+$/.test(variantIdFor(cover, env) ?? "")
    );
}

async function startUpload(request: Request, env: Env) {
    const book = await request.json<Book>().catch(() => null);
    if (
        !book ||
        !validPageCount(products.get(book.cover), book.pages) ||
        !Number.isSafeInteger(book.bytes) ||
        book.bytes < 5 ||
        book.bytes > maxBytes ||
        typeof book.title !== "string" ||
        [...book.title].length > 150
    ) {
        return new Response(
            "Check the spine title, page count and PDF size (up to 2 GiB).",
            { status: 400 },
        );
    }
    if (!ready(env, book.cover))
        return new Response("Checkout is unavailable for this cover.", {
            status: 503,
        });
    const id = crypto.randomUUID();
    const upload = await env.BOOKS.createMultipartUpload(
        "books/" + id + ".pdf",
        {
            httpMetadata: { contentType: "application/pdf" },
            customMetadata: {
                cover: book.cover,
                pages: String(book.pages),
                bytes: String(book.bytes),
                title: encodeURIComponent(book.title.trim()),
            },
        },
    );
    const claim = [Math.floor(Date.now() / 1000) + 86400, book.bytes].join(".");
    const signature = await sign(
        env.BOOK_SECRET,
        ["upload", id, claim].join("\n"),
    );
    return Response.json({
        id,
        uploadId: upload.uploadId,
        token: claim + "." + signature,
    });
}

async function uploads(
    request: Request<unknown, IncomingRequestCfProperties>,
    env: Env,
    url: URL,
) {
    if (url.pathname === "/uploads" && request.method === "POST")
        return startUpload(request, env);
    const match = /^\/uploads\/([\da-f-]{36})(\/checkout)?$/.exec(url.pathname);
    if (!match || !uuid.test(match[1]!))
        return new Response(null, { status: 404 });
    const id = match[1]!;
    const checkout = match[2];
    const token = request.headers.get("X-Upload-Token") ?? "";
    const [expires, bytes, signature] = token.split(".");
    if (
        Number(expires) <= Date.now() / 1000 ||
        !(await validSignature(
            env.BOOK_SECRET,
            ["upload", id, expires + "." + bytes].join("\n"),
            signature,
        ))
    ) {
        return new Response(
            "Upload session expired. Reopen checkout to upload again.",
            { status: 403 },
        );
    }
    if (checkout && request.method === "POST") {
        const destination = request.body
            ? await request.json<Destination>().catch(() => null)
            : undefined;
        if (destination !== undefined && !validDestination(destination)) {
            return new Response("Check the delivery details.", { status: 400 });
        }
        const currency = europeanCountries.has(request.cf?.country ?? "")
            ? "EUR"
            : "USD";
        return openCheckout(env, id, destination, currency);
    }
    const uploadId = url.searchParams.get("uploadId");
    if (checkout || !uploadId) return new Response(null, { status: 400 });
    const key = "books/" + id + ".pdf";
    const upload = env.BOOKS.resumeMultipartUpload(key, uploadId);
    const count = Math.ceil(Number(bytes) / partBytes);
    if (request.method === "PUT") {
        const n = Number(url.searchParams.get("part"));
        const length = Math.min(partBytes, Number(bytes) - (n - 1) * partBytes);
        if (
            !Number.isInteger(n) ||
            n < 1 ||
            n > count ||
            !request.body ||
            Number(request.headers.get("Content-Length")) !== length
        ) {
            return new Response("Invalid upload part.", { status: 400 });
        }
        return Response.json(await upload.uploadPart(n, request.body));
    }
    if (request.method === "DELETE") {
        await upload.abort();
        return new Response(null, { status: 204 });
    }
    if (request.method !== "POST") return new Response(null, { status: 405 });
    const parts = await request.json().catch(() => null);
    if (
        !Array.isArray(parts) ||
        parts.length !== count ||
        parts.some(
            (p, i) => p?.partNumber !== i + 1 || typeof p.etag !== "string",
        )
    ) {
        return new Response("Incomplete upload.", { status: 400 });
    }
    let object;
    try {
        object = await upload.complete(parts);
    } catch (error) {
        object = await env.BOOKS.head(key);
        if (!object) throw error;
    }
    return Response.json({ bytes: object.size });
}

async function openCheckout(
    env: Env,
    id: string,
    destination: Destination | undefined,
    currency: "USD" | "EUR",
) {
    const key = "orders/" + id + "/draft.json";
    const previous = await env.BOOKS.get(key);
    const draft =
        previous &&
        (await previous.json<Partial<Ticket> & { until?: number }>());
    if (draft?.checkout) return Response.json({ checkout: draft.checkout });
    if (draft?.until && draft.until > Date.now())
        return new Response("Checkout is being prepared. Try again shortly.", {
            status: 409,
        });
    const pdf = await env.BOOKS.get("books/" + id + ".pdf", {
        range: { suffix: 32768 },
    });
    const meta = pdf?.customMetadata as BookMetadata | undefined;
    const product = products.get(meta?.cover ?? "");
    const pages = Number(meta?.pages);
    if (
        !pdf ||
        !meta ||
        pdf.size !== Number(meta.bytes) ||
        !validPageCount(product, pages)
    ) {
        return new Response("Upload the complete photobook before checkout.", {
            status: 409,
        });
    }
    const tail = new Uint8Array(await pdf.arrayBuffer());
    const end = new TextDecoder("latin1").decode(tail);
    const tailOffset = pdf.size - tail.byteLength;
    const xref = /startxref\n(\d+)\n%%EOF\s*$/.exec(end);
    const tableOffset = Number(xref?.[1]) - tailOffset;
    const table =
        tableOffset >= 0
            ? /^xref\n0 \d+\n0000000000 65535 f \n\d{10} 00000 n \n(\d{10}) 00000 n /.exec(
                  end.slice(tableOffset),
              )
            : null;
    const pageOffset = Number(table?.[1] ?? NaN) - tailOffset;
    const tree =
        /^2 0 obj\n<< \/Type \/Pages \/Kids \[([\d R]+)\] \/Count (\d+) >>\nendobj/.exec(
            pageOffset >= 0 ? end.slice(pageOffset) : "",
        );
    if (
        Number(tree?.[2]) !== pages ||
        tree![1]!.split(" 0 R").length - 1 !== pages
    ) {
        return new Response(
            "The exported PDF page count does not match this book. Export it again.",
            { status: 422 },
        );
    }
    if (!ready(env, meta.cover))
        return new Response("Checkout is unavailable for this cover.", {
            status: 503,
        });
    const lease = await env.BOOKS.put(
        key,
        JSON.stringify({ until: Date.now() + 90000 }),
        {
            onlyIf: previous ? { etagMatches: previous.etag } : createOnly(),
        },
    );
    if (!lease)
        return new Response("Checkout is being prepared. Try again shortly.", {
            status: 409,
        });
    try {
        const variantId =
            "gid://shopify/ProductVariant/" + variantIdFor(meta.cover, env);
        const query = await shopifyAdmin(env);
        const { draftOrderCreate } = await query<{
            draftOrderCreate: {
                userErrors: APIError[];
                draftOrder: { id: string; invoiceUrl: string } | null;
            };
        }>(
            `mutation PhotobookCheckout($input: DraftOrderInput!) {
            draftOrderCreate(input: $input) { draftOrder { id invoiceUrl } userErrors { message } }
        }`,
            {
                input: {
                    presentmentCurrencyCode: currency,
                    tags: ["ente-photobook"],
                    shippingAddress: destination && {
                        countryCode: destination.countryCode,
                        zip: destination.postalCode || undefined,
                    },
                    allowDiscountCodesInCheckout: false,
                    acceptAutomaticDiscounts: false,
                    lineItems: [
                        {
                            variantId,
                            quantity: 1,
                            priceOverride: {
                                amount: product.price,
                                currencyCode: currency,
                            },
                            customAttributes: [
                                { key: "_book_id", value: id },
                                { key: "Pages", value: String(pages) },
                            ],
                        },
                    ],
                },
            },
        );
        if (draftOrderCreate.userErrors.length)
            throw new Error(
                draftOrderCreate.userErrors.map((e) => e.message).join(", "),
            );
        const checkout = draftOrderCreate.draftOrder?.invoiceUrl;
        if (!checkout?.startsWith("https://"))
            throw new Error("Missing Shopify invoice URL.");
        const ticket = {
            checkout,
            draftId: draftOrderCreate.draftOrder!.id,
            shop: env.SHOPIFY_SHOP_DOMAIN,
            cover: meta.cover,
            variantId,
            pages,
            price: product.price,
            currency,
            title: decodeURIComponent(meta.title),
        };
        if (
            !(await env.BOOKS.put(key, JSON.stringify(ticket), {
                onlyIf: { etagMatches: lease.etag },
            }))
        ) {
            throw new Error("Checkout changed while creating draft.");
        }
        return Response.json({ checkout });
    } catch (error) {
        await env.BOOKS.put(key, "{}", { onlyIf: { etagMatches: lease.etag } });
        throw error;
    }
}

async function paidWebhook(request: Request, env: Env) {
    if (request.method !== "POST") return new Response(null, { status: 405 });
    const signature = request.headers.get("X-Shopify-Hmac-Sha256") ?? "";
    if (!/^[A-Za-z0-9+/]{43}=$/.test(signature))
        return new Response(null, { status: 401 });
    const raw = await request.arrayBuffer();
    if (
        !env.SHOPIFY_WEBHOOK_SECRET ||
        !(await crypto.subtle.verify(
            "HMAC",
            await hmacKey(env.SHOPIFY_WEBHOOK_SECRET),
            Uint8Array.from(atob(signature), (c) => c.charCodeAt(0)),
            raw,
        ))
    )
        return new Response(null, { status: 401 });
    if (
        request.headers.get("X-Shopify-Shop-Domain") !== env.SHOPIFY_SHOP_DOMAIN
    )
        return new Response(null, { status: 403 });
    const order = JSON.parse(new TextDecoder().decode(raw)) as PaidWebhook;
    const line = order.line_items?.[0];
    const bookId = line?.properties?.find((p) => p.name === "_book_id")?.value;
    if (
        request.headers.get("X-Shopify-Topic") === "orders/paid" &&
        order.test === false &&
        !order.cancelled_at &&
        order.financial_status === "paid" &&
        order.tags?.split(",").some((tag) => tag.trim() === "ente-photobook") &&
        order.line_items.length === 1 &&
        line!.quantity === 1 &&
        bookId &&
        uuid.test(bookId) &&
        /^gid:\/\/shopify\/Order\/\d+$/.test(order.admin_graphql_api_id)
    ) {
        const shipping = order.shipping_address;
        const address = shipping && {
            name:
                shipping.name ||
                [shipping.first_name, shipping.last_name]
                    .filter(Boolean)
                    .join(" "),
            line1: shipping.address1,
            line2: shipping.address2 || undefined,
            townOrCity: shipping.city,
            stateOrCounty:
                shipping.province_code || shipping.province || undefined,
            postalOrZipCode: shipping.zip ?? "",
            countryCode: shipping.country_code,
        };
        if (
            !address?.name ||
            !address.line1 ||
            !address.townOrCity ||
            !address.countryCode
        ) {
            console.error(
                "Missing shipping address on paid photobook",
                order.admin_graphql_api_id,
            );
            return new Response("Missing delivery address.", { status: 503 });
        }
        await env.EVENTS.send({
            type: "paid",
            bookId,
            orderId: order.admin_graphql_api_id,
            address,
        });
    }
    return new Response(null, { status: 204 });
}

async function printPaidOrder(
    env: Env,
    bookId: string,
    orderId: string,
    address: Address,
) {
    const prefix = "orders/" + bookId + "/";
    if (await env.BOOKS.head(prefix + "result.json")) return;
    const entry = await env.BOOKS.get(prefix + "draft.json");
    if (!entry) throw new Error("Missing draft for paid book " + bookId);
    const ticket = await entry.json<Ticket>();
    const query = await shopifyAdmin(env);
    const { draftOrder } = await query<{
        draftOrder: { order: ShopifyOrder | null } | null;
    }>(
        `query PaidPhotobook($id: ID!) {
        draftOrder(id: $id) { order { id test cancelledAt displayFinancialStatus
            lineItems(first: 2) { nodes { currentQuantity variant { id } customAttributes { key value }
                discountedUnitPriceAfterAllDiscountsSet { presentmentMoney { amount currencyCode } } } }
        } }
    }`,
        { id: ticket.draftId },
    );
    const order = draftOrder?.order;
    if (!order)
        throw new Error(
            "Shopify has not linked the paid order to its draft yet.",
        );
    if (order.id !== orderId || order.test || order.cancelledAt) return;
    const line = order.lineItems.nodes[0];
    const price =
        line?.discountedUnitPriceAfterAllDiscountsSet?.presentmentMoney;
    const attributes = new Map(
        line?.customAttributes?.map((a) => [a.key, a.value]),
    );
    if (
        order.displayFinancialStatus !== "PAID" ||
        ticket.shop !== env.SHOPIFY_SHOP_DOMAIN ||
        order.lineItems.nodes.length !== 1 ||
        line!.currentQuantity !== 1 ||
        line!.variant?.id !== ticket.variantId ||
        attributes.get("_book_id") !== bookId ||
        attributes.get("Pages") !== String(ticket.pages) ||
        price?.currencyCode !== (ticket.currency ?? "USD") ||
        Number(price.amount) !== Number(ticket.price)
    ) {
        throw new Error("Paid book details changed. Review Shopify " + orderId);
    }
    if (!(await env.BOOKS.head("books/" + bookId + ".pdf")))
        throw new Error("Missing PDF for paid book.");
    const key = env.PRODIGI_LIVE_KEY;
    if (!/^live_\S+$/.test(key ?? ""))
        throw new Error("Configure a live Prodigi key.");
    const shopifyOrderId = orderId.split("/").pop();
    const reference = "ente-shopify-" + shopifyOrderId;
    const callback = new URL("/prodigi/callback/" + bookId, env.PUBLIC_ORIGIN);
    callback.searchParams.set(
        "sig",
        await sign(env.BOOK_SECRET, "prodigi-callback:" + bookId),
    );
    const sku = products.get(ticket.cover)!.sku;
    const pdfUrl = await signedLink(env.PUBLIC_ORIGIN, env.BOOK_SECRET, bookId);
    const { name, ...deliveryAddress } = address;
    const response = await fetch(orderApi, {
        method: "POST",
        redirect: "manual",
        signal: AbortSignal.timeout(20000),
        headers: {
            "X-API-Key": key,
            "Content-Type": "application/json",
            "Idempotency-Key": reference,
        },
        body: JSON.stringify({
            merchantReference: reference,
            callbackUrl: callback.href,
            submit: true,
            shippingMethod: "standard",
            recipient: { name, address: deliveryAddress },
            items: [printItem(sku, pdfUrl, ticket)],
        }),
    });
    if (!response.ok)
        throw new Error(
            "Prodigi order HTTP " + response.status + " for " + reference,
        );
    const { data } = await response.json<{ data: { id: string } }>();
    if (!data?.id) throw new Error("Missing Prodigi order ID for " + reference);
    const receipt = {
        shopifyOrderId,
        prodigiOrderId: data.id,
        reference,
        sku,
        pages: ticket.pages,
        bookId,
    };
    await env.BOOKS.put(prefix + "result.json", JSON.stringify(receipt), {
        onlyIf: createOnly(),
    });
    console.info("Photobook accepted", reference, data.id);
}

async function deleteAbandonedDraft(
    env: Env,
    query: ShopifyQuery,
    id: string,
    cutoff: number,
) {
    const { draftOrder: draft } = await query<{
        draftOrder: ShopifyDraft | null;
    }>(
        `query AbandonedPhotobook($id: ID!) {
        draftOrder(id: $id) {
            id createdAt status tags order { id }
            lineItems(first: 2) { nodes { customAttributes { key value } } }
        }
    }`,
        { id },
    );
    if (
        draft?.id !== id ||
        draft.order !== null ||
        !["OPEN", "INVOICE_SENT"].includes(draft.status) ||
        !draft.tags.includes("ente-photobook") ||
        !(Date.parse(draft.createdAt) <= cutoff)
    )
        return;
    const lines = draft.lineItems.nodes;
    if (lines.length !== 1) return;
    const bookId = lines[0]!.customAttributes.find(
        (attribute) => attribute.key === "_book_id",
    )?.value;
    if (!bookId || !uuid.test(bookId)) return;
    const prefix = "orders/" + bookId + "/";
    const record = await env.BOOKS.get(prefix + "draft.json");
    if (!record) return;
    const ticket = await record.json<Ticket>();
    if (ticket.draftId !== id || ticket.shop !== env.SHOPIFY_SHOP_DOMAIN)
        return;
    if (await env.BOOKS.head(prefix + "result.json")) return;

    const { draftOrderDelete } = await query<{
        draftOrderDelete: { deletedId: string | null; userErrors: APIError[] };
    }>(
        `mutation DeleteAbandonedPhotobook($id: ID!) {
        draftOrderDelete(input: { id: $id }) { deletedId userErrors { message } }
    }`,
        { id },
    );
    if (draftOrderDelete.userErrors.length)
        throw new Error(
            draftOrderDelete.userErrors.map((e) => e.message).join("\n"),
        );
    if (draftOrderDelete.deletedId !== id)
        throw new Error("Shopify did not confirm draft deletion.");
    try {
        await deleteAbandonedFiles(env, bookId);
    } catch (error) {
        await env.EVENTS.send({ type: "deleted-draft", bookId, draftId: id });
        throw error;
    }
}

async function deleteAbandonedFiles(env: Env, bookId: string) {
    await env.BOOKS.delete("books/" + bookId + ".pdf");
    await env.BOOKS.delete("orders/" + bookId + "/draft.json");
}

export default {
    async scheduled({ scheduledTime }: ScheduledController, env: Env) {
        const cutoff = scheduledTime - 7 * 24 * 60 * 60 * 1000;
        const filter = `tag:ente-photobook (status:OPEN OR status:INVOICE_SENT) created_at:<='${new Date(cutoff).toISOString()}'`;
        const query = await shopifyAdmin(env);
        let after: string | null = null;
        let failures = 0;
        do {
            const { draftOrders }: DraftOrdersResult =
                await query<DraftOrdersResult>(
                    `query AbandonedPhotobooks($filter: String!, $after: String) {
                draftOrders(first: 50, query: $filter, after: $after, sortKey: CREATED_AT) {
                    nodes { id } pageInfo { hasNextPage endCursor }
                }
            }`,
                    { filter, after },
                );
            for (const { id } of draftOrders.nodes) {
                try {
                    await deleteAbandonedDraft(env, query, id, cutoff);
                } catch (error) {
                    console.error(
                        "Photobook draft cleanup failed",
                        id,
                        (error as Error).message,
                    );
                    failures++;
                }
            }
            after = draftOrders.pageInfo.hasNextPage
                ? draftOrders.pageInfo.endCursor
                : null;
        } while (after);
        if (failures)
            throw new Error(
                "Photobook draft cleanup failed for " + failures + " draft(s).",
            );
    },
    async fetch(
        request: Request<unknown, IncomingRequestCfProperties>,
        env: Env,
    ) {
        const url = new URL(request.url);
        const cors = new Headers({
            Vary: "Origin",
            "Cache-Control": "no-store",
        });
        try {
            if (url.pathname === "/shopify/orders-paid")
                return await paidWebhook(request, env);
            const callback = /^\/prodigi\/callback\/([\da-f-]{36})$/.exec(
                url.pathname,
            );
            if (callback)
                return await prodigiCallback(request, env, callback[1]!, url);
            const pdf = /^\/prodigi-source\/books\/([\da-f-]{36})\.pdf$/.exec(
                url.pathname,
            );
            if (pdf) return await download(request, env, url, pdf[1]!);
            const origin = request.headers.get("Origin");
            if (!origin || !editorOrigins.has(origin))
                return new Response(null, { status: 403 });
            cors.set("Access-Control-Allow-Origin", origin);
            if (request.method === "OPTIONS") {
                cors.set(
                    "Access-Control-Allow-Methods",
                    "GET, POST, PUT, DELETE",
                );
                cors.set(
                    "Access-Control-Allow-Headers",
                    "Content-Type, X-Upload-Token",
                );
                return new Response(null, { status: 204, headers: cors });
            }
            if (url.pathname === "/checkout" && request.method === "GET") {
                return Response.json(
                    {
                        prices: Object.fromEntries(
                            Array.from(products, ([cover, product]) => [
                                cover,
                                product.price,
                            ]),
                        ),
                    },
                    { headers: cors },
                );
            }
            const response =
                url.pathname === "/checkout" && request.method === "POST"
                    ? await checkDelivery(request, env)
                    : await uploads(request, env, url);
            cors.forEach((value, header) =>
                response.headers.set(header, value),
            );
            return response;
        } catch (error) {
            console.error(
                request.method,
                url.pathname.split("/")[1],
                (error as Error).message,
            );
            return new Response(
                "Could not complete this request. Please try again.",
                { status: 503, headers: cors },
            );
        }
    },
    async queue(batch: MessageBatch<BookEvent>, env: Env) {
        for (const message of batch.messages) {
            const { type, bookId } = message.body;
            try {
                if (type === "paid")
                    await printPaidOrder(
                        env,
                        bookId,
                        message.body.orderId,
                        message.body.address,
                    );
                else if (type === "deleted-draft") {
                    const prefix = "orders/" + bookId + "/";
                    const record = await env.BOOKS.get(prefix + "draft.json");
                    if (
                        record &&
                        (await record.json<Ticket>()).draftId ===
                            message.body.draftId &&
                        !(await env.BOOKS.head(prefix + "result.json"))
                    ) {
                        await deleteAbandonedFiles(env, bookId);
                    }
                } else if (type === "shipment") {
                    const { reference, event } = message.body;
                    const stored = await env.BOOKS.get(
                        "orders/" + bookId + "/result.json",
                    );
                    if (!stored) throw new Error("Order receipt pending.");
                    const receipt = await stored.json<Receipt>();
                    if (reference && reference !== receipt.reference)
                        throw new Error("Callback reference mismatch.");
                    const result = await syncShipment(
                        env,
                        bookId,
                        receipt,
                        event,
                    );
                    if (result.busy) throw new Error(result.message);
                    if (result.fulfillmentId) {
                        await env.BOOKS.delete("books/" + bookId + ".pdf");
                        const key = "orders/" + bookId + "/draft.json";
                        const record = await env.BOOKS.get(key);
                        if (record) {
                            const ticket = await record.json<Ticket>();
                            if (ticket.title !== undefined) {
                                delete ticket.title;
                                const saved = await env.BOOKS.put(
                                    key,
                                    JSON.stringify(ticket),
                                    { onlyIf: { etagMatches: record.etag } },
                                );
                                if (!saved)
                                    throw new Error(
                                        "Order changed while removing the spine title.",
                                    );
                            }
                        }
                    }
                    console.info(
                        "Photobook shipment",
                        receipt.reference,
                        result.message,
                    );
                }
                message.ack();
            } catch (error) {
                console.error(
                    "Photobook event failed",
                    type,
                    bookId,
                    (error as Error).message,
                );
                message.retry({
                    delaySeconds: Math.min(
                        3600,
                        15 * 2 ** Math.min(message.attempts, 8),
                    ),
                });
            }
        }
    },
} satisfies ExportedHandler<Env, BookEvent>;
