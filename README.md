# System Design Mastery (Ruby Edition)

> Ruby port of [mannietech15/system-design-mastery](https://github.com/mannietech15/system-design-mastery) built for Ruby & Ruby on Rails developers.

**Most system design resources tell you how things work. This one lets you run them.**

26 core system design concepts, each as roughly 100–150 lines of readable, zero-runtime-dependency Ruby that you run with one command (`ruby demo.rb`), and that **shows you the idea working**: the double charge an idempotency key prevents, the 80% of keys that move when you add a server to `hash % N`, the committed write a Raft cluster refuses to lose. Each chapter then tells you what real systems (and Ruby on Rails stacks) do differently, and what interviewers will ask you about it.

- **Runnable, not just readable.** `ruby demo.rb` prints the concept happening. Ruby 3.2+ standard library only (RSpec only for tests and challenges).
- **Every number is real.** Every README's demo output and "Predict, then run" quote comes directly from running the Ruby implementation.
- **Built for interviews.** 208 interview questions (8 per chapter), each with an answer hint and the follow-up you'll likely get next, plus [11 full mock interviews](interviews/), a [104-question terminal quiz](quiz.rb), a [4-week study plan](STUDY_PLAN.md), and the questions as an [Anki flashcard deck](flashcards/system-design-mastery.tsv).
- **Sourced.** Claims about Redis, Stripe, Cassandra, AWS, Raft, PostgreSQL, and Rails link to primary sources.
- **Tested.** 414 RSpec examples across all 26 chapters, 4 end-to-end designs, the terminal quiz, and the flashcard generator—including property tests and chaos simulations.

## Start in 30 seconds

```bash
cd /home/gemsessence/Documents/system-design-mastery-rails
bundle install
bundle exec rspec              # run all 414 specs across the entire repo

cd 03-consistent-hashing
ruby demo.rb                   # watch it work
rspec                          # see what it guarantees
rspec challenges_spec.rb       # try the hands-on challenges (fails until solved)
```

**Have an hour?** [START_HERE.md](START_HERE.md) is a guided first hour: four demos, and a question to answer before each one, so you find out what you actually expected.

## The chapters

### Part 1 · Handling traffic

| # | Chapter | What the demo proves |
|---|---|---|
| 01 | [Rate Limiter](01-rate-limiter/) | Both algorithms cut a 30-request burst to 10, then disagree: the token bucket allows 9 more in the next half second, the sliding window allows 0 |
| 04 | [Load Balancer](04-load-balancer/) | Least connections cuts average request time from 4.67 to 2.53 ticks around one slow server; health checks let 2 requests hit a dead one first |
| 07 | [Circuit Breaker](07-circuit-breaker/) | Turns 73 two-second timeouts into instant failures, saving 146.2 s of waiting, yet trips 2.4 s *after* the outage, for a reason you need to know |
| 13 | [Idempotency Keys & Retries](13-idempotency-and-retries/) | Lost replies charge 201 customers twice without idempotency keys and 0 with them; jitter cuts a 1,000-request retry spike to 148 |
| 24 | [Distributed Tracing](24-distributed-tracing/) | Halving a service off the critical path saves 0 ms, on it 40 ms; one service dropping `traceparent` splits a trace in two; head sampling keeps 5 of 41 failures, tail sampling all 41 |

### Part 2 · Storing and finding data at scale

| # | Chapter | What the demo proves |
|---|---|---|
| 02 | [LRU Cache](02-lru-cache/) | A cache holding 1% of the keys serves 21% of requests; 20% of the keys serves 70% |
| 03 | [Consistent Hashing](03-consistent-hashing/) | Adding a 5th server moves 80% of keys with `hash % N` and 17% with a hash ring, and shows why Ruby's `String#hash` breaks it |
| 05 | [URL Shortener](05-url-shortener/) | From one known sequential code, an attacker finds all 999 other links; 10,000 guesses at random codes find 0 |
| 20 | [Caching Strategies](20-caching-strategies/) | Cache-aside hit 66.7% against write-through's 95.0%; a hot key's stampede of about 40 database loads drops to 1 with single-flight or XFetch |
| 21 | [CDN & Edge Caching](21-cdn-edge-caching/) | Origin requests fell from 50,000 to 10,551 and latency from 170 to 52 ms; a raw cache key cut hits from 79% to 34% |
| 08 | [Bloom Filter](08-bloom-filter/) | 23.4 KB answers "definitely not here" for 99% of missing keys with zero false negatives; overfilled 5x, it's wrong 83% of the time |
| 12 | [Database Sharding](12-database-sharding/) | Range sharding on increasing IDs sends 100% of new writes to one shard; hashing fixes that but makes every range query ask all shards |
| 16 | [Geohashing](16-geohashing/) | Two points 69 m apart share no prefix; searching 9 cells checks 446 shops instead of 50,000, while skipping the neighbours misses 53% |
| 22 | [Inverted Index & Search](22-search-inverted-index/) | A rare-word query checks 379 postings instead of 50,000 titles with identical results; counting matches ranks a keyword-stuffed listing first, BM25 ranks it last |

### Part 3 · Never losing a write

| # | Chapter | What the demo proves |
|---|---|---|
| 06 | [Message Queue](06-message-queue/) | A worker crash causes 2 duplicate deliveries, a zombie worker's stale acknowledgement is refused, and a poison message reaches the dead-letter queue |
| 11 | [Write-Ahead Log](11-write-ahead-log/) | Every acknowledged write survives a crash, a half-written record is cut off safely, and damage mid-log stops start-up instead of deleting good records |
| 14 | [Event Sourcing](14-event-sourcing/) | Two servers overdraw an account to -50 without a version check; with one, the second withdrawal is re-decided and refused |
| 19 | [Database Replication](19-database-replication/) | Reading 50 ms after a write, 101 of 200 users saw stale data on a replica; async failover lost 3 confirmed writes, semi-sync 20 when its acking replica died too |
| 23 | [Stream Processing & Windowing](23-stream-windowing/) | Counting by arrival time puts 2,943 taps in the wrong minute; a 30 s watermark makes first results 96.8% complete, and allowed lateness makes every count exact |

### Part 4 · Coordinating many machines

| # | Chapter | What the demo proves |
|---|---|---|
| 09 | [Distributed Lock](09-distributed-lock/) | A client paused past its lease overwrites newer data even though the lock service worked perfectly; fencing tokens reject the stale write |
| 10 | [Leader Election](10-leader-election/) | A crashed leader is replaced in 130 ms; during a partition two nodes believe they lead; identical timeouts deadlock 100 of 100 elections |
| 15 | [Gossip Protocol](15-gossip-protocol/) | 10,000 nodes learn an update in 12 rounds at 2 messages per node per round, even with 30% message loss and 20% of nodes dead |
| 17 | [Merkle Trees](17-merkle-trees/) | 47 hash comparisons find 3 differences among 100,000 keys, and one hashing shortcut lets a forged dataset match the real root |
| 18 | [Raft Consensus](18-raft-consensus/) | In 200 randomized crash-and-partition runs: 0 safety violations with Raft's voting rule, 187 without it |

### Part 5 · Security

| # | Chapter | What the demo proves |
|---|---|---|
| 25 | [Authorization](25-authorization/) | Checking only the login lets one employee read 2,986 other people's documents; random IDs hide them until IDs leak (25 of 25 read); checking every request: 0. Answering 403 reveals 1,986 real IDs, 404 reveals 0 |

### Part 6 · Planning

| # | Chapter | What the demo proves |
|---|---|---|
| 26 | [Capacity Estimation](26-capacity-estimation/) | Rounding every input to one digit changes no estimate by more than 22%; Little's Law predicts 154.8 requests in flight and the simulation measures 154.5; one worker at 95% busy takes 16x its work time, at 50% 2x |

## Ace the interview: classic prompts and the chapters that answer them

Each prompt has a **full 45-minute mock interview** in [`interviews/`](interviews/): clarifying questions, estimates, API, architecture, deep dives that cite the chapter demos, follow-ups, and the red flags interviewers notice.

**Then run the whole design, not just its parts.** [Design 01: URL shortener](designs/01-url-shortener/) requires chapters 01, 02, 03 and 05 and wires them into one service. Its demo sends 100,000 redirects through it (85% never reach the database), adds a cache server mid-traffic (database reads rise 40% with a hash ring and 166% with `hash % N`), and lets a scraper guess 10,000 codes (it finds 0, and the rate limiter lets only 69 reach the database). [Design 02: chat app](designs/02-chat-app/) runs the three traps of a chat app: server clocks 80 ms apart put 14.0% of replies above their question (sequence numbers: 0), retries on a lossy network store 476 duplicates without a `client_message_id` (0 with one), and 100 crash-prone phones still show every message once, in order. [Design 03: payment system](designs/03-payment-system/) charges 2,000 orders through lost replies and crashing workers: 543 orders are charged more than once without idempotency keys, 177 with keys at the API alone, and 0 when the same key goes all the way to the card provider. Calling a provider timeout a failure charges 93 customers for failed orders, and nightly reconciliation finds and refunds all 750 extra charges. [Design 04: news feed](designs/04-news-feed/) runs the same traffic through push, pull and a hybrid: pushing every post to every follower falls 150 s behind because of a few celebrities, pulling reads 24.4 post lists per timeline, and the hybrid has no lag with 12% of push's writes and 51% of pull's reads. All three show 10,000 of 10,000 users the same timeline. See [`designs/`](designs/).

| When the interviewer says... | Read | What you'll be able to discuss |
|---|---|---|
| ["Design a rate limiter"](interviews/01-rate-limiter.md) | 01, 13, 04 | Token bucket vs. sliding window, Redis + Lua atomicity, global limits across regions, 429 + `Retry-After` |
| ["Design TinyURL"](interviews/02-url-shortener.md) | 05, 02, 12, 01, 20, 21 | Base62, collision maths, enumeration attacks, 301 vs. 302, caching the read path, sharding the store, CDN cache keys, stampedes on viral links |
| ["Design a distributed cache"](interviews/03-distributed-cache.md) | 02, 03, 15, 17, 20 | Eviction, consistent hashing with virtual nodes, hot keys, membership by gossip, repairing replicas, stampede defences, write-through vs. write-back |
| ["Design a key-value store"](interviews/04-key-value-store.md) (Dynamo, Cassandra) | 03, 08, 11, 15, 17, 18, 19 | Partitioning, Bloom filters on the read path, durability, failure detection, anti-entropy, consensus, stale replica reads |
| ["Design a payment system"](interviews/05-payment-system.md) | 13, 06, 14, 09, 19, 24 | Idempotency keys, at-least-once delivery, an event-sourced ledger, optimistic concurrency, fencing, replication modes for the ledger, tracing a slow checkout |
| ["Design a notification or email service"](interviews/06-notification-service.md) | 06, 13, 07, 01, 23, 24 | Queues and fan-out, dead-letter queues, retries with jitter, breakers on flaky providers, tracing a lost message, late webhooks |
| ["Design nearby drivers"](interviews/07-nearby-drivers.md) (Uber, Yelp) | 16, 12, 02, 23 | Geohash cells and neighbours, sharding by region, caching hot areas, moving objects, late and out-of-order pings |
| ["Design a job scheduler"](interviews/08-job-scheduler.md) | 09, 10, 06, 13 | Leases and fencing so a job runs once, electing the scheduler, queues for the work |
| ["Design a config or coordination service"](interviews/09-coordination-service.md) | 10, 18, 09, 11, 19 | Terms and majorities, log replication, odd cluster sizes, leases built on consensus, why async replication isn't enough |
| ["Design a chat or messaging app"](interviews/10-chat-app.md) | 06, 04, 12, 13, 19, 21, 22 | Per-conversation ordering, connection balancing, sharding by user, duplicate-safe delivery, read-your-writes, media on a CDN, history search |
| ["Design a news feed"](interviews/11-news-feed.md) (Twitter, Instagram) | 06, 02, 12, 03, 20, 21, 26 | Push vs. pull vs. hybrid fan-out, the celebrity problem, timelines as a cache of post IDs, caching only active users, sharding by user, hot post lists, sizing the fan-out workers |

## Test yourself

```bash
ruby quiz.rb        # 10 random questions across all chapters
ruby quiz.rb 03     # every question for one chapter
ruby quiz.rb all    # all 104 questions, shuffled
```

A 104-question multiple-choice quiz (4 per chapter, separate from the 208 interview questions), each with an explanation and the chapter to reread if you miss it. Every chapter also has two hands-on challenges: build the feature, then run `rspec challenges_spec.rb` to check it.

## Night-before cheat sheet

[CHEATSHEET.md](CHEATSHEET.md) puts all 26 chapters on one page: the idea, the trade-off, the number to remember from each demo, and the interview question it answers.

## What's inside every chapter

1. **The problem**, as a concrete scenario with real-feeling numbers.
2. **How it works**, with every term defined before it's used.
3. **The code**: roughly 100–150 commented lines of Ruby, with README links to the exact lines that matter.
4. **A deterministic demo** whose real output is in the README, plus what to notice in it.
5. **Trade-offs**: the approach against its alternatives, and what the chapter deliberately leaves out.
6. **How it's done in production**, with primary sources and Ruby/Rails production equivalents.
7. **8 interview questions**, each with an answer hint and the likely follow-up.
8. **Red flags**: the mistakes that make interviewers mark you down.
9. **Two hands-on challenges** in `challenges_spec.rb`, with RSpec specs that pass once you've built them.
10. **Go further**: papers, docs and talks.

## How to study

**Have a month? Follow the [4-week study plan](STUDY_PLAN.md):** one chapter a day, a mock interview every week, checkboxes to tick as you go, and all 208 interview questions as an [Anki flashcard deck](STUDY_PLAN.md#flashcards).

Shorter routes:

- **Interview in two weeks:** 01, 05, 02, 03, 04, 13, 06, 12. Run each demo, then answer that chapter's interview questions out loud before reading the hints.
- **Fundamentals first:** go in number order. Later chapters require earlier ones (05 uses 02's cache, 12 uses 03's hash, 18 builds on 10's election, 25 uses 05's shortener), so each one builds on what you've already read.
- **Distributed systems deep dive:** 09, 10, 15, 17, 18, after 03 and 11.
- **Data at scale:** 19, 20, 21, 22, 23, then 24 to see where a request's time goes.
- **Security:** 05, then 25: why unguessable IDs aren't the same as access control.
- **Before any mock interview:** 26, to size the system in the first five minutes and say why you plan for 70% busy.

The best way to learn any chapter: change one constant in `demo.rb`, predict the new output, then run it.

## License

[MIT](LICENSE)
