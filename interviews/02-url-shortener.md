# Mock Interview 2 · Design TinyURL

> "Design a URL shortening service like TinyURL or bit.ly."

Want to see the core of this design run? [Design 01: URL shortener](../designs/01-url-shortener/) wires the rate limiter, cache, hash ring and code generator into one service and puts it under traffic.

## 1. Clarify (5 min)

- **Core features?** *Shorten a URL; redirect a short URL. Optional: custom aliases, expiry, click analytics.*
- **Scale?** *Assume 100 million new links a month, and 100 reads per write.*
- **How long do links live?** *Assume 5 years.*
- **Can codes be guessable?** *No: links may point to private documents.*

## 2. Estimate (5 min)

- **Writes:** 100 million / (30 × 86,400 s) is about **39 per second**.
- **Reads:** 100 × that is about **3,860 per second**. Read-heavy: the design is mostly about the read path.
- **Storage:** 100 million × 12 months × 5 years = 6 billion links. At about 500 bytes each (long URL, code, owner, timestamps, index overhead): **3 TB**.
- **Code length:** 62⁶ is 56.8 billion and 62⁷ is 3.5 trillion. Seven base62 characters leave the space mostly empty even after 6 billion links, which matters for guessability.

## 3. API and data (5 min)

- `POST /links {url} -> {code}`
- `GET /{code} -> 302 Found, Location: <long url>`
- Table `links(code PRIMARY KEY, url, owner, created_at, expires_at)`.

## 4. High-level design (10 min)

```
create:   client -> API -> code generator -> links store
redirect: client -> CDN/edge -> redirect service -> cache (LRU) -> links store
                                          |
                                          +--> click events -> queue -> analytics
```

Two separate paths, scaled separately: the redirect path takes 100 times the traffic.

## 5. Deep dives (15 min)

**Generating codes.** ([chapter 05](../05-url-shortener/))
A sequential counter gives the shortest codes, but they're enumerable: in the chapter 05 demo, an attacker who saw one code found all 999 other links by counting upward. Use random 7-character codes, with a uniqueness check enforced by a unique index. Know the collision maths: expected collisions grow with n²/2N, roughly 1,400 after 100 million links and 142,000 after 1 billion. That's rare, but the retry path must exist.

**Caching the read path.** ([chapter 02](../02-lru-cache/))
Popularity is skewed, so a small cache absorbs most reads. In the chapter 02 demo, a cache holding 1% of the keys served 21% of requests, and 20% of the keys served 69%. Put an LRU cache in front of the store, and let a CDN cache redirects for viral links.

**Redirects at the edge.** ([chapter 21](../21-cdn-edge-caching/))
Short links get shared with tracking parameters glued on (`?utm_source=...`), in any order. If the CDN's cache key is the full URL, every variant is a separate entry and a separate miss: in the chapter 21 demo, the same pages had a 34% hit rate with the raw URL as the key and 79% once tracking parameters were stripped and the rest sorted. Normalize the key, and give redirects a short edge lifetime with purge, so a disabled link stops working quickly.

**301 or 302?**
A 301 is "heuristically cacheable", so browsers may stop asking you, and you lose analytics and the ability to disable a link. Choose 302 if analytics or abuse takedowns matter.

**Sharding the store.** ([chapter 12](../12-database-sharding/))
Lookups are always by exact code, so hash-shard by code: writes spread evenly, and every lookup goes to one shard.

**Abuse.**
Allow only `http(s)` targets, rate-limit link creation per user ([chapter 01](../01-rate-limiter/)), and rate-limit failed lookups to slow down guessing.

## 6. Follow-ups you'll get

1. **"One link gets a million clicks a minute."** CDN plus per-server in-memory caching: the database should barely notice. Count clicks asynchronously through a queue, never as one row update per click. Then protect the moment its cache entry expires ([chapter 20](../20-caching-strategies/)): in the chapter 20 demo, a hot key at 200 requests per second sent about 41 reloads to the database at once; single-flight cut that to 1, and XFetch refreshed it early so only 1 request waited.
2. **"Same URL shortened twice: same code?"** Different codes are simpler and keep per-user analytics separate. Reusing codes needs a reverse index and leaks that someone else shortened it.
3. **"Custom aliases?"** Same table, a uniqueness check, and a reserved-word list.
4. **"Deleting a link?"** Delete from the store *and* evict the cache entry, or the link keeps working until it expires from the cache.

## 7. Red flags interviewers notice

- Auto-increment IDs with no mention of enumeration.
- No estimate of the read/write ratio, so no reason given for caching.
- A 301 redirect chosen without discussing analytics.
- Counting clicks with a database row update per click.
