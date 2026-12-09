# frozen_string_literal: true

# Demo: an LRU cache in front of a slow store.
#
# SIMULATION: the "database" is a method that builds a value in memory. Nothing is slow for real;
# we just count how often it would have been called. Output is the same on every run.

require_relative "lru_cache"

TRACE = "A B C D E A F B G C A H".split
KEYS = 1000
REQUESTS = 10_000
CAPACITIES = [10, 50, 100, 200].freeze

def load_from_database(key)
  "row-#{key}" # stands in for a slow query
end

# Cache-aside: try the cache; on a miss, load from the database and store the result.
def read(cache, key)
  value = cache.get(key)
  return ["hit", nil] unless value.nil?

  evicted = cache.put(key, load_from_database(key))
  ["miss", evicted]
end

# Real traffic is lopsided: a few keys are very popular, most are rarely asked for.
#
# Key number n is requested with weight 1/n (a "Zipf" distribution), a common model for
# web pages, products and videos.
def skewed_requests
  rng = Random.new(42) # fixed seed, so the output matches the README exactly
  keys = (1..KEYS).map { |n| "k#{n}" }
  cumulative = []
  total = 0.0
  (1..KEYS).each do |n|
    total += 1.0 / n
    cumulative << total
  end

  Array.new(REQUESTS) do
    target = rng.rand * total
    idx = cumulative.bsearch_index { |c| c >= target } || (KEYS - 1)
    keys[idx]
  end
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def main
  puts "SIMULATION: an LRU cache in front of a pretend database"
  puts
  puts "[1/2] Cache of size 5, reading: #{TRACE.join(' ')}"
  puts format("      %-6s%-8s%-28s%s", "read", "result", "cache, most recent first", "evicted")
  cache = LRUCache.new(capacity: 5)
  TRACE.each do |key|
    result, evicted = read(cache, key)
    order = cache.keys.join(" ")
    gone = evicted ? evicted[0] : ""
    puts format("      %-6s%-8s%-28s%s", key, result, order, gone).rstrip
  end
  puts format("      hits %d, misses %d, hit rate %.0f%%", cache.hits, cache.misses, cache.hit_rate * 100)
  puts

  requests = skewed_requests
  puts "[2/2] #{format_commas(REQUESTS)} requests over #{format_commas(KEYS)} keys, " \
       "popular keys asked for far more often"
  puts format("      %-12s%10s%10s%16s", "cache size", "% of keys", "hit rate", "database reads")
  rates = {}
  CAPACITIES.each do |capacity|
    sized = LRUCache.new(capacity: capacity)
    requests.each { |key| read(sized, key) }
    rates[capacity] = sized.hit_rate
    puts format("      %-12d%9.1f%%%9.1f%%%16s",
                capacity,
                (capacity.to_f / KEYS) * 100,
                sized.hit_rate * 100,
                format_commas(sized.misses))
  end
  puts
  puts format("RESULT: caching just %.1f%% of the keys answered %.0f%% of requests from memory;",
              (CAPACITIES[0].to_f / KEYS) * 100, rates[CAPACITIES[0]] * 100)
  puts format("        %.1f%% of the keys answered %.0f%%. Skewed traffic is why small caches work.",
              (CAPACITIES[-1].to_f / KEYS) * 100, rates[CAPACITIES[-1]] * 100)
end

main if __FILE__ == $PROGRAM_NAME
