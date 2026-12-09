# frozen_string_literal: true

# Specs for rate_limiter.rb. Time is a FakeClock we move by hand, so nothing ever sleeps.

require_relative "../rate_limiter"

RSpec.describe "RateLimiter" do
  let(:fake_clock_class) do
    Class.new do
      attr_accessor :now

      def initialize(start = 0.0)
        @now = start.to_f
      end

      def call
        @now
      end

      def advance(seconds)
        @now += seconds
      end
    end
  end

  def count_allowed(limiter, attempts)
    attempts.times.count { limiter.allow }
  end

  describe TokenBucket do
    it "allows a burst up to capacity when full, then rejects" do
      bucket = described_class.new(capacity: 5, refill_rate: 1, clock: fake_clock_class.new)
      expect(count_allowed(bucket, 8)).to eq(5)
    end

    it "refills tokens at the refill rate" do
      clock = fake_clock_class.new
      bucket = described_class.new(capacity: 5, refill_rate: 2, clock: clock)
      count_allowed(bucket, 5) # empty it
      clock.advance(1.0) # 1 s x 2 tokens/s = 2 tokens
      expect(count_allowed(bucket, 5)).to eq(2)
    end

    it "never saves up more than capacity during a long idle period" do
      clock = fake_clock_class.new
      bucket = described_class.new(capacity: 3, refill_rate: 10, clock: clock)
      clock.advance(3600)
      expect(count_allowed(bucket, 10)).to eq(3)
    end

    it "handles capacity one with one request per refill" do
      clock = fake_clock_class.new
      bucket = described_class.new(capacity: 1, refill_rate: 1, clock: clock)
      expect(bucket.allow).to be(true)
      expect(bucket.allow).to be(false)
      clock.advance(1.0)
      expect(bucket.allow).to be(true)
    end

    it "returns zero retry_after when tokens are available and exact wait when empty" do
      bucket = described_class.new(capacity: 1, refill_rate: 4, clock: fake_clock_class.new)
      expect(bucket.retry_after).to eq(0.0)
      bucket.allow
      expect(bucket.retry_after).to be_within(1e-9).of(0.25) # 1 token / 4 per second
    end

    it "caps long-run allowed count at capacity + rate * elapsed" do
      # The property this algorithm guarantees: allowed <= capacity + rate x elapsed.
      clock = fake_clock_class.new
      bucket = described_class.new(capacity: 10, refill_rate: 10, clock: clock)
      allowed = 0
      1000.times do # 100 requests/s for 10 s, ten times the limit
        allowed += 1 if bucket.allow
        clock.advance(0.01)
      end
      expect(allowed).to be <= 10 + 10 * 10
      expect(allowed).to be >= 10 * 10
    end

    it "raises ArgumentError on invalid configuration" do
      [[0, 1], [-1, 1], [1, 0], [1, -2]].each do |capacity, rate|
        expect do
          described_class.new(capacity: capacity, refill_rate: rate, clock: fake_clock_class.new)
        end.to raise_error(ArgumentError)
      end
    end
  end

  describe SlidingWindowCounter do
    it "allows up to the limit inside one window" do
      window = described_class.new(limit: 5, window_seconds: 1, clock: fake_clock_class.new)
      expect(count_allowed(window, 8)).to eq(5)
    end

    it "weights the previous window in proportion to its overlap" do
      clock = fake_clock_class.new
      window = described_class.new(limit: 10, window_seconds: 1, clock: clock)
      count_allowed(window, 10) # fill window 0
      clock.advance(1.5) # halfway into window 1: half of window 0 still overlaps
      expect(window.estimated_count).to be_within(1e-9).of(5.0)
      expect(count_allowed(window, 10)).to eq(5)
    end

    it "does not double the limit for a burst at a window boundary" do
      # A naive fixed window would allow 10 at t=0.99 and 10 more at t=1.01.
      clock = fake_clock_class.new(0.99)
      window = described_class.new(limit: 10, window_seconds: 1, clock: clock)
      first = count_allowed(window, 10)
      clock.advance(0.02)
      second = count_allowed(window, 10)
      expect(first).to eq(10)
      expect(second).to eq(0)
    end

    it "resets the previous count after a silent window" do
      clock = fake_clock_class.new
      window = described_class.new(limit: 4, window_seconds: 1, clock: clock)
      count_allowed(window, 4)
      clock.advance(2.0) # window 1 was empty, so window 0 no longer matters
      expect(window.estimated_count).to eq(0.0)
      expect(count_allowed(window, 4)).to eq(4)
    end

    it "never allows more than the limit in any fixed window" do
      # The estimate is always >= the current window's real count, so this always holds.
      clock = fake_clock_class.new
      window = described_class.new(limit: 10, window_seconds: 1, clock: clock)
      allowed_per_window = Array.new(10, 0)
      1000.times do # 100 requests/s for 10 s
        if window.allow
          # Bucket by the clock itself, so float rounding can't misplace a request.
          allowed_per_window[clock.now.floor] += 1
        end
        clock.advance(0.01)
      end
      expect(allowed_per_window).to all(be <= 10)
    end

    it "supports limit one and small windows" do
      clock = fake_clock_class.new
      window = described_class.new(limit: 1, window_seconds: 0.1, clock: clock)
      expect(window.allow).to be(true)
      expect(window.allow).to be(false)
      clock.advance(0.2) # two windows later: fully reset
      expect(window.allow).to be(true)
    end

    it "raises ArgumentError on invalid configuration" do
      [[0, 1], [-3, 1], [1, 0], [1, -1]].each do |limit, seconds|
        expect do
          described_class.new(limit: limit, window_seconds: seconds, clock: fake_clock_class.new)
        end.to raise_error(ArgumentError)
      end
    end
  end
end
