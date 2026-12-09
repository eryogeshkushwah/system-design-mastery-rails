# frozen_string_literal: true

# The quiz question bank: 4 questions per chapter (104 total across Chapters 01-26).
#
# Each question: Question.new(chapter:, prompt:, options:, answer:, explanation:)
# Every answer is taken from the chapter it belongs to, so the explanation points back there.

module SystemDesignQuiz
  Question = Data.define(:chapter, :prompt, :options, :answer, :explanation)

  QUESTIONS = [
    Question.new(
      chapter: "01",
      prompt: "A token bucket has capacity 10 and refills 10 tokens per second. It's full. " \
              "30 requests arrive at the same instant. How many are allowed?",
      options: %w[30 10 0 20],
      answer: 1,
      explanation: "A full bucket holds 10 tokens, and each request spends one. The other 20 are rejected."
    ),
    Question.new(
      chapter: "01",
      prompt: "Why does a fixed-window limiter (reset the counter every second) leak?",
      options: [
        "It never resets",
        "It can allow twice the limit around a window boundary",
        "It blocks all bursts",
        "It needs one timestamp per request"
      ],
      answer: 1,
      explanation: "10 requests at 0.99 s and 10 more at 1.01 s both fit their own window: 20 in 0.02 s."
    ),
    Question.new(
      chapter: "01",
      prompt: "50 API servers each keep their own in-memory limit of 100/s per client. " \
              "What limit does a client really get?",
      options: ["100/s", "50/s", "5,000/s", "It depends on the algorithm"],
      answer: 2,
      explanation: "Each server allows 100/s independently, so the client can get 50 x 100. Share the state."
    ),
    Question.new(
      chapter: "01",
      prompt: 'Which HTTP status code means "too many requests"?',
      options: %w[403 429 503 418],
      answer: 1,
      explanation: "429 Too Many Requests, ideally with a Retry-After header saying how long to wait."
    ),

    Question.new(
      chapter: "02",
      prompt: "What gives an LRU cache O(1) get AND O(1) eviction?",
      options: ["A sorted array", "A hash map plus a doubly linked list", "A heap", "A binary search tree"],
      answer: 1,
      explanation: "The map finds a node in O(1); the list's order says who is oldest, also in O(1)."
    ),
    Question.new(
      chapter: "02",
      prompt: "Why must the linked list be DOUBLY linked?",
      options: [
        "To save memory",
        "To unlink a node you must update the node before it, without walking",
        "So it can be sorted",
        "Ruby requires it"
      ],
      answer: 1,
      explanation: "Unlinking needs the previous node. With a prev pointer that's O(1); without it, O(n)."
    ),
    Question.new(
      chapter: "02",
      prompt: "A size-2 LRU cache holds a then b. You read a, then put c. What's evicted?",
      options: %w[a b c Nothing],
      answer: 1,
      explanation: "Reading a made it most recent, so b is now the least recently used."
    ),
    Question.new(
      chapter: "02",
      prompt: "Why does a small cache serve a large share of real traffic?",
      options: [
        "Caches compress data",
        "Popularity is skewed: a few keys get most requests",
        "Databases are slow",
        "LRU predicts the future"
      ],
      answer: 1,
      explanation: "In the demo, caching 1% of keys answered 21% of requests under a Zipf distribution."
    ),

    Question.new(
      chapter: "03",
      prompt: "You shard keys with hash(key) % 4 and add a 5th server. Roughly what share of keys move?",
      options: %w[20% 50% 80% 100%],
      answer: 2,
      explanation: "Changing N changes the answer for most keys: the demo measured 79.6%."
    ),
    Question.new(
      chapter: "03",
      prompt: "With a hash ring, where do moved keys go when a server is added?",
      options: [
        "Spread across all servers",
        "Only to the new server",
        "To the next server clockwise",
        "Back to the client"
      ],
      answer: 1,
      explanation: "The new server takes over the arcs just before its points; nothing moves between old ones."
    ),
    Question.new(
      chapter: "03",
      prompt: "Why add virtual nodes?",
      options: [
        "To use less memory",
        "To even out how much of the ring each server owns",
        "To make lookups O(1)",
        "To encrypt keys"
      ],
      answer: 1,
      explanation: "With 1 point per server, one server got 3.18x its fair share in the demo; with 100, 1.17x."
    ),
    Question.new(
      chapter: "03",
      prompt: "Why not use Ruby's built-in String#hash for sharding?",
      options: [
        "It's too slow",
        "String hashes are salted per process, so servers disagree",
        "It returns negative numbers",
        "It only works on integers"
      ],
      answer: 1,
      explanation: "Ruby salts String hashes per process. Use a fixed hash like MD5."
    ),

    Question.new(
      chapter: "04",
      prompt: "One backend is 5x slower than the others. Which strategy sends it less work?",
      options: ["Round robin", "Least connections", "Random", "Smooth weighted round robin"],
      answer: 1,
      explanation: "Its requests finish slowly, so its active count stays high and it's picked less."
    ),
    Question.new(
      chapter: "04",
      prompt: "Why does a load balancer wait for several failed health checks in a row?",
      options: [
        "To save bandwidth",
        "So one blip doesn't take a healthy server out",
        "It's required by HTTP",
        "To let the cache warm up"
      ],
      answer: 1,
      explanation: "A threshold filters noise; the cost is a detection window where requests still fail."
    ),
    Question.new(
      chapter: "04",
      prompt: "Smooth weighted round robin with weights 5:1:1 produces which first 7 picks?",
      options: ["a a a a a b c", "a a b a c a a", "a b c a b c a", "a b a c a a a"],
      answer: 1,
      explanation: "It interleaves the heavy backend instead of sending it 5 requests in a row."
    ),
    Question.new(
      chapter: "04",
      prompt: "When is it safe for a balancer to retry a failed request on another backend?",
      options: ["Always", "Never", "When the request is idempotent", "Only for POST"],
      answer: 2,
      explanation: "Retrying a non-idempotent request, like a payment, can apply it twice."
    ),

    Question.new(
      chapter: "05",
      prompt: "An attacker sees one sequential short code. What can they do?",
      options: [
        "Nothing",
        "Count upward and find other people's links",
        "Delete links",
        "Decrypt the URL"
      ],
      answer: 1,
      explanation: "In the demo, counting up from one code found all 999 other links."
    ),
    Question.new(
      chapter: "05",
      prompt: "How many codes do 7 base62 characters give?",
      options: ["62 million", "About 3.5 billion", "About 3.5 trillion", "About 3.5 quadrillion"],
      answer: 2,
      explanation: "62 to the power 7 is 3,521,614,606,208."
    ),
    Question.new(
      chapter: "05",
      prompt: "Why might a shortener choose 302 over 301?",
      options: [
        "302 is faster",
        "A 301 may be cached, so you lose analytics and can't disable links",
        "301 is deprecated",
        "302 is encrypted"
      ],
      answer: 1,
      explanation: "RFC 9110 calls 301 heuristically cacheable; browsers may stop asking you."
    ),
    Question.new(
      chapter: "05",
      prompt: "Why must random codes be checked before saving?",
      options: [
        "To compress them",
        "Two links could draw the same code (the birthday problem)",
        "To sort them",
        "They never collide"
      ],
      answer: 1,
      explanation: "Collisions are rare at first but grow with the square of the number of links."
    ),

    Question.new(
      chapter: "06",
      prompt: "In at-least-once delivery, when is a message deleted?",
      options: [
        "When it's sent",
        "When it's received",
        "When the consumer acknowledges it",
        "After a fixed time"
      ],
      answer: 2,
      explanation: "Receiving only hides it; if the consumer crashes, it reappears after the timeout."
    ),
    Question.new(
      chapter: "06",
      prompt: "What does at-least-once delivery force your consumer to be?",
      options: %w[Fast Idempotent Stateless Single-threaded],
      answer: 1,
      explanation: "Messages can arrive twice, so processing twice must have the effect of once."
    ),
    Question.new(
      chapter: "06",
      prompt: "Why give each receive a fresh receipt?",
      options: [
        "For logging",
        "So a late worker can't delete a message another worker now holds",
        "To encrypt messages",
        "To order messages"
      ],
      answer: 1,
      explanation: "Only the latest receipt can acknowledge; the stale one is refused."
    ),
    Question.new(
      chapter: "06",
      prompt: "A message fails every time it's processed. What stops it looping forever?",
      options: [
        "A bigger timeout",
        "A dead-letter queue after a maximum receive count",
        "Deleting the queue",
        "Retrying faster"
      ],
      answer: 1,
      explanation: "After max receives it's parked for a human, instead of burning capacity forever."
    ),

    Question.new(
      chapter: "07",
      prompt: "What does an OPEN circuit breaker do?",
      options: [
        "Sends every call",
        "Fails calls instantly without sending them",
        "Sends a few trial calls",
        "Queues calls for later"
      ],
      answer: 1,
      explanation: "Failing fast protects your threads and gives the dependency room to recover."
    ),
    Question.new(
      chapter: "07",
      prompt: "Why does HALF-OPEN allow only a few trial calls?",
      options: [
        "To save memory",
        "So a recovering service isn't flattened by full traffic",
        "Because of TCP limits",
        "To log errors"
      ],
      answer: 1,
      explanation: "If the trials succeed the breaker closes; if one fails it opens again."
    ),
    Question.new(
      chapter: "07",
      prompt: "In the demo, why did the breaker trip 2.4 s after the dependency died?",
      options: [
        "It was misconfigured",
        "Failures only arrive when the 2-second timeouts expire",
        "The clock was wrong",
        "It waited for 100 calls"
      ],
      answer: 1,
      explanation: "A breaker can only react as fast as failures come back, so shorter timeouts help."
    ),
    Question.new(
      chapter: "07",
      prompt: "Should a 404 Not Found count as a failure for the breaker?",
      options: ["Yes", "No: the dependency is working fine", "Only for GET", "Only in half-open"],
      answer: 1,
      explanation: "Client errors mean the dependency answered correctly; count timeouts, resets and 5xx."
    ),

    Question.new(
      chapter: "08",
      prompt: 'A Bloom filter says "not present". How sure is that?',
      options: ["Never sure", "Certain: there are no false negatives", "About 99%", "Depends on the hash"],
      answer: 1,
      explanation: "Adding a key sets all its bits, so any 0 bit proves it was never added."
    ),
    Question.new(
      chapter: "08",
      prompt: "About how many bits per key give a 1% false-positive rate?",
      options: ["1", "About 10", "About 100", "1,000"],
      answer: 1,
      explanation: "The formula gives 9.6 bits per key with 7 hash functions."
    ),
    Question.new(
      chapter: "08",
      prompt: "Why can't you delete from a standard Bloom filter?",
      options: [
        "It's read-only",
        "Clearing shared bits would create false negatives",
        "Deleting is slow",
        "Bits are encrypted"
      ],
      answer: 1,
      explanation: "Other keys may use the same bits. A counting Bloom filter can delete."
    ),
    Question.new(
      chapter: "08",
      prompt: "What happens if you add 5x the items a filter was sized for?",
      options: [
        "It raises an error",
        'It silently says "probably" to most keys',
        "It grows automatically",
        "Nothing changes"
      ],
      answer: 1,
      explanation: "In the demo it was wrong 83% of the time, with no warning at all."
    ),

    Question.new(
      chapter: "09",
      prompt: "Why are distributed locks usually leases that expire?",
      options: [
        "To save memory",
        "So a crashed holder can't block everyone forever",
        "Because clocks drift",
        "To be faster"
      ],
      answer: 1,
      explanation: "A crashed client never releases; expiry frees the lock automatically."
    ),
    Question.new(
      chapter: "09",
      prompt: "A client pauses past its lease, wakes up and writes. What stops the stale write?",
      options: [
        "Checking the lease first",
        "A fencing token that the storage checks",
        "A longer TTL",
        "Retrying"
      ],
      answer: 1,
      explanation: "The client can pause after any check; only the storage can reject an older token."
    ),
    Question.new(
      chapter: "09",
      prompt: "What's wrong with releasing a lock with a plain DELETE?",
      options: [
        "It's slow",
        "If your lease expired, you might delete someone else's lock",
        "It isn't atomic in Redis",
        "Nothing"
      ],
      answer: 1,
      explanation: "Release only if the lock is still yours: compare, then delete."
    ),
    Question.new(
      chapter: "09",
      prompt: "What must be true of fencing tokens?",
      options: [
        "They're random",
        "They always increase with each lock grant",
        "They're secret",
        "They expire"
      ],
      answer: 1,
      explanation: "A newer holder always has a bigger token, so older ones can be rejected."
    ),

    Question.new(
      chapter: "10",
      prompt: "Why are election timeouts randomized?",
      options: [
        "Security",
        "To avoid split votes where everyone becomes a candidate at once",
        "To save power",
        "Because clocks drift"
      ],
      answer: 1,
      explanation: "With identical timeouts, 100 of 100 simulated elections never finished."
    ),
    Question.new(
      chapter: "10",
      prompt: "How many votes does a candidate need in a 5-node cluster?",
      options: %w[2 3 4 5],
      answer: 1,
      explanation: "A majority of all nodes: 3 of 5, even if some are unreachable."
    ),
    Question.new(
      chapter: "10",
      prompt: "During a partition, can two nodes believe they're leader?",
      options: [
        "No, never",
        "Yes, in different terms, but only one can reach a majority",
        "Yes, in the same term",
        "Only with 2 nodes"
      ],
      answer: 1,
      explanation: "The old leader doesn't know it's cut off; it just can't get anything committed."
    ),
    Question.new(
      chapter: "10",
      prompt: "A node sees a message with a higher term than its own. What does it do?",
      options: [
        "Ignores it",
        "Steps down to follower and adopts that term",
        "Starts an election",
        "Crashes"
      ],
      answer: 1,
      explanation: "A higher term means its own information is stale."
    ),

    Question.new(
      chapter: "11",
      prompt: "What must happen before a write-ahead-logged write is acknowledged?",
      options: [
        "Memory is updated",
        "The log record is written and fsynced",
        "The data file is rewritten",
        "A replica confirms"
      ],
      answer: 1,
      explanation: "Log first, fsync, then apply to memory, then acknowledge."
    ),
    Question.new(
      chapter: "11",
      prompt: "Recovery finds a half-written record at the very end of the log. What should it do?",
      options: [
        "Refuse to start",
        "Cut it off: it was never acknowledged",
        "Replay it anyway",
        "Delete the whole log"
      ],
      answer: 1,
      explanation: "A crash mid-append can only damage the last record, so it's a torn write."
    ),
    Question.new(
      chapter: "11",
      prompt: "Recovery finds a bad checksum in the MIDDLE of the log. What should it do?",
      options: [
        "Truncate there",
        "Stop and alert: that's corruption, not a torn write",
        "Skip the record",
        "Ignore checksums"
      ],
      answer: 1,
      explanation: "Truncating would delete good records after it; the demo's store refused to start."
    ),
    Question.new(
      chapter: "11",
      prompt: "What keeps recovery time from growing forever?",
      options: [
        "Bigger disks",
        "Checkpoints: snapshot the state and start an empty log",
        "Compression",
        "More fsyncs"
      ],
      answer: 1,
      explanation: "In the demo, a checkpoint cut recovery from 2,000 replayed records to 0."
    ),

    Question.new(
      chapter: "12",
      prompt: "You range-shard on an auto-increment ID. Where do new rows go?",
      options: ["Evenly everywhere", "All to the last shard", "To the first shard", "Randomly"],
      answer: 1,
      explanation: "Every new ID is bigger than all existing ones: 100% of new writes hit one shard."
    ),
    Question.new(
      chapter: "12",
      prompt: "What's the main cost of hash sharding?",
      options: [
        "Uneven writes",
        "Range queries must ask every shard",
        "It can't use indexes",
        "It needs more disks"
      ],
      answer: 1,
      explanation: "Neighbouring keys are scattered, so a range scan becomes scatter-gather."
    ),
    Question.new(
      chapter: "12",
      prompt: "A query filters on a column that isn't the shard key. What happens?",
      options: [
        "It fails",
        "It must ask every shard, unless there's a global index",
        "It asks one shard",
        "It uses a cache"
      ],
      answer: 1,
      explanation: "The partitioner only knows where shard-key values live."
    ),
    Question.new(
      chapter: "12",
      prompt: "What should decide the shard key?",
      options: [
        "The primary key",
        "The queries the system must serve",
        "Alphabetical order",
        "The insert rate"
      ],
      answer: 1,
      explanation: "Queries that include the shard key are cheap; all others scatter."
    ),

    Question.new(
      chapter: "13",
      prompt: "The client times out on a payment. What's the safe retry?",
      options: [
        "Retry with a new idempotency key",
        "Retry with the SAME idempotency key",
        "Don't retry",
        "Retry twice"
      ],
      answer: 1,
      explanation: "The same key lets the server replay the original result instead of charging again."
    ),
    Question.new(
      chapter: "13",
      prompt: "What does jitter fix?",
      options: [
        "Too many total retries",
        "Clients retrying at the same instant in synchronized spikes",
        "Lost packets",
        "Slow servers"
      ],
      answer: 1,
      explanation: "Jitter spread out the same 3,000 retries, cutting the worst 10 ms peak from 1,000 down below 200."
    ),
    Question.new(
      chapter: "13",
      prompt: "The same idempotency key arrives with a different amount. What should happen?",
      options: [
        "Charge the new amount",
        "Replay the old result",
        "Reject it as a client error",
        "Charge both"
      ],
      answer: 2,
      explanation: "Guessing which request was meant could charge the wrong amount, so refuse."
    ),
    Question.new(
      chapter: "13",
      prompt: "Three layers each retry 3 times during an outage. One request becomes how many calls at the bottom?",
      options: %w[3 9 27 81],
      answer: 2,
      explanation: "3 x 3 x 3 = 27. Retry at one layer, or use a retry budget."
    ),

    Question.new(
      chapter: "14",
      prompt: "In event sourcing, what is the source of truth?",
      options: ["The current balance", "The append-only list of events", "A snapshot", "The cache"],
      answer: 1,
      explanation: "State is computed by replaying events; snapshots and views are just caches."
    ),
    Question.new(
      chapter: "14",
      prompt: "How do you fix a mistaken event?",
      options: ["Edit it", "Delete it", "Append a new correcting event", "Rewrite the stream"],
      answer: 2,
      explanation: "Events never change; the mistake and its correction both stay visible."
    ),
    Question.new(
      chapter: "14",
      prompt: "Two servers read version 5 and both append a withdrawal. What prevents an overdraft?",
      options: [
        "A bigger balance",
        "Appending with expected_version, so the second append is refused",
        "Locks on the client",
        "Snapshots"
      ],
      answer: 1,
      explanation: "The loser re-reads the stream and decides again against the new state."
    ),
    Question.new(
      chapter: "14",
      prompt: "Why take snapshots?",
      options: [
        "To save history",
        "So rebuilding state doesn't replay every event",
        "To encrypt events",
        "To delete old events"
      ],
      answer: 1,
      explanation: "In the demo, a snapshot cut a rebuild from 10,437 events to 437."
    ),

    Question.new(
      chapter: "15",
      prompt: "Roughly how do rounds-to-reach-everyone grow with cluster size in gossip?",
      options: ["Linearly", "With the logarithm of the size", "Quadratically", "They don't grow"],
      answer: 1,
      explanation: "10,000 nodes needed about 11-12 rounds in the demo, close to log2 of the size."
    ),
    Question.new(
      chapter: "15",
      prompt: "How many messages does each node send per round, as the cluster grows?",
      options: ["Grows with N", "A small constant set by the fanout", "N squared", "Zero"],
      answer: 1,
      explanation: "With fanout 1 and push-pull, each node sends 2 messages a round at any size."
    ),
    Question.new(
      chapter: "15",
      prompt: "What's the cost of a very short failure-detection timeout?",
      options: ["Slower detection", "Many healthy nodes wrongly suspected", "More memory", "Nothing"],
      answer: 1,
      explanation: "In the demo, a 2-round timeout wrongly suspected thousands of healthy pairs."
    ),
    Question.new(
      chapter: "15",
      prompt: 'Why does SWIM add a "suspected" state before "dead"?',
      options: [
        "For logging",
        "To trade slower detection for fewer false failure detections",
        "To save bandwidth",
        "Because of encryption"
      ],
      answer: 1,
      explanation: "A suspected node can refute it before being declared faulty."
    ),

    Question.new(
      chapter: "16",
      prompt: "Two points share no geohash prefix. Are they far apart?",
      options: [
        "Always",
        "Not necessarily: they can be metres apart across a cell edge",
        "Only near the poles",
        "Only at the equator"
      ],
      answer: 1,
      explanation: "The demo's two points were 69 m apart across the Greenwich meridian."
    ),
    Question.new(
      chapter: "16",
      prompt: "Why search a cell AND its 8 neighbours?",
      options: [
        "For speed",
        "A point within the radius can sit just across a cell edge",
        "To sort results",
        "Because cells overlap"
      ],
      answer: 1,
      explanation: "Searching only your own cell missed over half of real results in the demo."
    ),
    Question.new(
      chapter: "16",
      prompt: "Why are geohash cells narrower east-west in London than at the equator?",
      options: [
        "A bug",
        "Lines of longitude get closer together away from the equator",
        "London uses a different hash",
        "Rounding"
      ],
      answer: 1,
      explanation: "Width scales with cos(latitude): 4.89 km becomes about 3.04 km at 51.5 degrees north."
    ),
    Question.new(
      chapter: "16",
      prompt: "What decides the geohash precision for a search?",
      options: [
        "The number of points",
        "The search radius: cells must be at least that big",
        "The latitude only",
        "It's always 6"
      ],
      answer: 1,
      explanation: "Cells smaller than the radius mean the 9-cell search can miss points."
    ),

    Question.new(
      chapter: "17",
      prompt: "Two replicas have equal Merkle roots. What do you know?",
      options: ["Nothing", "Their data is identical", "They differ in one key", "They have the same size"],
      answer: 1,
      explanation: "Any change in any leaf changes the root."
    ),
    Question.new(
      chapter: "17",
      prompt: "How big is an inclusion proof for 1,024 leaves?",
      options: ["1 hash", "10 hashes", "512 hashes", "1,024 hashes"],
      answer: 1,
      explanation: "log2(1,024) = 10 sibling hashes, 320 bytes."
    ),
    Question.new(
      chapter: "17",
      prompt: "Why hash leaves and inner nodes with different prefixes?",
      options: [
        "Speed",
        "So an inner node can't be passed off as a leaf (second-preimage attacks)",
        "To save space",
        "For readability"
      ],
      answer: 1,
      explanation: "Without it, the demo's forged dataset had the same root as the real one."
    ),
    Question.new(
      chapter: "17",
      prompt: "What does a Merkle diff NOT tell you?",
      options: [
        "Which ranges differ",
        "Which replica is correct",
        "Whether roots match",
        "Where to descend"
      ],
      answer: 1,
      explanation: "It finds where the replicas disagree; resolving it needs another rule."
    ),

    Question.new(
      chapter: "18",
      prompt: "When can a Raft leader tell the client a write succeeded?",
      options: [
        "After appending locally",
        "After a majority stores it (committed)",
        "After all nodes store it",
        "Immediately"
      ],
      answer: 1,
      explanation: "A local append can be lost if the leader crashes; a committed entry can't."
    ),
    Question.new(
      chapter: "18",
      prompt: "Why can't a node with a stale log win an election?",
      options: [
        "It has a lower ID",
        "Voters refuse candidates whose log is less up to date",
        "Its timeout is longer",
        "It can, it just won't"
      ],
      answer: 1,
      explanation: "Any electing majority overlaps the majority holding each committed entry."
    ),
    Question.new(
      chapter: "18",
      prompt: 'A Raft log is "more up to date" if...',
      options: [
        "It's longer",
        "Its last entry has a later term, or the same term and it's longer",
        "It has more commands",
        "It was written last"
      ],
      answer: 1,
      explanation: "This is the exact rule from section 5.4.1 of the Raft paper."
    ),
    Question.new(
      chapter: "18",
      prompt: "Without the vote rule, what happened in the demo's 200 chaos runs?",
      options: [
        "Nothing",
        "Many runs ended with nodes disagreeing about committed writes",
        "The cluster stopped",
        "Writes got faster"
      ],
      answer: 1,
      explanation: "With the vote rule, 0 runs violated safety; without it, safety failed repeatedly."
    ),

    Question.new(
      chapter: "19",
      prompt: 'Which replication mode tells the client "saved" only after EVERY replica has the write?',
      options: %w[Async Semi-sync Sync Leaderless],
      answer: 2,
      explanation: "Sync never loses a confirmed write, but every write waits for the slowest replica."
    ),
    Question.new(
      chapter: "19",
      prompt: "With async replication, what can a failover lose?",
      options: [
        "Nothing",
        "Writes the primary confirmed but hadn't sent yet",
        "Only reads",
        "The whole database"
      ],
      answer: 1,
      explanation: "PostgreSQL's docs warn that committed transactions may not have reached the standby."
    ),
    Question.new(
      chapter: "19",
      prompt: "A user updates their profile and the reload shows the old one. What fixes it?",
      options: [
        "A bigger cache",
        "A read-your-writes token so stale replicas can't answer",
        "More replicas",
        "Async replication"
      ],
      answer: 1,
      explanation: "The client keeps its write's LSN; a replica behind that point sends the read elsewhere."
    ),
    Question.new(
      chapter: "19",
      prompt: "Semi-sync lost confirmed writes in the demo. How?",
      options: [
        "It's a bug",
        "The one replica that acknowledged them died along with the primary",
        "Clocks were wrong",
        "The writes were too big"
      ],
      answer: 1,
      explanation: "Semi-sync means a confirmed write is on at least two machines, not that it's safe."
    ),

    Question.new(
      chapter: "20",
      prompt: "In cache-aside, what should a write do to the cached copy?",
      options: ["Update it", "Delete it", "Leave it", "Double its TTL"],
      answer: 1,
      explanation: "Two writers updating the cache out of order can leave the older value; deleting avoids it."
    ),
    Question.new(
      chapter: "20",
      prompt: "A hot key gets 200 requests/s and takes 0.2 s to recompute. With no protection, " \
              "about how many requests recompute it when it expires?",
      options: ["1", "About 40", "200", "2,000"],
      answer: 1,
      explanation: "Roughly request rate x recompute time; the demo averaged about 40."
    ),
    Question.new(
      chapter: "20",
      prompt: "What's the risk of write-back caching?",
      options: [
        "Low hit rate",
        "Writes not yet flushed are lost if the cache dies",
        "Too many database writes",
        "Stale reads"
      ],
      answer: 1,
      explanation: "Write-back batches database writes, so buffered updates are lost in a cache crash."
    ),
    Question.new(
      chapter: "20",
      prompt: "How does XFetch prevent stampedes?",
      options: [
        "A lock per key",
        "Requests refresh the entry early with a probability that rises near expiry",
        "A longer TTL",
        "Serving stale data forever"
      ],
      answer: 1,
      explanation: "One request usually refreshes it before it expires, so almost nobody waits."
    ),

    Question.new(
      chapter: "21",
      prompt: 'An edge has an expired copy tagged "v7" and the page hasn\'t changed. What does the origin send?',
      options: ["The full page again", "304 Not Modified, with no body", "404", "A redirect"],
      answer: 1,
      explanation: "If-None-Match lets the origin confirm the copy is current without resending it."
    ),
    Question.new(
      chapter: "21",
      prompt: "Why might the same product page get a 34% hit rate instead of 79%?",
      options: [
        "Slow origin",
        "Tracking parameters and query order split one page into many cache keys",
        "Too many edges",
        "Short max-age"
      ],
      answer: 1,
      explanation: "Normalize the key: drop tracking parameters and sort the rest."
    ),
    Question.new(
      chapter: "21",
      prompt: "What does stale-while-revalidate do?",
      options: [
        "Deletes stale copies",
        "Serves the stale copy immediately while refreshing in the background",
        "Blocks until the origin answers",
        "Disables caching"
      ],
      answer: 1,
      explanation: "No user waits on the refresh; the cost is briefly serving old content."
    ),
    Question.new(
      chapter: "21",
      prompt: "Which directive sets a lifetime only for shared caches like a CDN?",
      options: %w[max-age s-maxage no-store private],
      answer: 1,
      explanation: "RFC 9111: s-maxage overrides max-age for shared caches only."
    ),

    Question.new(
      chapter: "22",
      prompt: "What does an inverted index store?",
      options: [
        "Each document's words",
        "For each word, the sorted IDs of documents containing it",
        "Documents sorted by length",
        "A hash of each document"
      ],
      answer: 1,
      explanation: "Like a book's index: a query reads only the lists for its own words."
    ),
    Question.new(
      chapter: "22",
      prompt: "Why intersect postings lists starting from the shortest?",
      options: [
        "It's alphabetical",
        "The answer can never be longer than the shortest list",
        "Short lists are cached",
        "It avoids stop words"
      ],
      answer: 1,
      explanation: "In the demo, a rare model name cut the work to a tiny postings list instead of 50,000 titles."
    ),
    Question.new(
      chapter: "22",
      prompt: 'A listing repeats "shoes" ten times. What does BM25 do with the repeats?',
      options: [
        "Counts each one fully",
        "Gives diminishing credit: the 10th adds far less than the 1st",
        "Ignores the listing",
        "Doubles its score"
      ],
      answer: 1,
      explanation: "k1 controls saturation; b damps long documents. The stuffed listing ranked last."
    ),
    Question.new(
      chapter: "22",
      prompt: 'How does typeahead find every word starting with "wat" quickly?',
      options: [
        "Scan the vocabulary",
        "Binary-search a sorted vocabulary for the block of matches",
        "Hash the prefix",
        "Query every document"
      ],
      answer: 1,
      explanation: "Words sharing a prefix sit together in sorted order, so two binary searches find them."
    ),

    Question.new(
      chapter: "23",
      prompt: "A phone records a tap at 10:00:05 and uploads it at 10:09:40. In event time, " \
              "which minute does it count toward?",
      options: %w[10:09 10:00 Neither Both],
      answer: 1,
      explanation: "Event time is when it happened; processing time is when it arrived."
    ),
    Question.new(
      chapter: "23",
      prompt: "What is a watermark?",
      options: [
        "A checksum on each event",
        "The processor's claim that it has seen every event older than some time",
        "The oldest event in memory",
        "A rate limit"
      ],
      answer: 1,
      explanation: "Here: newest event time seen minus max_delay. Windows fire when it passes their end."
    ),
    Question.new(
      chapter: "23",
      prompt: "Raising max_delay from 0 to 30 s in the demo did what?",
      options: [
        "Nothing",
        "First results became more complete but published later",
        "Results became faster",
        "More events were dropped"
      ],
      answer: 1,
      explanation: "First results became much more complete, each published about 30 s later."
    ),
    Question.new(
      chapter: "23",
      prompt: "Why not keep every window's state forever to accept any late event?",
      options: [
        "It's slower to read",
        "Memory grows without bound",
        "It breaks event time",
        "Watermarks stop"
      ],
      answer: 1,
      explanation: "Allowed lateness is the explicit trade between correctness and memory."
    ),

    Question.new(
      chapter: "24",
      prompt: "How does the trace ID get from one service to the next?",
      options: [
        "A shared database",
        "In a request header such as traceparent",
        "From the clock",
        "Each service guesses it"
      ],
      answer: 1,
      explanation: "The caller injects it; the callee extracts it and records the caller's span as parent."
    ),
    Question.new(
      chapter: "24",
      prompt: "Halving the time of a span that is NOT on the critical path changes the request's latency by...",
      options: ["Half its time", "Nothing", "Doubles it", "Its full time"],
      answer: 1,
      explanation: "In the demo, halving pricing saved 0 ms; halving recommendations saved 29 ms."
    ),
    Question.new(
      chapter: "24",
      prompt: "One service stops forwarding traceparent. What do you see?",
      options: [
        "Nothing changes",
        "Its downstream spans become separate traces with no parent",
        "All traces are dropped",
        "Spans get duplicated"
      ],
      answer: 1,
      explanation: "The demo's trace split in two when cart dropped the header."
    ),
    Question.new(
      chapter: "24",
      prompt: "Why can head sampling at 10% miss most failed requests?",
      options: [
        "It drops errors on purpose",
        "It decides before anyone knows the request will fail",
        "Errors aren't traced",
        "It samples by service"
      ],
      answer: 1,
      explanation: "Head sampling misses most failures; tail sampling decides after completion and keeps all errors."
    ),

    Question.new(
      chapter: "25",
      prompt: "Every endpoint checks that the user is logged in. What can still go wrong?",
      options: [
        "Nothing",
        "Any logged-in user can read others' objects by changing the ID in the URL",
        "Passwords leak",
        "The API gets slower"
      ],
      answer: 1,
      explanation: "Login proves who; it doesn't check what. Without per-object checks one login reads everyone's files."
    ),
    Question.new(
      chapter: "25",
      prompt: "Do random, unguessable IDs fix IDOR?",
      options: [
        "Yes, completely",
        "No: they stop guessing, but a leaked ID still works without a check",
        "Only over HTTPS",
        "Only for admins"
      ],
      answer: 1,
      explanation: "Random guesses miss, but leaked IDs still work without an authorization check."
    ),
    Question.new(
      chapter: "25",
      prompt: 'What does "deny by default" mean?',
      options: [
        "Refuse every request",
        "Nothing is allowed unless a rule says so",
        "Check admins first",
        "Answer 403 for missing pages"
      ],
      answer: 1,
      explanation: "Each yes is a rule; reaching the end of allowed? means no, so a missing rule fails safe."
    ),
    Question.new(
      chapter: "25",
      prompt: "Why answer 404 rather than 403 for a document the user may not see?",
      options: [
        "404 is faster",
        "A 403 confirms the ID is real, telling a scanner which IDs exist",
        "Browsers cache 403s",
        "403 is deprecated"
      ],
      answer: 1,
      explanation: "With 403s probes reveal which IDs exist; with 404s, zero are revealed."
    ),

    Question.new(
      chapter: "26",
      prompt: "About how many writes a second is 100 million writes a month?",
      options: ["About 4", "About 40", "About 400", "About 4,000"],
      answer: 1,
      explanation: "100 M / 30 days / 100,000 s is about 30; exactly, 39. Divide by 10^5 for per day."
    ),
    Question.new(
      chapter: "26",
      prompt: "7,716 requests/s take 20 ms each. How many are in flight at once, on average?",
      options: ["About 15", "About 154", "About 386", "About 7,716"],
      answer: 1,
      explanation: "Little's Law: in flight = rate x time = 7,716 x 0.02. The simulation measured 154.3."
    ),
    Question.new(
      chapter: "26",
      prompt: "Why plan for about 70% busy at peak instead of 100%?",
      options: [
        "Servers overheat",
        "Latency rises sharply as workers near 100% busy",
        "Kubernetes requires it",
        "Little's Law fails above 70%"
      ],
      answer: 1,
      explanation: "One simulated worker took 2.0x its work time at 50% busy and ~16x at 95%."
    ),
    Question.new(
      chapter: "26",
      prompt: "Rounded to one digit (a day is 100,000 s), the estimates were off by at most:",
      options: %w[1% 22% 50% 10x],
      answer: 1,
      explanation: "22% for the rates; storage was off by 1% because the 400-day year cancelled the rounding."
    )
  ].freeze
end
