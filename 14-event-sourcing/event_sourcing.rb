# frozen_string_literal: true

# Event sourcing: store what happened, not just the current state.
#
# A normal table stores the latest balance: 70. If it's wrong, you can't tell why, and the old
# values are gone. *Event sourcing* stores every change as an immutable *event* (Opened,
# Deposited 100, Withdrew 30) in an append-only log, and computes the current state by replaying
# them. The history isn't a side table: it IS the data.
#
# Reading order:
#   1. EventSourcing::Event, EventStore - append-only streams with optimistic concurrency.
#   2. EventSourcing::Account           - turns events into state (apply) and commands into events.
#   3. EventSourcing::SnapshotStore     - saved states, so rebuilding skips replaying every event.
#
# Terms used below:
#   stream           - the events of one thing (one bank account), in order.
#   version          - how many events a stream has. Event n has version n.
#   expected_version - "I decided this based on version 4". If someone appended since, the
#                      append is refused, so decisions are never made on stale state.
#   projection       - a read-optimised view built by replaying events (a "materialised view").

require "set"

module EventSourcing
  # Immutable once written.
  Event = Data.define(:stream, :version, :kind, :amount) do
    def initialize(stream:, version:, kind:, amount: 0)
      super
    end
  end

  # The stream changed since you read it. Re-read and decide again.
  class ConcurrencyError < RuntimeError; end

  ACCOUNT_KINDS = %w[Opened Deposited Withdrew].freeze # every kind Account#apply can replay

  # Append-only event streams with per-stream optimistic concurrency checks.
  class EventStore
    attr_reader :kinds

    def initialize(kinds: ACCOUNT_KINDS)
      @kinds = Set.new(kinds).freeze # the kinds this store's readers know how to replay
      @streams = {}
    end

    # Add one event. expected_version: nil skips the concurrency check (see the demo).
    def append(stream, kind, amount, expected_version:)
      # Append-only means a bad event can never be taken back, and one a reader can't
      # replay breaks that stream for good. So check it BEFORE it becomes a fact.
      unless @kinds.include?(kind)
        raise ArgumentError, "unknown event kind #{kind.inspect}, expected one of #{@kinds.to_a.sort.inspect}"
      end
      raise ArgumentError, "amount must be >= 0, got #{amount}" if amount < 0

      events = (@streams[stream] ||= [])
      if !expected_version.nil? && events.length != expected_version
        raise ConcurrencyError, "#{stream}: expected version #{expected_version}, found #{events.length}"
      end

      event = Event.new(stream, events.length + 1, kind, amount)
      events << event
      event
    end

    def read(stream, after_version: 0)
      raise ArgumentError, "after_version must be >= 0, got #{after_version}" if after_version < 0

      (@streams[stream] || []).drop(after_version)
    end
  end

  # Current state, derived entirely from events. Never saved directly.
  class Account
    attr_accessor :balance, :is_open, :version, :events_applied

    def initialize(balance: 0, is_open: false, version: 0, events_applied: 0)
      @balance = balance
      @is_open = is_open
      @version = version
      @events_applied = events_applied # to show replay cost in the demo (excluded from ==)
    end

    def apply(event)
      # The only place state changes. Replaying the same events always gives the same state.
      case event.kind
      when "Opened"
        @is_open = true
      when "Deposited"
        @balance += event.amount
      when "Withdrew"
        @balance -= event.amount
      else
        # Skipping an unknown event would replay history wrong, silently.
        raise ArgumentError, "unknown event kind #{event.kind.inspect} at version #{event.version}"
      end
      @version = event.version
      @events_applied += 1
      self
    end

    # Replay events (optionally starting from a snapshot, optionally stopping early).
    def self.load(store, stream, upto_version: nil, snapshot: nil)
      # A snapshot after the target already includes events beyond it.
      account = if !snapshot.nil? && (upto_version.nil? || snapshot.version <= upto_version)
                  new(balance: snapshot.balance, is_open: snapshot.is_open, version: snapshot.version)
                else
                  new
                end
      store.read(stream, after_version: account.version).each do |event|
        break if !upto_version.nil? && event.version > upto_version # time travel: state at upto_version

        account.apply(event)
      end
      account
    end

    # A command: check the rules against current state, then record the decision.
    def withdraw(store, stream, amount)
      raise ArgumentError, "amount must be positive, got #{amount}" if amount <= 0
      raise ArgumentError, "insufficient funds: balance #{@balance}, asked #{amount}" if amount > @balance

      store.append(stream, "Withdrew", amount, expected_version: @version)
    end

    def ==(other)
      other.is_a?(Account) &&
        @balance == other.balance &&
        @is_open == other.is_open &&
        @version == other.version
    end
    alias eql? ==

    def hash
      [@balance, @is_open, @version].hash
    end
  end

  # Saved Account states. A cache: deleting every snapshot loses nothing but speed.
  class SnapshotStore
    attr_reader :every

    def initialize(every:)
      raise ArgumentError, "every must be >= 1, got #{every}" if every < 1

      @every = every
      @latest = {}
    end

    def maybe_save(stream, account)
      return unless (account.version % @every).zero?

      @latest[stream] = Account.new(
        balance: account.balance,
        is_open: account.is_open,
        version: account.version
      )
    end

    def latest(stream)
      @latest[stream]
    end
  end
end
