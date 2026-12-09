# frozen_string_literal: true

# Run the whole URL shortener: real traffic, a new cache server, and a scraper.

require_relative "url_service"

LINKS = 10_000
USERS = 1_000
CLICKS = 100_000
VISITORS = 5_000
SERVERS = 4
CAPACITY_EACH = 1_000 # 4,000 cached links in all: 40% of them
BURST = 20
RATE = 5.0 # each client: a burst of 20 requests, then 5 per second
WINDOW = 2_000 # redirects measured before and after the new server joins
GUESSES = 10_000

# Time only moves when the demo says so, so every run prints the same numbers.
class SimulatedClock
  attr_accessor :now

  def initialize
    @now = 0.0
  end

  def call
    @now
  end
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def build(routing, clock)
  servers = (1..SERVERS).map { |n| "cache-#{n}" }
  cache = Designs::URLShortenerDesign::CacheCluster.new(servers, CAPACITY_EACH, routing: routing)
  service = Designs::URLShortenerDesign::URLService.new(
    cache,
    RandomCodes.new(7, Random.new(42)),
    burst: BURST,
    rate_per_second: RATE,
    clock: clock
  )
  codes = Array.new(LINKS) do |n|
    clock.now += 0.01 # 10,000 links over 100 simulated seconds
    service.shorten("user-#{n % USERS}", "https://example.com/post/#{n}")
  end
  [service, codes]
end

# Send redirects 1 ms apart; return how many reached the database.
def click(service, clock, clicks)
  before = service.database_reads
  clicks.each do |visitor, code|
    clock.now += 0.001
    service.redirect(visitor, code)
  end
  service.database_reads - before
end

def weighted_targets(codes, count, rng)
  cumulative = []
  total = 0.0
  (1..codes.length).each do |rank|
    total += 1.0 / rank
    cumulative << total
  end
  Array.new(count) do
    target = rng.rand * total
    idx = cumulative.bsearch_index { |w| w >= target } || (codes.length - 1)
    codes[idx]
  end
end

def main
  puts "SIMULATION: an in-memory URL shortener built from chapters 01, 02, 03 and 05"
  puts

  rng = Random.new(7)
  clocks = { "ring" => SimulatedClock.new, "modulo" => SimulatedClock.new }
  built = clocks.transform_values { |clock| nil }
  clocks.each_key { |routing| built[routing] = build(routing, clocks[routing]) }
  service, codes = built["ring"]
  puts "[1/4] #{format_commas(USERS)} users shortened #{format_commas(service.length)} links " \
       "(random 7-character codes)"
  puts "      first codes: #{codes.first(4).join(' ')}; collisions retried: #{service.codes.collisions}"
  puts

  # Popularity is skewed, like real links: the link ranked r gets clicks in proportion to 1/r.
  targets = weighted_targets(codes, CLICKS + 2 * WINDOW, rng)
  clicks = targets.map { |code| ["visitor-#{rng.rand(VISITORS)}", code] }
  steady = clicks[0, CLICKS]
  after = clicks[CLICKS..]

  built.each do |routing, (svc, _)|
    click(svc, clocks[routing], steady[0...-WINDOW])
  end
  before = built.each_with_object({}) do |(routing, (svc, _)), counts|
    counts[routing] = click(svc, clocks[routing], steady[-WINDOW..])
  end
  loads = service.cache.lookups_per_server
  steady_reads = service.database_reads
  puts "[2/4] #{format_commas(CLICKS)} redirects from #{format_commas(VISITORS)} visitors; " \
       "#{SERVERS} cache servers x #{format_commas(CAPACITY_EACH)} links"
  puts format("      reached the database: %<reads>s (%<pct>.1f%%); rate limited: %<rej>d",
              reads: format_commas(steady_reads), pct: steady_reads.to_f / CLICKS * 100, rej: service.rejected)
  puts "      lookups per cache server: #{loads.values.map { |n| format_commas(n) }.join(', ')}"
  puts

  new_server = SERVERS + 1
  suffix = case new_server
           when 2 then "nd"
           when 3 then "rd"
           else "th"
           end
  puts "[3/4] A #{new_server}#{suffix} cache server joins. Database reads in the #{format_commas(WINDOW)} redirects"
  puts "      just before it and just after it:"
  puts "      router       codes that moved    before    after"
  growth = {}
  built.each do |routing, (svc, _)|
    old = codes.each_with_object({}) { |code, map| map[code] = svc.cache.server_for(code) }
    svc.cache.add_server("cache-#{new_server}")
    moved = codes.count { |code| old[code] != svc.cache.server_for(code) }.to_f / codes.length
    reads = click(svc, clocks[routing], after[0, WINDOW])
    growth[routing] = reads.to_f / before[routing] - 1.0
    label = routing == "ring" ? "hash ring" : "hash % N"
    puts format("      %-12s %15.0f%% %9s %9s",
                label, moved * 100, format_commas(before[routing]), format_commas(reads))
  end
  puts

  guesses = Array.new(GUESSES) do
    Array.new(7) { URLShortener::ALPHABET[rng.rand(URLShortener::BASE)] }.join
  end
  allowed = 0
  found = 0
  reads_before = service.database_reads
  clock = clocks["ring"]
  guesses.each do |guess|
    clock.now += 0.001 # 1,000 guesses a second
    begin
      service.redirect("scraper", guess)
      found += 1
      allowed += 1
    rescue Designs::URLShortenerDesign::RateLimited
      next
    rescue KeyError
      allowed += 1
    end
  end
  puts "[4/4] A scraper guesses #{format_commas(GUESSES)} codes in #{format('%.0f', GUESSES / 1000.0)} seconds"
  puts "      allowed: #{allowed}; refused with 429: #{format_commas(GUESSES - allowed)}; " \
       "links found: #{found}; database reads caused: #{service.database_reads - reads_before}"
  puts
  puts format("RESULT: the cache cluster kept %.0f%% of redirects away from the database.",
              (1.0 - steady_reads.to_f / CLICKS) * 100)
  puts format("        A new cache server raised database reads by %.0f%% with a hash ring, %.0f%% with hash %% N.",
              growth["ring"] * 100, growth["modulo"] * 100)
  puts "        The scraper's #{format_commas(GUESSES)} guesses found #{found} links; the rate limiter let " \
       "only #{allowed} reach the database."
end

main if __FILE__ == $PROGRAM_NAME
