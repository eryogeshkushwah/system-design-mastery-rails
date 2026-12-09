# frozen_string_literal: true

# Leader-follower replication: copies for reads and failover, and what each copy costs.
#
# A *primary* (leader) takes every write and streams them, in order, to *replicas* (followers).
# Replicas serve reads and stand by to take over if the primary dies. The hard questions are all
# about timing: when do you tell the client "saved"? How stale can a replica read be? Which
# acknowledged writes disappear when the primary crashes?
#
# Reading order:
#   1. DatabaseReplication::Replica            - receives entries in order, after a network delay.
#   2. DatabaseReplication::ReplicatedDatabase - writes in three modes, reads with an optional
#                                                freshness token, and failover that counts the
#                                                acknowledged writes it loses.
#
# Terms used below:
#   LSN              - log sequence number: the position of a write in the primary's log (1, 2...).
#   replication lag  - how far behind the primary a replica is.
#   async            - acknowledge the client immediately; replicas catch up later.
#   semi-sync        - acknowledge once at least ONE replica has received the write.
#   sync             - acknowledge once EVERY replica has received the write.
#   read-your-writes - a client always sees its own latest write, even when reading a replica.

module DatabaseReplication
  MODES = %w[async semi-sync sync].freeze

  # A follower receiving log entries in order after a simulated network delay.
  class Replica
    attr_reader :name, :delay_ms, :arrivals

    def initialize(name, delay_ms, arrivals: [])
      @name = name
      @delay_ms = delay_ms # [min_ms, max_ms] one-way network delay range
      @arrivals = arrivals # arrival time of entry LSN = index + 1
    end

    # How many entries this replica has received by `time_ms`.
    def lsn_at(time_ms)
      # Entries arrive in log order (each waits for the one before), so arrivals are sorted.
      @arrivals.bsearch_index { |t| t > time_ms } || @arrivals.length
    end
  end

  # Single-leader replicated key-value log supporting async, semi-sync, and sync modes.
  class ReplicatedDatabase
    attr_reader :replicas, :mode, :log, :acked_at, :written_at

    def initialize(replicas, mode, rng)
      raise ArgumentError, "mode must be one of #{MODES.inspect}, got #{mode.inspect}" unless MODES.include?(mode)
      raise ArgumentError, "need at least one replica" if replicas.empty?

      @replicas = replicas
      @mode = mode
      @rng = rng
      @log = []        # [key, value] pairs; LSN n is log[n - 1]
      @acked_at = []   # when the client was told "saved", per LSN
      @written_at = []
    end

    # Append a write at `now_ms`. Returns [lsn, ack_time_ms].
    def write(key, value, now_ms)
      @log << [key, value]
      @written_at << now_ms
      arrivals = @replicas.map do |replica|
        min_delay, max_delay = replica.delay_ms
        sent = now_ms + min_delay + @rng.rand * (max_delay - min_delay)
        # In order: an entry can't be received before the one ahead of it.
        arrived = replica.arrivals.empty? ? sent : [sent, replica.arrivals.last].max
        replica.arrivals << arrived
        arrived
      end

      acked = case @mode
              when "async"
                now_ms       # don't wait for anyone
              when "semi-sync"
                arrivals.min # the first replica to have it
              else
                arrivals.max # every replica has it
              end
      @acked_at << acked
      [@log.length, acked]
    end

    # Read `key` from `replica` as of `now_ms`. With `min_lsn` (a read-your-writes token), a
    # replica that hasn't caught up to it can't answer, so the read goes to the primary.
    def read(key, replica, now_ms, min_lsn: 0)
      upto = replica.lsn_at(now_ms)
      source = replica.name
      if upto < min_lsn
        upto = @log.length
        source = "primary" # too stale for this client: ask the leader
      end
      value = nil
      @log.first(upto).each do |entry_key, entry_value|
        value = entry_value if entry_key == key
      end
      [value, source]
    end

    # The primary dies at `crash_ms`. Promote the most up-to-date surviving replica.
    #
    # Returns [new_primary, lost_lsns] where `lost_lsns` are writes clients were told were saved
    # but are now gone. `survivors` models replicas lost in the same incident (default: all).
    def fail_over(crash_ms, survivors: nil)
      candidates = survivors.nil? ? @replicas : survivors
      raise ArgumentError, "no replica survived to promote" if candidates.empty?

      best = candidates.max_by { |r| r.lsn_at(crash_ms) }
      kept = best.lsn_at(crash_ms)
      lost = ((kept + 1)..@log.length).select do |lsn|
        @written_at[lsn - 1] <= crash_ms && @acked_at[lsn - 1] <= crash_ms
      end
      [best, lost]
    end
  end
end
