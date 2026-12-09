# Design 01 · URL Shortener

"Design TinyURL" is one of the most common system design interview questions. The chapters each taught you one part of the answer. This design wires four of them together into one running service, so you can watch the whole thing handle traffic: real redirects, a cache server joining mid-traffic, and a scraper guessing codes.

It's the runnable companion to the [TinyURL mock interview](../../interviews/02-url-shortener.md). Read that for the full 45-minute answer (requirements, estimates, API); run this to see the core of it work.

## The design

Two kinds of request follow two paths:

- **Shorten** (rare): make a random code, save it in the database.
- **Redirect** (most of the traffic): find the code's cache server, and only on a **cache miss** (the code isn't in that server's cache) read the database.

Every request passes the rate limiter first:

```text
client -> TokenBucket (ch 01)
            ├── shorten  -> RandomCodes (ch 05) -> database
            └── redirect -> CacheCluster (ch 03 router + ch 02 LRU caches) -> database on miss
```

## Built from four chapters

Nothing here is re-implemented. Each part is required, unchanged, from the chapter that teaches it:

| Part | Chapter | Its job in this design |
|---|---|---|
| Rate limiter | [01](../../01-rate-limiter/) | One token bucket per client: a burst of 20 requests, then 5 a second. Over that, the answer is a 429 |
| Cache servers | [02](../../02-lru-cache/) | Each cache server is one LRU cache of 1,000 links, so the most clicked links stay in memory |
| Router | [03](../../03-consistent-hashing/) | A hash ring picks the one cache server for each code, so adding a server moves few codes |
| Codes | [05](../../05-url-shortener/) | Random 7-character base62 codes, so nobody can find links by counting |

## The code

All in [url_service.rb](url_service.rb), 155 lines:

- [Lines 22 to 25](url_service.rb#L22-L25) require the four chapters via `require_relative`. If one chapter fixes a bug, this design gets the fix too.
- [`CacheCluster`](url_service.rb#L40-L86): one LRU cache per server, and a `routing:` setting (`"ring"` or `"modulo"`) so the demo can compare the two routers on identical traffic.
- [`admit!`](url_service.rb#L144-L152): the rate limit check, which runs before any other work, so a refused request costs a hash lookup and never a database read.
- [`redirect`](url_service.rb#L120-L135): rate limit, then the code's cache server, then the database only on a miss. An unknown code is never cached, so every guess at one costs a database read. That's the reason the rate limiter matters.

## Run it

```bash
ruby demo.rb
rspec
```

The demo is a simulation: the servers are objects, the database is a `Hash`, time is a simulated clock, and the clicks are generated with a fixed seed. Real output:

```text
SIMULATION: an in-memory URL shortener built from chapters 01, 02, 03 and 05

[1/4] 1,000 users shortened 10,000 links (random 7-character codes)
      first codes: CPseG7Y kCVimaa nQzDn2l Q1nHtB1; collisions retried: 0

[2/4] 100,000 redirects from 5,000 visitors; 4 cache servers x 1,000 links
      reached the database: 15,297 (15.3%); rate limited: 0
      lookups per cache server: 15,727, 25,987, 20,452, 37,834

[3/4] A 5th cache server joins. Database reads in the 2,000 redirects
      just before it and just after it:
      router       codes that moved    before    after
      hash ring                 21%       293       411
      hash % N                  80%       290       772

[4/4] A scraper guesses 10,000 codes in 10 seconds
      allowed: 69; refused with 429: 9,931; links found: 0; database reads caused: 69

RESULT: the cache cluster kept 85% of redirects away from the database.
        A new cache server raised database reads by 40% with a hash ring, 166% with hash % N.
        The scraper's 10,000 guesses found 0 links; the rate limiter let only 69 reach the database.
```

What to notice:

- **Part 2: the cache does most of the work.** 85% of 100,000 redirects never reached the database, with only 4,000 of the 10,000 links cached. Popular links are clicked far more often than the rest, and the LRU caches keep exactly those. No client was rate limited: normal users stay well under 20 requests at once.
- **The servers aren't equally busy.** The quietest cache server got 15,727 lookups and the busiest 37,834. The ring splits *links* evenly, not *clicks*—whichever server happens to hold the hottest links absorbs far more traffic. That's chapter 03's warning about hot keys, happening inside a real design.
- **Part 3 is why the router matters.** Both clusters gained the same extra cache server. With the hash ring, 21% of codes moved (all of them to the new server), and database reads rose 40% while it filled. With `hash % N`, 80% of codes moved, so most of the cache was suddenly in the wrong place, and database reads rose 166%. On a real system, that spike lands on the database exactly when you were adding capacity.
- **Part 4: the limiter protects the database from guessing.** Random 7-character codes meant 10,000 guesses found 0 links. But each wrong guess is a cache miss, and a database read. The rate limiter let through 69: the burst of 20, then 5 a second for the rest of the 10 seconds. Without it, all 10,000 would have reached the database.

## Predict, then run

Change one line in [demo.rb](demo.rb), write down what you expect, then run it.

1. **`SERVERS = 4`, `CAPACITY_EACH = 250`**: a cache a quarter of the size. How much of the 85% survives?
   <details><summary>Answer</summary>

   ```text
   reached the database: 32,825 (32.8%); rate limited: 0
   RESULT: the cache cluster kept 67% of redirects away from the database.
   ```
   Most of it: 67% instead of 85%, with a quarter of the memory. Clicks are skewed, so the most popular 1,000 links still get most of the traffic. That's the same curve as [chapter 02](../../02-lru-cache/): cache size buys hit rate fast at first, then slowly.
   </details>

2. **`SERVERS = 2`, `CAPACITY_EACH = 1_000`**: start with 2 cache servers, so a 3rd one joins in part 3. What share of codes should the hash ring move, and does `hash % N` still move more?
   <details><summary>Answer</summary>

   ```text
   hash ring                 35%       483       609
   hash % N                  66%       486       752
   ```
   The ring moved 35%, close to the ideal 1/3: the new server takes its fair share and nothing else moves. `hash % N` moved 66%, close to 2/3, so it still moves about twice as much. Its damage is smallest when there are few servers and grows with every server you add: from 4 to 5 it moved 80%.
   </details>

3. **`BURST = 100`, `RATE = 50.0`**: a rate limiter ten times looser. How many database reads does the scraper cause now?
   <details><summary>Answer</summary>

   ```text
   allowed: 599; refused with 429: 9,401; links found: 0; database reads caused: 599
   ```
   599, close to the most the limiter can allow in 10 seconds: a burst of 100 plus 50 a second for 10 seconds, 600. Still 0 links found, because random 7-character codes make guessing hopeless either way. The limiter isn't what keeps links secret; it's what keeps a scraper from turning into database load.
   </details>

## What this design leaves out

Each of these is a good interview follow-up, and most have a chapter:

- **A database bigger than one machine.** Split the codes across shards with [chapter 12](../../12-database-sharding/). Codes are random, so hash sharding spreads writes evenly.
- **A rate limiter shared by many app servers.** Here each client's bucket lives in one process. With many app servers, the buckets must live in a shared store, or each server allows the full limit. Chapter 01's interview questions cover this.
- **Caching unknown codes.** Storing "not found" for a short time (**negative caching**) would stop repeated guesses at the same code from reaching the database. It doesn't help against random guesses, which are almost never repeated, so the rate limiter is still needed.
- **A viral link.** One very hot link can overload its single cache server. See [chapter 20](../../20-caching-strategies/) for stampedes and [chapter 21](../../21-cdn-edge-caching/) for serving popular responses from caches close to users.
- **301 or 302 redirects, analytics, custom aliases and expiry.** These are product decisions, covered in the [mock interview](../../interviews/02-url-shortener.md).
