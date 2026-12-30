# Administration

Administer your own server with the account you have whitelisted as an administrator (see [Whitelist admins](../self-hosting/administration/users.md#whitelist-admins)). Log in to that server, then look up a user:

```sh
ente account login --account home-server --app photos --host https://api.example.org
ente admin user view alice@example.com --account home-server
```

::: code-group

```text [Output]
Email    alice@example.com
ID       1580559962386438
Created  2026-01-05T10:12:00.000000Z
Plan     free
Storage  10 GB (10737418240 bytes)
Expires  2027-01-05T10:12:00.000000Z
```

```json [--json]
{
    "id": "1580559962386438",
    "email": "alice@example.com",
    "createdAt": "2026-01-05T10:12:00.000000Z",
    "subscription": {
        "productId": "free",
        "storage": 10737418240,
        "expiresAt": "2027-01-05T10:12:00.000000Z"
    }
}
```

:::

Select a user by email or numeric ID. In JSON, `subscription` is `null` when unavailable and `storage` is in bytes.

## List users

```sh
ente admin user list --account home-server
```

::: code-group

```text [Output]
ID                EMAIL              CREATED
1580559962386438  alice@example.com  2026-01-05T10:12:00.000000Z
```

```json [--json]
[
    {
        "id": "1580559962386438",
        "email": "alice@example.com",
        "createdAt": "2026-01-05T10:12:00.000000Z"
    }
]
```

:::

Users appear in creation order, 100 at a time. Add `--all` for every user, or `--since 2026-01-01` for users created after the start of that day in your computer's time zone. You can also pass an RFC 3339 timestamp with a time zone. To see only newer users later, pass the last `createdAt` you saw to `--since`.

## Change a free subscription

```sh
ente admin user update-subscription alice@example.com --no-limit --account home-server
```

`--no-limit` sets 100 TB of storage and an expiry 100 years from now. For other values, pass `--storage 500GB`, `--expires 2027-12-31`, or both; an omitted value stays as it is. The CLI shows the old and new limits and asks:

```
Storage: 10 GB (10737418240 bytes) -> 100 TB (109951162777600 bytes)
Expires: 2027-01-05T10:12:00.000000Z -> 2126-10-22T09:00:00.000000Z
Update subscription for alice@example.com (1580559962386438) on https://api.example.org as admin@example.org (3)? [y/N]
```

After confirmation, the CLI prints the updated user and subscription in the same format as `user view`.

Sizes accept KB, MB, GB and TB with fractions. Dates accept `YYYY-MM-DD` (00:00 local time at the start of that date), a local time such as `2027-12-31T18:00`, or an RFC 3339 timestamp with a timezone. Paid plans are rejected.

## Reset a login factor

Each command asks for confirmation and leaves the other login factor in place.

```sh
ente admin user disable-totp alice@example.com --account home-server
```

::: code-group

```text [Output]
alice@example.com (1580559962386438): Authenticator-code two-factor authentication disabled.
```

```json [--json]
{
    "user": {
        "id": "1580559962386438",
        "email": "alice@example.com",
        "createdAt": "2026-01-05T10:12:00.000000Z"
    },
    "totpEnabled": false
}
```

:::

```sh
ente admin user remove-passkeys alice@example.com --account home-server
```

::: code-group

```text [Output]
alice@example.com (1580559962386438): All passkeys removed.
```

```json [--json]
{
    "user": {
        "id": "1580559962386438",
        "email": "alice@example.com",
        "createdAt": "2026-01-05T10:12:00.000000Z"
    }
}
```

:::

## Delete a user

```sh
ente admin user delete alice@example.com --account home-server
```

Deletion requires the email address. After confirmation, the CLI reports whether the server cancelled the subscription.

::: code-group

```text [Output]
alice@example.com (1580559962386438): Account deleted; data cleanup scheduled. Subscription cancelled: false.
```

```json [--json]
{
    "user": { "id": "1580559962386438", "email": "alice@example.com" },
    "cleanupScheduled": true,
    "subscriptionCancelled": false
}
```

:::

## Test email

```sh
ente admin email test --to alice@example.com --from noreply@example.org --from-name "Ente" --account home-server
```

::: code-group

```text [Output]
Test email request accepted for alice@example.com.
```

```json [--json]
{ "to": "alice@example.com", "accepted": true }
```

:::

The server accepted the request. Delivery may still fail.

## Run unattended

```sh
ente admin user update-subscription alice@example.com --no-limit --yes --no-input --json --account home-server
```

`--yes` approves a change. `--no-input` disables prompts, so a change without `--yes` fails. Learn more about [reading results in a script](./automation.md#read-results-safely).

Listing users, deleting a user, disabling TOTP and removing passkeys need a login under ten minutes old; when yours is older, the CLI prints `administrator login is too old; run account login --account "home-server" --app photos and retry`. When the account is logged into several apps and Photos is not one of them, add `--app auth` or `--app locker` to pick the login to use.
