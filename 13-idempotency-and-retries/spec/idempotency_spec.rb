# frozen_string_literal: true

# Specs for idempotency.rb.

require_relative "../idempotency"

RSpec.describe Idempotency do
  let(:fake_clock_class) do
    Class.new do
      attr_accessor :now

      def initialize
        @now = 0.0
      end

      def call
        @now
      end
    end
  end

  describe ".backoff_delays" do
    it "doubles delays until the cap without jitter" do
      delays = described_class.backoff_delays(6, 0.1, 1.0, false, Random.new(1))
      expect(delays.map { |d| d.round(3) }).to eq([0.1, 0.2, 0.4, 0.8, 1.0, 1.0])
    end

    it "keeps jittered delays between zero and the ceiling" do
      rng = Random.new(1)
      200.times do
        described_class.backoff_delays(5, 0.1, 1.0, true, rng).each_with_index do |delay, attempt|
          expect(delay).to be >= 0
          expect(delay).to be <= [1.0, 0.1 * (2**attempt)].min
        end
      end
    end

    it "spreads clients that failed together when using jitter" do
      rng = Random.new(2)
      first_retries = Array.new(100) do
        described_class.backoff_delays(1, 1.0, 1.0, true, rng).first.round(2)
      end.uniq
      expect(first_retries.length).to be > 50
    end

    it "raises ArgumentError on bad arguments" do
      [[-1, 0.1, 1.0], [3, 0, 1.0], [3, 1.0, 0.5]].each do |args|
        expect { described_class.backoff_delays(*args, false, Random.new(1)) }.to raise_error(ArgumentError)
      end
    end

    it "caps a long schedule without float overflow" do
      jittered = described_class.backoff_delays(2000, 0.1, 10, true, Random.new(1))
      expect(jittered.length).to eq(2000)
      jittered.each do |delay|
        expect(delay).to be >= 0
        expect(delay).to be <= 10
      end

      deterministic = described_class.backoff_delays(2000, 0.1, 10, false, Random.new(1))
      expect(deterministic.length).to eq(2000)
      expect(deterministic).to all(be <= 10)
      expect(deterministic.last).to eq(10)
    end
  end

  describe Idempotency::IdempotencyStore do
    let(:clock) { fake_clock_class.new }
    let(:store) { described_class.new(ttl_seconds: 100, clock: clock) }
    let(:calls) { [0] }
    let(:charge) do
      lambda do
        calls[0] += 1
        "receipt-#{calls[0]}"
      end
    end

    it "runs the operation once per key" do
      first = store.handle("k", { amount: 5 }, &charge)
      second = store.handle("k", { amount: 5 }, &charge)
      expect([first, second, calls[0], store.replays]).to eq(["receipt-1", "receipt-1", 1, 1])
    end

    it "runs different keys separately" do
      store.handle("a", {}, &charge)
      store.handle("b", {}, &charge)
      expect(calls[0]).to eq(2)
    end

    it "rejects reusing a key with different parameters" do
      store.handle("k", { amount: 5 }, &charge)
      expect do
        store.handle("k", { amount: 500 }, &charge)
      end.to raise_error(Idempotency::IdempotencyConflict)
      expect(calls[0]).to eq(1)
    end

    it "raises IdempotencyConflict for a concurrent duplicate still in progress" do
      result = store.handle("k", {}) do
        # While the first request is still running, its duplicate arrives.
        expect do
          store.handle("k", {}, &charge)
        end.to raise_error(Idempotency::IdempotencyConflict)
        "done"
      end
      expect(result).to eq("done")
      expect(calls[0]).to eq(0)
    end

    it "allows a failed operation to be retried" do
      expect do
        store.handle("k", {}) { raise IOError, "card network down" }
      end.to raise_error(IOError)
      expect(store.handle("k", {}, &charge)).to eq("receipt-1")
    end

    it "expires keys after the TTL" do
      store.handle("k", {}, &charge)
      clock.now = 99
      store.handle("k", {}, &charge)
      expect(calls[0]).to eq(1)
      clock.now = 100
      store.handle("k", {}, &charge) # forgotten: runs again
      expect(calls[0]).to eq(2)
    end

    it "releases its key when an operation is interrupted" do
      # Regression test: rescuing only StandardError left non-StandardError exceptions
      # "in progress" forever, and expire_old never removes unfinished entries.
      s = described_class.new(ttl_seconds: 60, clock: -> { 0.0 })
      expect do
        s.handle("k1", { amount: 5 }) { raise Interrupt }
      end.to raise_error(Interrupt)
      expect(s.handle("k1", { amount: 5 }) { "charged" }).to eq("charged")
    end

    it "raises ArgumentError on empty key and bad TTL" do
      expect { store.handle("", {}, &charge) }.to raise_error(ArgumentError)
      expect { described_class.new(ttl_seconds: 0) }.to raise_error(ArgumentError)
    end
  end
end
