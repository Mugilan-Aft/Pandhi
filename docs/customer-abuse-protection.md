# Customer endpoint abuse protection

Customer QR actions are limited in Postgres by table and in server actions by
the request IP. Repeated pending bill or staff requests are deduplicated and
return `Staff have already been notified.`.

| Action         | Per-table limit  |
| -------------- | ---------------- |
| Request bill   | 1 per 5 minutes  |
| Call staff     | 3 per 10 minutes |
| Customer order | 5 per 10 minutes |

Server actions apply an additional per-IP hourly limit: 30 bill requests, 30
staff calls, 20 orders, and 10 feedback submissions. Only active tables with
the current QR token can place orders or create table service requests.
Rotating a table QR invalidates the previously printed code.

## Aggregator webhook

Aggregator channels are removed from the staff app. The route answers 404
unless `AGGREGATOR_WEBHOOKS_ENABLED=true`; stored aggregator events and bills
are kept. When it is turned on,
`POST /api/webhooks/aggregators/{restaurantId}` requires
`AGGREGATOR_WEBHOOK_SECRET` (at least 16 characters), an
`x-aggregator-timestamp` Unix timestamp in seconds within five minutes of the
server clock, and an `x-aggregator-signature` lowercase hexadecimal
HMAC-SHA256. Compute the signature over the exact raw request body using:

```text
HMAC-SHA256(secret, timestamp + "." + raw_body)
```

The JSON body must include a stable string `event_id` (or `id`) of at most 160
characters. A replayed event ID for the same restaurant receives HTTP 409.
The restaurant's `aggregators` feature flag must also be enabled.
