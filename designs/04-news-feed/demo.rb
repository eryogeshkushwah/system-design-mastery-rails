# frozen_string_literal: true

# Demo: the same traffic through push, pull and a hybrid news feed, then check they agree.
#
# SIMULATION: 10,000 users in one process, a follow graph and traffic from seeded generators,
# and simulated time (one step is one second). Output is the same on every run.

require "set"
require_relative "feed_service"

USERS = 10_000
FOLLOWS_EACH = 30 # picks per user; repeats collapse, so most follow a few less
POSTS_PER_SECOND = 20
READS_PER_SECOND = 200 # feeds are read far more than they are written
CELEBRITY_SHARE = 0.05 # share of posts written by the 5 most followed users
WORKER_JOBS = 40 # fan-out jobs (chunks of 100 followers) the workers finish per second
CACHED = 2_000 # timelines kept in memory: the most recent readers
PULL_ABOVE = 1_000 # the hybrid pulls authors with more followers than this
SECONDS = 120

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def median(values)
  sorted = values.sort
  mid = sorted.length / 2
  return sorted[mid].to_f if sorted.length.odd?

  (sorted[mid - 1] + sorted[mid]) / 2.0
end

def format_number(value)
  value == value.to_i ? format_commas(value.to_i) : format("%g", value)
end

def cumulative_weights(size)
  cumulative = []
  total = 0.0
  (1..size).each do |rank|
    total += 1.0 / rank
    cumulative << total
  end
  [cumulative, total]
end

def weighted_choices(items, cumulative, total, count, rng)
  Array.new(count) do
    target = rng.rand * total
    idx = cumulative.bsearch_index { |w| w >= target } || (items.length - 1)
    items[idx]
  end
end

# A few users are followed by almost everyone, most by a handful: like real networks.
def follow_graph(rng)
  users = Array.new(USERS) { |n| "u#{n}" }
  cumulative, total = cumulative_weights(USERS)
  users.each_with_object({}) do |user, graph|
    picked = Set.new(weighted_choices(users, cumulative, total, FOLLOWS_EACH, rng))
    picked.delete(user)
    graph[user] = picked
  end
end

def run(follows, pull_above)
  now = [0.0]
  feed = Designs::NewsFeed::FeedService.new(
    follows,
    pull_above: pull_above,
    cached_timelines: CACHED,
    clock: -> { now[0] }
  )
  rng = Random.new(7) # the same posts and reads for every strategy
  users = follows.keys
  celebrities = users.sort_by { |u| -feed.followers[u].length }.first(5)
  readers = users.shuffle(random: rng) # how often someone reads has nothing to do with their popularity
  cumulative, total = cumulative_weights(USERS)
  reads = 0
  SECONDS.times do
    POSTS_PER_SECOND.times do
      celebrity = rng.rand < CELEBRITY_SHARE
      feed.post(celebrity ? celebrities.sample(random: rng) : users.sample(random: rng))
    end
    weighted_choices(readers, cumulative, total, READS_PER_SECOND, rng).each do |reader|
      feed.read(reader)
      reads += 1
    end
    feed.run_fanout(WORKER_JOBS)
    now[0] += 1.0
  end
  queued = feed.pending_jobs
  while feed.run_fanout(WORKER_JOBS) > 0 # traffic stops; the workers finish the backlog
    now[0] += 1.0
  end
  [feed, reads, queued]
end

def main
  puts "SIMULATION: 10,000 users in one process; seeded traffic, 1 step = 1 simulated second"
  puts

  follows = follow_graph(Random.new(42))
  probe = Designs::NewsFeed::FeedService.new(follows, pull_above: Float::INFINITY, cached_timelines: 1, clock: -> { 0.0 })
  counts = probe.followers.values.map(&:length).sort.reverse
  top = counts[0]
  chunks = (top + probe.chunk - 1) / probe.chunk
  puts "[1/3] Each user follows up to #{FOLLOWS_EACH} others, picked by popularity. Followers:"
  puts "      median user #{format_number(median(counts))}, most followed #{format_commas(top)}. One post " \
       "from them is #{chunks} fan-out jobs of #{probe.chunk} followers."
  puts "      #{SECONDS} s of traffic: #{POSTS_PER_SECOND} posts and #{READS_PER_SECOND} reads a " \
       "second; workers finish #{WORKER_JOBS} jobs a second."
  puts

  puts "[2/3] The same traffic, three ways. Lag: seconds until every follower has the post."
  puts format("      %-24s%9s%12s%12s%12s%11s", "strategy", "timeline", "lists read", "jobs left", "median lag", "worst lag")
  puts format("      %-24s%9s%12s%12s", "", "writes", "per read", "at the end")
  strategies = [
    ["push to everyone", Float::INFINITY],
    ["pull everything", -1],
    ["hybrid: pull > #{format_commas(PULL_ABOVE)}", PULL_ABOVE]
  ]
  feeds = []
  strategies.each do |name, pull_above|
    feed, reads, queued = run(follows, pull_above)
    feeds << feed
    lags = feed.lags.empty? ? [0.0] : feed.lags.values # pulled posts are seen on the next read
    puts format("      %-24s%9s%12.1f%12s%10.0f s%9.0f s",
                name,
                format_commas(feed.timeline_writes),
                feed.lists_read.to_f / reads,
                format_commas(queued),
                median(lags),
                lags.max)
  end
  push, pull, hybrid = feeds
  # Taken now: the agreement check below reads every timeline, which moves these counters.
  worst_push = push.lags.values.max
  worst_hybrid = hybrid.lags.values.max
  write_share = hybrid.timeline_writes.to_f / push.timeline_writes
  read_share = hybrid.lists_read.to_f / pull.lists_read
  skipped = push.skipped
  missed = 1.0 - push.cache_hit_rate
  puts

  same = follows.each_key.count do |user|
    feeds.map { |feed| feed.read(user).map(&:id) }.uniq.length == 1
  end
  puts "[3/3] Once the queues drain, all three show the same timeline to #{format_commas(same)} of " \
       "#{format_commas(USERS)} users."
  puts "      Only #{format_commas(CACHED)} timelines stay in memory (chapter 02's LRU). Push skipped " \
       "#{format_commas(skipped)} deliveries"
  puts format("      to users who hadn't read lately, and rebuilt the timeline on the %.0f%% of reads that missed.",
              missed * 100)
  puts
  puts format("RESULT: the worst lag was %.0f s pushing to everyone, %.0f s with the hybrid, which made",
              worst_push, worst_hybrid)
  puts format("        %.0f%% of push's timeline writes and %.0f%% of pull's list reads.",
              write_share * 100, read_share * 100)
  puts "        All three showed the same timeline to #{format_commas(same)} of #{format_commas(USERS)} users."
end

main if __FILE__ == $PROGRAM_NAME
