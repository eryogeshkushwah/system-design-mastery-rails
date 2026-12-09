# frozen_string_literal: true

# Two rate-limiting algorithms: a token bucket and a sliding window counter.
#
# A *rate limiter* decides, for each incoming request, "allow it or reject it?" so that one
# client cannot send more than a fixed number of requests per unit of time.
#
# Reading order:
#   1. TokenBucket          - allows short bursts, then a steady rate.
#   2. SlidingWindowCounter - a cheap, close approximation of "at most N in any rolling window".
#
# Terms used below:
#   clock   - a callable returning the current time in seconds. Injected so tests and the demo
#             can use simulated time instead of real time (fast and deterministic).
#   burst   - many requests arriving at almost the same moment.
#   window  - a fixed-length span of time, e.g. one second, over which requests are counted.

DEFAULT_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

# A bucket holds up to `capacity` tokens. Each request spends one token.
#
# Tokens drip back in at `refill_rate` per second. An empty bucket means "reject".
# `capacity` is the largest burst you accept; `refill_rate` is the long-run average rate.
class TokenBucket
  attr_reader :capacity, :refill_rate

  def initialize(capacity:, refill_rate:, clock: DEFAULT_CLOCK)
    raise ArgumentError, "capacity must be >= 1, got #{capacity}" if capacity < 1
    raise ArgumentError, "refill_rate must be > 0, got #{refill_rate}" if refill_rate <= 0

    @capacity = capacity
    @refill_rate = refill_rate
    @clock = clock
    # Start full: a new client hasn't used anything yet, so it may burst right away.
    @tokens = capacity.to_f
    @last_refill = clock.call
  end

  # Spend one token if one is available. Returns true if the request is allowed.
  def allow
    refill!
    if @tokens >= 1
      @tokens -= 1
      return true
    end
    false
  end

  # Seconds until the next token arrives (0.0 if one is available now).
  #
  # A server sends this to a rejected client in a `Retry-After` header, so the client
  # waits the right amount instead of retrying in a tight loop.
  def retry_after
    refill!
    missing = 1.0 - @tokens
    [0.0, missing / @refill_rate].max
  end

  private

  def refill!
    # Refill lazily, only when someone asks, instead of with a background timer thread.
    # Elapsed time x rate gives exactly the tokens a timer would have added. No thread needed.
    now = @clock.call
    elapsed = now - @last_refill
    # .min: an idle client must not save up more than `capacity`, or it could burst forever.
    @tokens = [@capacity.to_f, @tokens + elapsed * @refill_rate].min
    @last_refill = now
  end
end

# Allows at most about `limit` requests in any rolling window of `window_seconds`.
#
# Storing every request timestamp would be exact but costs memory per request. Instead we keep
# just two counters, one for the current fixed window and one for the previous one, and *estimate*
# how many of the previous window's requests still fall inside the rolling window.
class SlidingWindowCounter
  attr_reader :limit, :window_seconds

  def initialize(limit:, window_seconds:, clock: DEFAULT_CLOCK)
    raise ArgumentError, "limit must be >= 1, got #{limit}" if limit < 1
    raise ArgumentError, "window_seconds must be > 0, got #{window_seconds}" if window_seconds <= 0

    @limit = limit
    @window_seconds = window_seconds.to_f
    @clock = clock
    @window_index = index_of(clock.call)
    @current_count = 0
    @previous_count = 0
  end

  # Estimated requests in the rolling window that ends now.
  def estimated_count
    now = @clock.call
    advance!(now)
    # How far we are into the current window, from 0.0 to just under 1.0.
    progress = (now / @window_seconds) - @window_index
    # The rolling window still overlaps (1 - progress) of the previous window. We assume the
    # previous window's requests were spread evenly, so that share of them still counts.
    # This assumption is the "approximation" in this algorithm.
    @previous_count * (1.0 - progress) + @current_count
  end

  # Count the request if it keeps the estimate within `limit`. true means allowed.
  def allow
    return false if estimated_count + 1 > @limit

    @current_count += 1
    true
  end

  private

  def index_of(now)
    # Number the fixed windows 0, 1, 2, ... ([0,1s) is window 0, [1s,2s) is window 1, ...).
    # Whole-number indexes compare exactly; comparing float start times could fail on rounding.
    (now / @window_seconds).floor
  end

  def advance!(now)
    index = index_of(now)
    return if index == @window_index

    # Moved exactly one window ahead: the current count becomes the previous one.
    # Moved further: the client was silent for a whole window, so "previous" is 0.
    @previous_count = index == @window_index + 1 ? @current_count : 0
    @current_count = 0
    @window_index = index
  end
end
