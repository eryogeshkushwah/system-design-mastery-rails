# 03 · Consistent Hashing

> Spread keys over servers so that adding or losing a server moves as little data as possible.

## The problem

Your cache is too big for one machine, so you split it across 4 servers. Each slice is called a **shard**. Every app server needs to agree on which shard holds `user:42`, and the obvious rule is `hash(key) % 4`.

It works until traffic grows and you add a fifth server. Now the rule is `hash(key) % 5`, and for about 4 out of 5 keys the answer changes. Those keys are suddenly "missing" from the server everyone now asks. Your cache hit rate collapses and the database behind it takes the full load, exactly when you were adding capacity because load was high.

## How it works

**Consistent hashing** puts servers and keys on the same circle, called the **ring**.

1. Hash each server's name to a number and place the server at that point on the ring.
2. Hash each key the same way. The key belongs to the **first server point found walking clockwise** from it.
3. When server E joins, it only takes over the keys between its point and the point before it. Every other key keeps its server.

The result: adding the Nth server moves about 1/N of the keys, all of them *to* the new server. With `% N`, most keys move, mostly between old servers that didn't change at all.

**Virtual nodes.** With one point per server, the gaps between points are random, so one server can own a huge arc and another a tiny one. The fix is to give each server many points, called **virtual nodes**: `cache-a#vnode0`, `cache-a#vnode1`, and so on. Each server then owns many small arcs, and the sizes average out. Virtual nodes also let a bigger machine take more points (`weight`), and when a server dies, its many small arcs are picked up by *all* the other servers instead of one unlucky neighbour.

**Which hash?** It must give the same number on every machine, every time. Ruby's built-in `String#hash` doesn't: Ruby salts its SipHash per process, so two app servers (or two Puma workers) disagree about the same key. The demo spawns two fresh Ruby processes to prove it. This chapter uses MD5, which is fine here because the goal is an even spread, not security.

## The code

All in [consistent_hashing.rb](consistent_hashing.rb):

- [`ConsistentHashing.stable_hash`](consistent_hashing.rb#L28-L33): MD5 as a 128-bit integer.
- [`HashRing#add_node`](consistent_hashing.rb#L60-L72): hashes `node#vnodeI` for each virtual node and inserts it into two parallel sorted arrays: positions, and the node owning each one.
- [`HashRing#first_index`](consistent_hashing.rb#L112-L120): a binary search (`bsearch_index`) for the first point strictly after the key, so a lookup is O(log number-of-points). Wrapping `nil` back to index `0` makes it a ring rather than a line.
- [`HashRing#nodes_for`](consistent_hashing.rb#L94-L108): picks the servers that hold *copies* of a key. It keeps walking clockwise and skips points owned by a server it already picked. Without the skip, two neighbouring virtual nodes of the same machine could both "hold a copy", and losing that one machine would lose every copy.

## Run it

```bash
ruby demo.rb
rspec
```

The demo is a simulation: the servers are just names and no data moves. It works out where each of 10,000 keys lives before and after, then counts the differences. Real output (process hashes in `[1/3]` vary per run because Ruby randomizes `String#hash` per process):

```text
SIMULATION: 10,000 keys spread over 4 cache servers, then one more is added

[1/3] Why not Ruby's built-in String#hash? Same key, two processes:
      process 1: "user:42".hash = -2351448984041282737 (% 4 = 3)
      process 2: "user:42".hash = 1372550664551611889 (% 4 = 1)
      Each process salts String hashes differently, so two app servers would disagree
      about where a key lives. This chapter uses MD5 instead: same answer everywhere.

[2/3] Add server number 5. How many keys now live somewhere else?
      method                    keys moved    share
      hash(key) % N                  7,960    79.6%
      hash ring, 100 vnodes          1,656    16.6%
      The ideal is 1/5 = 20%. Of the ring's moved keys, 1,656 went to the new server
      and 0 moved between old servers.

[3/3] Why virtual nodes? Keys per server (5 servers, ideal 2,000 each):
      vnodes/server     fewest    most  most / ideal
      1                      7   6,369         3.18x
      10                   929   3,001         1.50x
      100                1,656   2,347         1.17x
      1000               1,925   2,082         1.04x

RESULT: adding a server moved 80% of keys with hash % N and 17% with a hash ring.
        With 1 point per server the busiest server got 3.18x its fair share; with 100, 1.17x.
```

Three things to notice:

- **Part 2:** the ring moved every one of its keys *to the new server*, and none between old servers. That's the guarantee, and a spec checks it on every run.
- **Part 2:** the ring moved 16.6%, not the ideal 20%. The new server simply drew a slightly small share of the ring. Its count is the "fewest" value in the 100-vnode row of part 3.
- **Part 3:** with 1 point per server, one server got 7 keys out of 10,000 and another got 6,369. Real clusters that skip virtual nodes see this kind of imbalance.

## Predict, then run

Change one line in [demo.rb](demo.rb), write down what you expect, then run it.

1. **Nine servers instead of four** (change `SERVERS = %w[cache-a cache-b cache-c cache-d cache-f cache-g cache-h cache-i cache-j].freeze`): server number 10 joins. What share of keys moves with `hash % N`, and with the ring?
   <details><summary>Answer</summary>

   ```text
   hash(key) % N                  9,000    90.0%
   hash ring, 100 vnodes            916     9.2%
   ```
   `hash % N` gets *worse* as the cluster grows: going from N to N + 1 servers moves N/(N + 1) of all keys, so 90% here, and 99% at 100 servers. The ring moves about 1/(N + 1), the share the new server should own, so it gets *better*. The bigger your cluster, the more consistent hashing matters.
   </details>

2. **`SERVERS = %w[cache-a].freeze`**: a second server joins a cluster of one. Which method moves fewer keys?
   <details><summary>Answer</summary>

   ```text
   hash(key) % N                  4,974    49.7%
   hash ring, 100 vnodes          5,062    50.6%
   ```
   Neither: both move about half, and that's the minimum. The new server must own half of the keys, so half of them have to move. `hash % N` is only wasteful when keys move between *old* servers, and with one old server there's nowhere else for them to go. That's a useful interview point: consistent hashing pays off as N grows, not at N = 2.
   </details>

## Trade-offs

| | `hash % N` | Hash ring + virtual nodes | Jump consistent hash | Rendezvous hashing |
|---|---|---|---|---|
| Keys moved when N changes | ~(N-1)/N | ~1/N | ~1/N | ~1/N |
| Memory | None | One entry per virtual node | None | None |
| Lookup cost | O(1) | O(log points) | Fast, no table to search | O(N): scores every server |
| Remove an arbitrary server | No | Yes | No: servers are numbered, only the last can go | Yes |
| Weights | No | Yes, via virtual node count | No | Yes, with a weighted score |

- **Rendezvous hashing** (highest random weight): for each key, score every server with `hash(key, server)` and pick the highest. It's simple and has no ring, but costs O(N) per lookup.
- **More virtual nodes** give better balance but use more memory, slow down membership changes, and mean more points for every client to agree on.
- **What this chapter leaves out:** moving the data itself. Knowing which keys should move is the easy half. Copying them while reads and writes continue, without serving stale data, is where production systems spend their complexity.

**Hot keys are not solved by any of this.** Consistent hashing balances the *number of keys*. If one key gets 30% of all traffic, like a celebrity's profile, the server that owns it melts whatever the ring looks like. The fixes are different: cache that key in more places, or split it into `key#1` to `key#k` and spread those.

## How it's done in production

- **Amazon Dynamo** (2007 paper): Dynamo applies MD5 to each key to get a 128-bit identifier and places keys and nodes on a ring. The paper names two problems with basic consistent hashing: random positions give non-uniform load, and it ignores differences in node capacity. Its answer is virtual nodes ("tokens"). It lists the benefits: a failed node's load spreads evenly across the rest, a new node takes roughly equal load from all the others, and the number of virtual nodes can match each machine's capacity. For replication it walks the ring and skips positions so a key's replicas land on distinct physical nodes, just like `nodes_for`.
- **Apache Cassandra** maps every node to one or more tokens on a hash ring, and uses virtual nodes to spread load. Its docs say older versions needed many tokens per node (256 by default) because tokens were placed randomly. Since 3.x a deterministic token allocator gets good balance with far fewer tokens.
- **Jump consistent hash** (Lamping and Veach, 2014) needs no memory at all and is faster than a ring. Its main limitation, per the paper, is that buckets must be numbered sequentially, so you can only add or remove at the end. That suits storage shards that only grow, but not a cache fleet where any machine can die.
- **Rails / Dalli (memcached client)** uses consistent hashing (Ketama) across memcached servers so adding or restarting one cache node doesn't invalidate the whole Rails cache.

## Interview angle

1. "How do you shard a cache across servers?" Use consistent hashing with virtual nodes, so adding a server moves about 1/N of the keys instead of nearly all of them. *Likely follow-up:* how many virtual nodes? Enough that the busiest server's share is within your tolerance. Measure it the way part 3 of the demo does.
2. "What happens when a server dies?" Its arcs go to the next points clockwise. With virtual nodes, that's spread across all the survivors. Those keys are cache misses until they're refilled, so expect a burst of database load. *Likely follow-up:* how do clients find out? Through a membership system such as health checks, a config service, or gossip (chapter 15).
3. "How would you replicate each key 3 times?" Walk clockwise and take the first 3 *distinct* physical servers. In production, also make them distinct racks or availability zones. *Likely follow-up:* one of the 3 servers dies. What happens to its copies? The next distinct server clockwise becomes the third copy and is filled from the survivors. Only the dead server's keys have to move.
4. "Does consistent hashing fix hot keys?" No. It balances key counts, not traffic. Replicate the hot key, cache it closer to clients, or split it into sub-keys. *Likely follow-up:* how do you find hot keys? Count requests per key on each server, or sample them, and alert when one key takes a large share of a server's traffic.
5. "Why not use the language's built-in hash function?" It may be randomised per process (`String#hash` in Ruby uses a per-process SipHash seed) or differ between languages and versions. Every client must compute the same number, so use a fixed, documented hash. *Likely follow-up:* which hash would you use? Any fixed, well-mixed hash that every client implements the same way. This chapter uses MD5 for its even spread, not for security; a faster non-cryptographic hash works too, as long as every client agrees.
6. "How do clients learn which servers are on the ring?" Either a coordination service (such as ZooKeeper or etcd) holds the member list and clients watch it for changes, nodes spread membership by gossip (chapter 15), or a routing proxy owns the ring so clients never need it. *Likely follow-up:* what happens while clients disagree? Some requests reach the wrong node. Design for it: the old owner forwards, or, for a cache, it is simply a miss.
7. "How many virtual nodes should each server have?" Enough for acceptable balance, which you measure. The demo shows the busiest server at 1.17x its fair share with 100 virtual nodes and 1.04x with 1,000. More points cost memory on every client, make membership changes slower, and mean more state to share. Lookup time barely changes, since it grows with the logarithm of the number of points. *Likely follow-up:* how do you give a bigger server more keys? More virtual nodes, in proportion to its capacity. The chapter's `add_node` takes a `weight:` for exactly that.
8. "Keys are moving to a new node. What happens to reads and writes during the move?" For a cache, nothing special: moved keys are misses and refill. For a database, the new node must copy the range from the old owner while traffic continues. Typically the range is marked as moving, writes go to both owners or are forwarded, reads fall back to the old owner until the copy is verified, and only then does ownership switch. *Likely follow-up:* what if the new node crashes during the copy? Ownership hasn't switched yet, so the old owner still serves the range. Restart the copy, and switch only once it's verified.

## Red flags

What makes an interviewer mark you down on this topic:

- Sharding with `hash(key) % N`: adding one server moves about 80% of keys.
- Using a language's built-in hash that differs between processes.
- Consistent hashing without virtual nodes: one server got 3.18x its share in the demo.
- Claiming consistent hashing fixes hot keys. It balances key counts, not traffic.

## Challenges

Build these yourself in [consistent_hashing.rb](consistent_hashing.rb), then run `rspec challenges_spec.rb`. Its specs fail until each challenge works, and pass when you've got it.

1. **Rendezvous hashing:** pick the node with the highest `stable_hash("#{node}:#{key}")`. *Hint:* it's a one-line `max_by`. Then think about why adding a node only moves keys to it.
2. **Jump consistent hash:** implement Lamping and Veach's zero-memory consistent hash. *Hint:* the paper (linked below) gives the whole algorithm in a few lines; keep the 64-bit arithmetic with `& ((1 << 64) - 1)`.

## Go further

- DeCandia et al., [Dynamo: Amazon's Highly Available Key-value Store](https://www.allthingsdistributed.com/files/amazon-dynamo-sosp2007.pdf) (SOSP 2007), §4.2 Partitioning and §4.3 Replication.
- Apache Cassandra, [Dynamo-style architecture](https://cassandra.apache.org/doc/latest/cassandra/architecture/dynamo.html): tokens, virtual nodes and token allocation.
- Lamping and Veach, [A Fast, Minimal Memory, Consistent Hash Algorithm](https://arxiv.org/abs/1406.2294) (2014): jump consistent hash.
- Ruby docs, [`Object#hash`](https://docs.ruby-lang.org/en/master/Object.html#method-i-hash): process-specific hash seeds in Ruby.
