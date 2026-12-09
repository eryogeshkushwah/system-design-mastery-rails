# frozen_string_literal: true

# A lease-based lock service, and a storage service that checks fencing tokens.
#
# When several machines must not do the same thing at once (charge the same invoice, run the
# same nightly job, write the same file), they ask a shared *lock service* for permission. Since
# a machine holding a lock can crash, locks are *leases*: they expire on their own after a while.
#
# Expiry fixes crashes but creates a worse problem: a client that is merely *paused* (a long
# garbage-collection pause, a stalled VM) can wake up still believing it holds a lease that has
# expired and been given to someone else. *Fencing tokens* close that gap.
#
# Reading order:
#   1. DistributedLock::Lease         - what a client holds: owner, expiry, and a fencing token.
#   2. DistributedLock::LockService   - acquire, renew, release (and the naive release you must not use).
#   3. DistributedLock::FencedStorage - the resource being protected; it rejects writes with old tokens.
#
# Terms used below:
#   TTL           - time to live: how long a lease lasts unless renewed.
#   fencing token - a number that goes up by one on every successful acquire. Whoever holds the
#                   newest lease has the highest token.

module DistributedLock
  DEFAULT_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

  Lease = Data.define(:name, :owner, :token, :expires_at)

  # One lock server, simulated in memory. Real ones replicate this state (see chapter 10).
  class LockService
    def initialize(clock: DEFAULT_CLOCK)
      @clock = clock
      @leases = {}
      @last_token = 0 # never reset and never reused, even after a lease expires
    end

    # A new lease, or nil if someone else holds an unexpired one.
    def acquire(name, owner, ttl)
      raise ArgumentError, "ttl must be > 0, got #{ttl}" if ttl <= 0
      return nil unless current_lease(name).nil?

      @last_token += 1
      lease = Lease.new(name: name, owner: owner, token: @last_token, expires_at: @clock.call + ttl)
      @leases[name] = lease
      lease
    end

    # Renew with a positive TTL. nil if the lease already expired or changed hands.
    def renew(lease, ttl)
      raise ArgumentError, "ttl must be > 0, got #{ttl}" if ttl <= 0

      current = current_lease(lease.name)
      return nil if current.nil? || current.token != lease.token

      renewed = Lease.new(
        name: lease.name,
        owner: lease.owner,
        token: lease.token,
        expires_at: @clock.call + ttl
      )
      @leases[lease.name] = renewed
      renewed
    end

    # Release only if this exact lease is still the current one (compare, then delete).
    def release(lease)
      current = current_lease(lease.name)
      return false if current.nil? || current.token != lease.token # expired or belongs to someone else

      @leases.delete(lease.name)
      true
    end

    # THE BUG, kept for the demo: delete the lock without checking who holds it.
    #
    # This is what "DEL lock_key" does. If your lease expired and someone else took the lock,
    # this deletes *their* lock, and a third client can walk straight in.
    def release_unchecked(name)
      @leases.delete(name)
      nil
    end

    def holder(name)
      lease = current_lease(name)
      lease&.owner
    end

    private

    def current_lease(name)
      lease = @leases[name]
      if !lease.nil? && lease.expires_at <= @clock.call
        @leases.delete(name) # expired: as if it was never held
        return nil
      end
      lease
    end
  end

  # A resource that remembers the highest token it has seen and refuses anything older.
  class FencedStorage
    attr_reader :data
    attr_accessor :check_tokens

    def initialize(check_tokens: true)
      @check_tokens = check_tokens
      @data = {}
      @highest_token = {}
    end

    def write(key, value, token:)
      highest = @highest_token.fetch(key, 0)
      if @check_tokens && token < highest
        # A newer lease holder has already written: this writer's lease must have expired.
        return false
      end

      @highest_token[key] = [highest, token].max
      @data[key] = value
      true
    end
  end
end
