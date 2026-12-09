# frozen_string_literal: true

# Demo: one noisy client vs. a limit of 10 requests per second.
#
# SIMULATION: no real server or network. Requests are generated in memory, and time is a simulated
# clock that we move forward ourselves. The demo runs instantly and prints the same output on
# every run.

require_relative "rate_limiter"

LIMIT_PER_SECOND = 10
DURATION_SECONDS = 5.0
SLICE_SECONDS = 0.5 # width of each row in the printed timeline

# A clock we control. Both limiters read it instead of the real time.
class SimulatedClock
  attr_accessor :now

  def initialize(start = 0.0)
    @now = start.to_f
  end

  def call
    @now
  end
end

# 100 request timestamps: 30 fired at the same instant, then 70 scattered at random.
def generate_traffic
  rng = Random.new(42) # fixed seed, so the output matches the README exactly
  burst = Array.new(30, 0.0) # e.g. a client retrying 30 failed calls at once
  rest = Array.new(70) { rng.rand(0.5..DURATION_SECONDS).round(3) }
  (burst + rest).sort
end

def main
  clock = SimulatedClock.new
  bucket = TokenBucket.new(capacity: LIMIT_PER_SECOND, refill_rate: LIMIT_PER_SECOND, clock: clock)
  window = SlidingWindowCounter.new(limit: LIMIT_PER_SECOND, window_seconds: 1.0, clock: clock)
  requests = generate_traffic

  puts format("SIMULATION: 1 client, 100 requests in %<dur>g s, limit = %<lim>d requests/second",
              dur: DURATION_SECONDS, lim: LIMIT_PER_SECOND)
  puts format("[1/3] Traffic: a burst of 30 requests at t=0, then 70 spread over 0.5-%<dur>.1f s.",
              dur: DURATION_SECONDS)
  puts "[2/3] Sending every request through both limiters (same timestamps for both)..."
  puts

  slices = (DURATION_SECONDS / SLICE_SECONDS).to_i
  sent = Array.new(slices, 0)
  bucket_ok = Array.new(slices, 0)
  window_ok = Array.new(slices, 0)
  first_retry_after = nil

  requests.each do |timestamp|
    clock.now = timestamp
    row = [(timestamp / SLICE_SECONDS).to_i, slices - 1].min
    sent[row] += 1
    if bucket.allow
      bucket_ok[row] += 1
    elsif first_retry_after.nil?
      # What a real server would put in the Retry-After header of its 429 response.
      first_retry_after = bucket.retry_after
    end
    window_ok[row] += 1 if window.allow
  end

  puts format("%-12s%6s%16s%18s", "time (s)", "sent", "token bucket", "sliding window")
  puts "-" * 52
  slices.times do |row|
    start = row * SLICE_SECONDS
    label = format("%.1f-%.1f", start, start + SLICE_SECONDS)
    puts format("%-12s%6d%16d%18d", label, sent[row], bucket_ok[row], window_ok[row])
  end
  puts "-" * 52
  puts format("%-12s%6d%16d%18d", "total", sent.sum, bucket_ok.sum, window_ok.sum)
  puts

  steady = LIMIT_PER_SECOND * DURATION_SECONDS
  puts "[3/3] What the numbers mean:"
  puts format("  Ceiling over %<dur>g s: token bucket %<tb>.0f " \
              "(starts full: %<lim>d burst + %<st>.0f), sliding window ~%<st>.0f",
              dur: DURATION_SECONDS, tb: steady + LIMIT_PER_SECOND, lim: LIMIT_PER_SECOND, st: steady)
  if first_retry_after.nil?
    puts "  The token bucket rejected nothing, so no Retry-After was needed"
  else
    puts format("  First rejected request was told: Retry-After %.2f s", first_retry_after)
  end
  puts
  puts "RESULT: the burst of #{sent[0]} was cut to #{bucket_ok[0]} (bucket) and " \
       "#{window_ok[0]} (window)."
  puts "        Right after it, the bucket allowed #{bucket_ok[1]} more in 0.5-1.0 s; " \
       "the window allowed #{window_ok[1]}."
  puts "        A token bucket forgives a burst quickly; a sliding window remembers it."
end

main if __FILE__ == $PROGRAM_NAME
