# frozen_string_literal: true

# A circuit breaker: stop calling a dependency that is failing, then test it carefully.
#
# When a service you depend on is down, every call to it waits for a timeout and then fails.
# Your threads, connections and users all wait too, and the retries pile even more load on the
# struggling service. A *circuit breaker* notices the failures and, for a while, fails calls
# instantly without trying, the way an electrical breaker cuts the current.
#
# Reading order:
#   1. State, CircuitOpenError, Permit - the vocabulary.
#   2. CircuitBreaker#acquire          - may this call go ahead?
#   3. CircuitBreaker#release          - how did it go? (this is where state changes)
#   4. CircuitBreaker#call             - the two above, wrapped around a block.
#
# Terms used below:
#   CLOSED       - normal: calls go through, results are counted.
#   OPEN         - tripped: calls fail immediately, nothing is sent.
#   HALF_OPEN    - after a pause, let a few trial calls through to see if it has recovered.
#   failure rate - failures / calls over the last `window_size` calls.

class CircuitBreaker
  DEFAULT_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

  module State
    CLOSED = "closed"
    OPEN = "open"
    HALF_OPEN = "half-open"
  end

  # Raised instead of calling the dependency while the breaker is open.
  class CircuitOpenError < RuntimeError; end

  # Which "era" of the breaker allowed a call.
  Permit = Data.define(:generation)

  attr_reader :minimum_calls, :failure_rate_threshold, :open_seconds, :half_open_trials, :transitions

  def initialize(window_size: 10, minimum_calls: 5, failure_rate_threshold: 0.5,
                 open_seconds: 5.0, half_open_trials: 2, clock: DEFAULT_CLOCK)
    unless minimum_calls.between?(1, window_size)
      raise ArgumentError, "need 1 <= minimum_calls <= window_size"
    end
    unless failure_rate_threshold > 0 && failure_rate_threshold <= 1
      raise ArgumentError, "failure_rate_threshold must be in (0, 1]"
    end
    if open_seconds <= 0 || half_open_trials < 1
      raise ArgumentError, "open_seconds must be > 0 and half_open_trials >= 1"
    end

    @window_size = window_size
    @minimum_calls = minimum_calls
    @failure_rate_threshold = failure_rate_threshold
    @open_seconds = open_seconds.to_f
    @half_open_trials = half_open_trials
    @clock = clock
    @results = [] # sliding window of booleans: true = failure
    @state = State::CLOSED
    @opened_at = 0.0
    @generation = 0
    @trials_left = 0
    @trial_successes = 0
    @transitions = [] # [at, old_state, new_state, reason] for logs and the demo
  end

  def state
    # OPEN turns into HALF_OPEN lazily, when someone looks, instead of on a timer.
    if @state == State::OPEN && (@clock.call - @opened_at) >= @open_seconds
      move_to(State::HALF_OPEN, format("%g s passed", @open_seconds))
    end
    @state
  end

  # Ask to make a call. Raises CircuitOpenError if the call must not be made.
  def acquire
    current = state
    raise CircuitOpenError, "circuit is open: failing fast" if current == State::OPEN

    if current == State::HALF_OPEN
      if @trials_left.zero?
        # Only a few trial calls at once, or a recovering service gets flattened.
        raise CircuitOpenError, "circuit is half-open: trial calls already in flight"
      end

      @trials_left -= 1
    end
    Permit.new(generation: @generation)
  end

  # Report how a permitted call went.
  def release(permit, failed:)
    return if permit.generation != @generation # a slow call from before the last state change: ignore it

    if @state == State::HALF_OPEN
      if failed
        move_to(State::OPEN, "trial call failed")
        return
      end

      @trial_successes += 1
      if @trial_successes == @half_open_trials
        move_to(State::CLOSED, "#{@half_open_trials} trial calls succeeded")
      end
      return
    end

    @results.shift if @results.length >= @window_size
    @results << failed
    failures = @results.count(true)
    if @results.length >= @minimum_calls && failures.to_f / @results.length >= @failure_rate_threshold
      move_to(State::OPEN, "#{failures} of last #{@results.length} calls failed")
    end
  end

  # Run the block through the breaker. Any exception counts as a failure.
  def call
    permit = acquire
    begin
      result = yield
    rescue Exception # rubocop:disable Lint/RescueException
      release(permit, failed: true)
      raise # the caller still sees the real error
    end
    release(permit, failed: false)
    result
  end

  private

  def move_to(new_state, reason)
    @transitions << [@clock.call, @state, new_state, reason]
    @state = new_state
    # A new generation makes results from calls started in the old state irrelevant.
    @generation += 1
    case new_state
    when State::OPEN
      @opened_at = @clock.call
    when State::HALF_OPEN
      @trials_left = @half_open_trials
      @trial_successes = 0
    else
      @results.clear # back to CLOSED: start counting from scratch
    end
  end
end
