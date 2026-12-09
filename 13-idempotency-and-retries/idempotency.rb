# frozen_string_literal: true

# Safe retries: exponential backoff with jitter, and idempotency keys on the server.
#
# Networks lose messages. When a request times out, the client can't know whether the server
# never got it or did the work and the *reply* got lost. Retrying is the only way forward, but
# retrying a payment can charge a card twice. Two tools make retries safe:
#
#   - an *idempotency key*: a unique ID the client attaches to one logical operation. The
#     server remembers each key's result; a retry with the same key gets the stored result
#     instead of doing the work again.
#   - *backoff with jitter*: wait longer after each failed attempt, by a random amount, so a
#     crowd of clients doesn't retry in lockstep and knock the server over again.
#
# Reading order:
#   1. Idempotency.backoff_delays   - how long to wait before each retry.
#   2. Idempotency::IdempotencyStore - run an operation at most once per key; replay after that.
#
# Terms used below:
#   idempotent - doing it twice has the same effect as doing it once.

module Idempotency
  DEFAULT_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

  module_function

  # Seconds to wait before retries 1..attempts: base * 2^n capped, optionally randomized.
  #
  # With jitter, each wait is a random point between 0 and that ceiling ("full jitter"), so
  # clients that failed at the same moment come back at different moments.
  def backoff_delays(attempts, base, cap, jitter, rng)
    if attempts < 0 || base <= 0 || cap < base
      raise ArgumentError, "need attempts >= 0, base > 0 and cap >= base"
    end

    delays = []
    # Grow the ceiling incrementally and stop at cap; computing `base * 2**attempt`
    # overflows float conversion once `2**attempt` exceeds float range (> 1,023).
    ceiling = base.to_f
    attempts.times do
      delays << (jitter ? rng.rand * ceiling : ceiling)
      ceiling = [cap.to_f, ceiling * 2].min
    end
    delays
  end

  # The key is being processed right now, or was used with different parameters.
  class IdempotencyConflict < RuntimeError; end

  Entry = Struct.new(:params, :response, :created_at, :done)
  private_constant :Entry

  # Stores idempotency keys and replays results for duplicate requests within a TTL.
  class IdempotencyStore
    attr_reader :ttl_seconds, :replays

    def initialize(ttl_seconds:, clock: DEFAULT_CLOCK)
      raise ArgumentError, "ttl_seconds must be > 0, got #{ttl_seconds}" if ttl_seconds <= 0

      @ttl_seconds = ttl_seconds
      @clock = clock
      @entries = {}
      @replays = 0 # how many requests were answered from memory instead of re-run
    end

    # Run `operation` once for `key`; later calls with the same key get the same result.
    def handle(key, params, operation = nil, &block)
      op = block || operation
      raise ArgumentError, "an operation block or callable is required" if op.nil?
      raise ArgumentError, "an idempotency key is required" if key.nil? || key.empty?

      expire_old
      entry = @entries[key]
      unless entry.nil?
        if entry.params != params
          # Same key, different request: a client bug. Guessing which one they meant
          # could charge the wrong amount, so refuse.
          raise IdempotencyConflict, "key #{key.inspect} was used with different parameters"
        end
        unless entry.done
          raise IdempotencyConflict, "key #{key.inspect} is still being processed"
        end

        @replays += 1
        return entry.response
      end

      # Claim the key BEFORE doing the work, so a concurrent duplicate sees "in progress"
      # instead of starting a second charge.
      @entries[key] = Entry.new(params, nil, @clock.call, false)
      begin
        response = op.call
      rescue Exception # rubocop:disable Lint/RescueException -- even Interrupt: else key stays "in progress" forever
        @entries.delete(key) # nothing happened, so a retry may run it for real
        raise
      end
      @entries[key] = Entry.new(params, response, @entries[key].created_at, true)
      response
    end

    def length
      @entries.length
    end
    alias size length

    private

    def expire_old
      # Keys can't be kept forever. After the TTL, a retry with an old key runs again, so the
      # TTL must be longer than any client could still be retrying.
      cutoff = @clock.call - @ttl_seconds
      @entries.delete_if { |_key, entry| entry.done && entry.created_at <= cutoff }
    end
  end
end
