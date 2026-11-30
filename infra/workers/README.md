# Cloudflare Workers

Source code for our [Cloudflare Workers](https://developers.cloudflare.com/workers/).

Workers are npm workspaces that share a root `package.json` and base `tsconfig`, but are deployed individually.

## Deploying

Install dependencies:

```sh
npm ci
```

Log in if needed, then deploy the worker:

```sh
npm exec --workspace health-check -- wrangler login
npm exec --workspace health-check -- wrangler deploy
```

Replace `health-check` with the worker to deploy. Wrangler credentials are shared across the workspaces.

Stream logs from a deployed worker:

```sh
npm exec --workspace health-check -- wrangler tail
```

Log out when finished:

```sh
npm exec --workspace health-check -- wrangler logout
```

## Creating a new worker

Copy an existing workspace. This avoids the unnecessary boilerplate in Cloudflare's template. To create one from scratch, use `npm create cloudflare@latest`.

To import an existing worker from the Cloudflare dashboard, use

```sh
npm create cloudflare@2 existing-worker-name -- --type pre-existing --existing-script existing-worker-name
```

## Logging

Attach the tail worker by adding this to `wrangler.toml`:

```toml
tail_consumers = [{ service = "tail" }]
```

The tail worker sends console output and uncaught exceptions to Grafana.

## Photobook orders

The `photobook-orders` worker handles Shopify checkout and Prodigi fulfillment. Configure its bindings, domain, and Shopify variant IDs in [wrangler.jsonc](photobook-orders/wrangler.jsonc), then use the deployment commands above.

Before deployment:

- Create the private EU R2 bucket `photobook-orders` and the queues `photobook-orders` and `photobook-orders-failed`.
- Install a Shopify app in Ente Merch with `write_draft_orders`, `read_orders`, `read_products`, and `write_merchant_managed_fulfillment_orders` scopes.
- Set the Worker secrets `SHOPIFY_CLIENT_ID`, `SHOPIFY_CLIENT_SECRET`, `SHOPIFY_WEBHOOK_SECRET`, `PRODIGI_LIVE_KEY`, and `BOOK_SECRET`. Use the Notifications webhook signing secret and a Prodigi key with the `live_` prefix. Keep `BOOK_SECRET` stable while orders are outstanding.
- Register Shopify's `orders/paid` webhook at `https://photobook-orders.ente.com/shopify/orders-paid`, using API version `2026-10`.
- Give the photobook variants a free standard shipping rate for their supported destinations.
- Rate-limit the exact paths `/checkout` and `/uploads` on `photobook-orders.ente.com` to 10 requests per IP per minute. Keep multipart uploads, webhooks, and callbacks outside this rule. Remove any pilot IP restriction before opening checkout to customers.

Deploy and configure the worker before releasing editor checkout. Monitor `photobook-orders-failed` for events that exhaust their retries. Completed uploads that never reach checkout need manual cleanup; keep R2's incomplete multipart upload expiry enabled.
