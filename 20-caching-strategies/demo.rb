# frozen_string_literal: true

# Demo: three caching strategies on one workload, a write-back crash, and a stampede.
#
# SIMULATION: the "database" is a hash that counts reads and writes, requests come from a seeded
# generator, and time is computed rather than waited for. Output is the same on every run.

require_relative "caching"

KEYS = 500
OPS = 10_000
WRITE_SHARE = 0.3
FLUSH_EVERY = 100
RATE = 200
RECOMPUTE = 0.2
TRIALS = 200

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def weighted_choices(rng, items, weights, count)
  cumulative = []
  total = 0.0
  weights.each do |w|
    total += w
    cumulative << total
  end
  Array.new(count) do
    target = rng.rand * total
    idx = cumulative.bsearch_index { |c| c > target } || (cumulative.length - 1)
    items[idx]
  end
end

def expovariate(rng, rate)
  draw = rng.rand
  draw = 1.0 if draw.zero?
  -Math.log(draw) / rate
end

# [operation, key, n]. Popularity is skewed: key k is chosen with weight 1/k.
def workload
  rng = Random.new(3)
  keys = (1..KEYS).map { |k| "item:#{k}" }
  weights = (1..KEYS).map { |k| 1.0 / k }
  chosen = weighted_choices(rng, keys, weights, OPS)
  chosen.each_with_index.map do |key, n|
    [rng.rand < WRITE_SHARE ? "set" : "get", key, n]
  end
end

def run_strategy(strategy_class, crash_at: nil)
  db = CachingStrategies::Database.new
  db.data = (1..KEYS).each_with_object({}) { |k, h| h["item:#{k}"] = "v0" }
  cache = strategy_class.new(db)
  lost = 0
  workload.each do |op, key, n|
    if !crash_at.nil? && n == crash_at
      lost = cache.crash
      break
    end
    op == "set" ? cache.set(key, "v#{n}") : cache.get(key)
    if cache.is_a?(CachingStrategies::WriteBack) && (n % FLUSH_EVERY) == (FLUSH_EVERY - 1)
      cache.flush
    end
  end
  cache.flush if cache.is_a?(CachingStrategies::WriteBack) && crash_at.nil?
  [cache, lost]
end

def main
  puts "SIMULATION: a counting in-memory database; #{format_commas(OPS)} requests over #{KEYS} keys, " \
       "#{format('%.0f%%', WRITE_SHARE * 100)} writes"
  puts

  puts "[1/3] Same workload, three strategies"
  puts format("      %-15s%15s%10s%11s", "strategy", "cache hit rate", "db reads", "db writes")
  results = {}
  [
    ["cache-aside", CachingStrategies::CacheAside],
    ["write-through", CachingStrategies::WriteThrough],
    ["write-back", CachingStrategies::WriteBack]
  ].each do |name, cls|
    cache, = run_strategy(cls)
    results[name] = cache.db
    puts format("      %-15s%14.1f%%%10s%11s",
                name,
                cache.hit_rate * 100,
                format_commas(cache.db.reads),
                format_commas(cache.db.writes))
  end
  puts

  _, lost = run_strategy(CachingStrategies::WriteBack, crash_at: OPS - 50)
  saved = 1.0 - (results["write-back"].writes.to_f / results["write-through"].writes)
  puts "[2/3] Write-back flushes every #{format_commas(FLUSH_EVERY)} requests. It cut database writes by " \
       "#{format('%.0f%%', saved * 100)},"
  puts "      but when the cache node crashed 50 requests before the end, #{lost} " \
       "updates were lost for good."
  puts

  totals = {
    "naive" => [0, 0, 0.0],
    "single-flight" => [0, 0, 0.0],
    "xfetch" => [0, 0, 0.0]
  }
  TRIALS.times do |trial|
    rng = Random.new(trial)
    arrivals = []
    now = 0.0
    while now < 20
      now += expovariate(rng, RATE)
      arrivals << now
    end
    totals.each_key do |mode|
      result = CachingStrategies.simulate_hot_key(arrivals, 10.0, RECOMPUTE, mode, Random.new(trial + 1))
      totals[mode][0] += result.db_loads
      totals[mode][1] += result.waited
      totals[mode][2] += result.early_by
    end
  end
  puts "[3/3] A hot key (#{RATE} requests/s) expires; recomputing it takes #{RECOMPUTE} s. " \
       "Average of #{TRIALS} runs:"
  puts format("      %-15s%9s%22s%20s", "defence", "db loads", "requests that waited", "refreshed early by")
  totals.each do |mode, (loads, waited, early)|
    puts format("      %-15s%9.1f%22.1f%18.2f s",
                mode,
                loads.to_f / TRIALS,
                waited.to_f / TRIALS,
                early / TRIALS)
  end
  puts

  naive = totals["naive"]
  flight = totals["single-flight"]
  xfetch = totals["xfetch"]
  puts format("RESULT: write-back saved %.0f%% of database writes and lost %d on a crash.",
              saved * 100, lost)
  puts format("        When the hot key expired, naive caching sent %.0f reloads to the database;",
              naive[0].to_f / TRIALS)
  puts format("        single-flight sent %.0f but made %.0f requests wait; XFetch refreshed",
              flight[0].to_f / TRIALS, flight[1].to_f / TRIALS)
  puts format("        %.2f s early and only %.0f request waited.",
              xfetch[2] / TRIALS, xfetch[1].to_f / TRIALS)
end

main if __FILE__ == $PROGRAM_NAME
