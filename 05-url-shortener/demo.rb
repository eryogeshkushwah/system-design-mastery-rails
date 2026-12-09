# frozen_string_literal: true

# Demo: shorten 1,000 URLs, attack the codes, then serve 20,000 clicks through a cache.
#
# SIMULATION: the "database" is a Hash and the "attacker" is a loop. Output is the same on every
# run.

require_relative "url_shortener"

LINKS = 1000
GUESSES = 10_000
CLICKS = 20_000
CODE_LENGTH = 7

def fill(shortener)
  Array.new(LINKS) { |n| shortener.shorten("https://example.com/article/#{n}") }
end

# How many guessed codes lead to someone's real link.
def attack(shortener, guesses)
  hits = 0
  guesses.each do |code|
    shortener.resolve(code)
    hits += 1
  rescue KeyError
    # a miss is the expected outcome for a guess
  end
  hits
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def weighted_clicks(codes, count)
  rng = Random.new(7)
  cumulative = []
  total = 0.0
  (1..codes.length).each do |rank|
    total += 1.0 / rank # a few links go viral
    cumulative << total
  end
  Array.new(count) do
    target = rng.rand * total
    idx = cumulative.bsearch_index { |c| c >= target } || (codes.length - 1)
    codes[idx]
  end
end

def main
  puts "SIMULATION: an in-memory URL shortener, a pretend attacker, and simulated clicks"
  puts

  puts "[1/3] Base62: 62 symbols per character, so codes stay short"
  [61, 62, 1_000_000, URLShortener::BASE**CODE_LENGTH - 1].each do |number|
    code = URLShortener.encode_base62(number)
    raise "round-trip mismatch" unless URLShortener.decode_base62(code) == number

    puts format("      %17s -> %s", format_commas(number), code)
  end
  puts "      #{CODE_LENGTH} characters give #{format_commas(URLShortener::BASE**CODE_LENGTH)} possible codes"
  puts

  sequential = URLShortener.new(SequentialCodes.new)
  seq_codes = fill(sequential)
  rng = Random.new(42)
  randomized = URLShortener.new(RandomCodes.new(CODE_LENGTH, rng))
  rand_codes = fill(randomized)
  puts "[2/3] #{format_commas(LINKS)} links shortened. An attacker who has seen ONE code tries " \
       "#{format_commas(GUESSES)} others:"
  puts "      sequential codes look like: #{seq_codes.first(5).join(' ')} ... #{seq_codes.last}"
  puts "      random codes look like:     #{rand_codes.first(3).join(' ')}"

  first_num = URLShortener.decode_base62(seq_codes[0])
  neighbours = (1..GUESSES).map { |n| URLShortener.encode_base62(first_num + n) }
  random_guesses = Array.new(GUESSES) do
    Array.new(CODE_LENGTH) { URLShortener::ALPHABET[rng.rand(URLShortener::BASE)] }.join
  end
  seq_hits = attack(sequential, neighbours)
  rand_hits = attack(randomized, random_guesses)
  puts format("      %-14s%-36s%12s", "codes", "strategy", "links found")
  puts format("      %-14s%-36s%12s", "sequential", "count upward from the known code", format_commas(seq_hits))
  guess_label = "guess random #{CODE_LENGTH}-character codes"
  puts format("      %-14s%-36s%12s", "random", guess_label, format_commas(rand_hits))
  puts

  clicks_shortener = URLShortener.new(SequentialCodes.new, cache_capacity: 50)
  codes = fill(clicks_shortener)
  weighted_clicks(codes, CLICKS).each { |code| clicks_shortener.resolve(code) }
  reads = clicks_shortener.store_reads
  puts "[3/3] #{format_commas(CLICKS)} clicks, popular links clicked far more, LRU cache of 50 in front"
  puts format("      cache hit rate %.1f%%; database reads %s instead of %s",
              clicks_shortener.cache_hit_rate * 100,
              format_commas(reads),
              format_commas(CLICKS))
  puts
  puts "RESULT: counting upward from one known code found #{format_commas(seq_hits)} of the " \
       "#{format_commas(LINKS - 1)} other links;"
  puts "        #{format_commas(GUESSES)} random guesses at random codes found #{rand_hits}."
  puts format("        A 50-entry cache kept %.0f%% of clicks away from the database.",
              (1.0 - reads.to_f / CLICKS) * 100)
end

main if __FILE__ == $PROGRAM_NAME
