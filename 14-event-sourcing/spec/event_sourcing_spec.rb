# frozen_string_literal: true

# Specs for event_sourcing.rb.

require_relative "../event_sourcing"

RSpec.describe EventSourcing do
  def opened_with(store, stream, *deposits)
    store.append(stream, "Opened", 0, expected_version: 0)
    deposits.each { |deposit| store.append(stream, "Deposited", deposit, expected_version: nil) }
    EventSourcing::Account.load(store, stream)
  end

  describe EventSourcing::EventStore do
    let(:store) { described_class.new }

    it "counts versions up per stream" do
      expect(store.append("a", "Opened", 0, expected_version: 0).version).to eq(1)
      expect(store.append("a", "Deposited", 5, expected_version: 1).version).to eq(2)
      expect(store.append("b", "Opened", 0, expected_version: 0).version).to eq(1)
    end

    it "refuses a stale expected_version" do
      store.append("a", "Opened", 0, expected_version: 0)
      expect do
        store.append("a", "Deposited", 5, expected_version: 0)
      end.to raise_error(EventSourcing::ConcurrencyError)
      expect(store.read("a").length).to eq(1)
    end

    it "makes events immutable" do
      event = store.append("a", "Opened", 0, expected_version: 0)
      expect(event).to be_frozen
      expect { event.amount = 999 }.to raise_error(NoMethodError)
    end

    it "returns an empty array for unknown streams" do
      expect(store.read("nope")).to eq([])
    end

    it "refuses an unreplayable event before it is stored" do
      # Regression for #40: a typo'd kind was stored for good, and the account could never
      # be loaded again. A negative amount turned a deposit into an unchecked withdrawal.
      store.append("a", "Opened", 0, expected_version: 0)
      [["Deposit", 50], ["Deposited", -50]].each do |kind, amount|
        expect { store.append("a", kind, amount, expected_version: 1) }.to raise_error(ArgumentError)
      end
      expect(store.read("a").length).to eq(1) # nothing was stored
      expect(EventSourcing::Account.load(store, "a").balance).to eq(0) # and it still loads
    end

    it "accepts only the kinds it is configured with" do
      custom = described_class.new(kinds: %w[Requested Succeeded])
      expect(custom.append("p", "Requested", 100, expected_version: 0).version).to eq(1)
      expect { custom.append("p", "Deposited", 100, expected_version: 1) }.to raise_error(ArgumentError)
    end

    it "matches the exact kinds Account can replay" do
      # The two lists must never disagree, or the store would accept an unreplayable event.
      EventSourcing::ACCOUNT_KINDS.each do |kind|
        EventSourcing::Account.new.apply(EventSourcing::Event.new("a", 1, kind, 1))
      end
      expect do
        EventSourcing::Account.new.apply(EventSourcing::Event.new("a", 1, "Stolen", 1))
      end.to raise_error(ArgumentError)
    end

    it "rejects a negative after_version" do
      store.append("a", "Opened", 0, expected_version: 0)
      expect { store.read("a", after_version: -1) }.to raise_error(ArgumentError)
    end
  end

  describe EventSourcing::Account do
    let(:store) { EventSourcing::EventStore.new }

    it "folds events into current state" do
      account = opened_with(store, "a", 100, 50)
      account.withdraw(store, "a", 30)
      reloaded = described_class.load(store, "a")
      expect([reloaded.balance, reloaded.version, reloaded.is_open]).to eq([120, 4, true])
    end

    it "stops replay on an unknown event kind" do
      # Skipping it would give a wrong state that looks right; failing loudly is the only safe
      # choice for history you can't change. Here a newer version of the app, which knows
      # "Refunded", wrote the event, and this older code reads it.
      future_store = EventSourcing::EventStore.new(kinds: EventSourcing::ACCOUNT_KINDS + ["Refunded"])
      future_store.append("acct", "Opened", 0, expected_version: 0)
      future_store.append("acct", "Refunded", 10, expected_version: 1)
      expect { described_class.load(future_store, "acct") }.to raise_error(ArgumentError)
    end

    it "supports time travel by stopping at upto_version" do
      opened_with(store, "a", 100, 50, 25)
      expect(described_class.load(store, "a", upto_version: 2).balance).to eq(100)
      expect(described_class.load(store, "a", upto_version: 3).balance).to eq(150)
    end

    it "refuses withdrawals exceeding the balance or non-positive amounts" do
      account = opened_with(store, "a", 10)
      expect { account.withdraw(store, "a", 11) }.to raise_error(ArgumentError)
      expect { account.withdraw(store, "a", 0) }.to raise_error(ArgumentError)
    end

    it "prevents two decisions on the same version from both being written" do
      first = opened_with(store, "a", 70)
      second = described_class.load(store, "a")
      first.withdraw(store, "a", 60)
      expect { second.withdraw(store, "a", 60) }.to raise_error(EventSourcing::ConcurrencyError)
      expect(described_class.load(store, "a").balance).to eq(10)
    end
  end

  describe EventSourcing::SnapshotStore do
    let(:store) { EventSourcing::EventStore.new }

    it "loads from a snapshot to get the same state with less replay" do
      snapshots = described_class.new(every: 10)
      live = opened_with(store, "a")
      25.times do
        live.apply(store.append("a", "Deposited", 2, expected_version: live.version))
        snapshots.maybe_save("a", live)
      end
      full = EventSourcing::Account.load(store, "a")
      fast = EventSourcing::Account.load(store, "a", snapshot: snapshots.latest("a"))
      expect(fast).to eq(full) # same balance, open flag and version
      expect([full.events_applied, fast.events_applied]).to eq([26, 6])
    end

    it "loads at a version correctly even when given a snapshot" do
      snapshots = described_class.new(every: 3)
      live = opened_with(store, "a", 100, 50)
      snapshots.maybe_save("a", live)
      snapshot = snapshots.latest("a")
      expect(snapshot).not_to be_nil
      store.append("a", "Withdrew", 30, expected_version: 3)
      store.append("a", "Deposited", 25, expected_version: 4)

      [[0, 0], [2, 2], [3, 0], [4, 1]].each do |version, events_applied|
        expected = EventSourcing::Account.load(store, "a", upto_version: version)
        actual = EventSourcing::Account.load(store, "a", upto_version: version, snapshot: snapshot)
        expect(actual).to eq(expected)
        expect(actual.events_applied).to eq(events_applied)
      end
    end

    it "raises ArgumentError for a bad interval" do
      expect { described_class.new(every: 0) }.to raise_error(ArgumentError)
    end
  end
end
