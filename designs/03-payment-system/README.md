# Design 03 · Payment System

A payment system is judged by one question: did every customer pay exactly once? Charging twice and losing a payment are both unacceptable, and a network that loses messages makes both easy. When a request to charge a card gets no answer, the card may or may not have been charged, and nothing in the silence tells you which. This design runs that problem at scale, and shows the three things that solve it: one idempotency key carried end to end, an append-only ledger, and a nightly reconciliation that checks the ledger against the provider.

It's the runnable companion to the [payment system mock interview](../../interviews/05-payment-system.md). Read that for the full 45-minute answer (requirements, estimates, API, follow-ups); run this to see the core of it work.

## The design

One idea carries the whole design: **every retry of a payment, at every hop, must be recognisable as the same payment.**

- **Pay:** the shop sends an **idempotency key** (one per order) and reuses it on every retry. The API stores the first answer for each key and returns it for every repeat, so a retry never creates a second payment.
- **Charge:** the API records a `Requested` event in the **ledger** and puts a charge job on a queue. A worker takes the job and asks the **provider** (the Stripe-like company that actually moves money) to charge the card, sending the *payment's own ID* as the provider's idempotency key. Then it records `Succeeded` and acks the job. A crash or a timeout before the ack means the job comes back and is tried again, with the same key.
- **Check:** every night, **reconciliation** compares two independent records of the same money, the ledger and the provider's own list of charges, and refunds any charge the ledger can't explain. A refund is a new `Refunded` event in that charge's own stream, so the same charge can never be refunded twice; nothing in the ledger is ever edited.

## Built from three chapters

Nothing here is re-implemented. Each part is required, unchanged, from the chapter that teaches it:

| Part | Chapter | Its job in this design |
|---|---|---|
| Retry deduplication | [13](../../13-idempotency-and-retries/) | The API runs each payment request once per idempotency key, and refuses the same key with a different amount |
| The ledger | [14](../../14-event-sourcing/) | One append-only stream per payment; a payment's status is its latest event, and the version check stops two workers recording one payment twice |
| Charge jobs | [06](../../06-message-queue/) | At-least-once delivery: a job that isn't acked within 30 seconds is handed out again |

The provider simulation, the worker and reconciliation are this design's own code, because they are the design.

## The code

All in [payment_service.rb](payment_service.rb), 202 lines:

- [Lines 25 to 27](payment_service.rb#L25-L27) require the three chapters via `require_relative`. If a chapter fixes a bug, this design gets the fix too.
- [`CardProvider#charge`](payment_service.rb#L49-L64): the simulated provider. A lost request charges nothing, a lost reply charges the card and then says nothing, and the caller can't tell them apart. A repeated key returns the original charge instead of making a new one.
- [`pay`](payment_service.rb#L90-L95) and [`create_payment`](payment_service.rb#L191-L199): the API runs `create_payment` through chapter 13's store, so a retry gets the same payment ID. `create_payment` records `Requested` and queues the charge, then returns at once: the card is charged off the request path.
- [`work`](payment_service.rb#L103-L140): the worker. The key decision is [line 118](payment_service.rb#L118): the provider key is the payment ID, the same on every attempt. On a timeout it leaves the job, so it comes back ([lines 121-127](payment_service.rb#L121-L127)), and it records `Succeeded` with a version check ([line 134](payment_service.rb#L134)) before it acks.
- [`reconcile`](payment_service.rb#L143-L162) and [`refund`](payment_service.rb#L169-L183): every charge the provider made must belong to an order the ledger says was paid, at most once per order. Anything else is refunded, and the refund is recorded as a new event. A refund belongs to a charge, not a payment, so it gets the charge's own stream, and the version check (chapter 14) makes the ledger refuse a second one, however often `refund` is retried.

## Run it

```bash
ruby demo.rb
rspec
```

The demo is a simulation: the provider is an object, the network is method calls that may lose a message, time is a simulated clock, and every loss and crash comes from a fixed seed. Real output:

```text
SIMULATION: an in-memory payment system built from chapters 06, 13 and 14

[1/3] 2,000 orders of $49.99. Lost: 20% of the API's replies to the shop,
      5% of charge requests and 5% of the provider's replies. 5% of the time a worker
      dies after the charge, before recording it. Each of these means a retry.
      idempotency keys           payments  orders charged 2+ times  overcharged
      none                          2,490                      543   $37,492.50
      shop to API only              2,000                      177    $9,848.03
      shop to API to provider       2,000                        0        $0.00

[2/3] The provider didn't answer. Did the charge happen? Two ways to handle it:
      call it a failure:          181 orders marked failed; 93 of those customers were charged
      retry it with the same key: 0 mismatches: a lost request is resent, a lost reply replayed

[3/3] Nightly reconciliation on the no-keys system: refund every charge the ledger can't explain
      before: 750 unexplained charges; refunded $37,492.50
      after:  0 unexplained charges; ledger grew from 4,980 to 5,730 events, none edited

RESULT: orders charged more than once: 543 without keys, 177 with keys at the API alone,
        0 with the same key passed on to the provider. Calling a timeout a failure
        charged 93 customers for failed orders. Reconciling refunded all 750 extra charges.
```

What to notice:

- **Part 1: a key that stops at the API is half a fix.** With no keys, the shop's retries created 490 extra payments, and 543 orders were charged more than once. Keys at the API brought payments back to exactly 2,000, but 177 orders were still double-charged, because the *worker's* retries reached the provider as new requests. Only when the same key went all the way to the provider did double charges reach 0. Every hop that can retry needs the key.
- **Part 2: a timeout is not a failure.** 181 charge requests got no answer and were marked failed. For 93 of them, the card had been charged: the request arrived, and only the reply was lost. Those customers paid for orders the shop thinks failed. Retrying with the same key needs no guess: a lost request is simply sent again, and a lost reply is replayed by the provider.
- **Part 3: the ledger is checked, not trusted.** Reconciliation compared the no-keys system's ledger with the provider's charges and found 750 charges it couldn't explain, $37,492.50 in all (750 x $49.99). It refunded each one, and the next run found 0. The ledger grew from 4,980 events to 5,730, one `Refunded` event per refund, and every earlier event was left exactly as it was. That's the audit trail: you can see the double charge *and* its refund.
- **Why the queue?** The card is charged by a worker, not inside the shop's request. A slow provider can't hold the shop's request open, and a crash can't lose a payment: the job stays on the queue until a worker acks it.

## Predict, then run

Change one line in [demo.rb](demo.rb), write down what you expect, then run it.

1. **`API_LOSS = 0.0`**: the shop's network is perfect, so it never retries. How much do keys at the API help now?
   <details><summary>Answer</summary>

   ```text
   none                          2,000                      177    $9,848.03
   shop to API only              2,000                      177    $9,848.03
   ```
   Not at all: both rows are identical. With no shop retries there's nothing for the API's keys to catch, and all 177 double charges come from the worker's retries behind it. A test that only checks "the shop retried and no second payment was created" would pass this broken design.
   </details>

2. **`PROVIDER_LOSS = [0.0, 0.0]`**: the network to the provider never loses anything. Are keys at the API enough now?
   <details><summary>Answer</summary>

   ```text
   shop to API only              2,000                       91    $4,749.05
   ```
   No: 91 orders are still charged twice. Workers still crash after charging and before recording, and when the job comes back, a new key asks the provider for a new charge. Any failure between "charged" and "recorded" needs the provider key, not just a lossy network.
   </details>

3. **`PROVIDER_LOSS = [0.1, 0.0]`**: only requests are lost, never replies. So a timeout always means "not charged", and calling it a failure is safe. Right?
   <details><summary>Answer</summary>

   ```text
   call it a failure:          198 orders marked failed; 8 of those customers were charged
   ```
   Almost, and almost is the problem: 8 customers were still charged for failed orders. An earlier attempt had charged the card, then the worker crashed before recording it. The retry's request was lost, so the timeout really did mean "this request charged nothing", but not "this payment charged nothing". The worker can't know what earlier attempts did; the provider can, and only the same key asks it.
   </details>

## How it's done in production

- **Stripe** documents exactly the behaviour this design depends on. From its [idempotent requests reference](https://docs.stripe.com/api/idempotent_requests): "For API v1, Stripe saves the status code and body of the first request made with a given idempotency key after endpoint execution begins. Retries with the same key return the saved response, including `500` errors." It also says "The idempotency layer compares incoming parameters to those of the original request and errors if they're not the same to prevent accidental misuse", which is what the provider simulation and chapter 13 both do.
- **Keys don't last forever.** The same page: "For API v1, you can remove keys from the system automatically after they're at least 24 hours old." This design keeps the API's keys for 24 hours to match.
- **On a timeout, retry with the same key, then reconcile.** Stripe's [low-level error handling guide](https://docs.stripe.com/error-low-level#idempotency): "When a connection fails, you might not know whether Stripe received or executed the request. Retry with the same idempotency key and parameters within the first 24 hours after the original request." And if that doesn't settle it: "don't retry with either the old key or a new one. Retrieve the relevant object, inspect the request in the Dashboard, and use webhook events to reconcile the outcome." Part 2 of the demo is that advice, measured.

## What this design leaves out

Each of these is a good interview follow-up, and most have a chapter:

- **Giving up.** Here a job retries until it succeeds. In production, after a time limit (Stripe's guide says to stop retrying with a key after 24 hours) the job goes to a dead-letter queue ([chapter 06](../../06-message-queue/)) and a person or reconciliation settles it.
- **Replicating the ledger.** A ledger that loses a confirmed payment in a failover is as bad as one that double-charges. [Chapter 19](../../19-database-replication/) measures what each replication mode loses; the [mock interview](../../interviews/05-payment-system.md) has the numbers.
- **Real double-entry bookkeeping.** A real ledger records every movement as two entries that sum to zero (customer owes, cash received), so the books balance by construction. Here one event per step keeps the code short.
- **Card declines, partial refunds, currencies, webhooks.** A decline is a definite answer, not a timeout: record `Failed` and stop. The rest are follow-ups in the [mock interview](../../interviews/05-payment-system.md).

## Go further

- [Stripe: Idempotent requests](https://docs.stripe.com/api/idempotent_requests): how keys are saved, replayed, compared and expired.
- [Stripe: Low-level error handling](https://docs.stripe.com/error-low-level#idempotency): what to do on a network error, a `409` and a `500`, and when to stop retrying and reconcile.
- [Chapter 13](../../13-idempotency-and-retries/), [chapter 14](../../14-event-sourcing/) and [chapter 06](../../06-message-queue/): the three parts this design requires.
