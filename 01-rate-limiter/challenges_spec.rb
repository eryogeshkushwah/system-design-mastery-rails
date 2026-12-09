# frozen_string_literal: true

# Challenges for chapter 01. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Make them pass by editing
# rate_limiter.rb. Hints are in the README's "Challenges" section.
#
# Challenge 1 - Weighted requests.
#   Some requests cost more than others (a search costs 5, a status check costs 1).
#   Give TokenBucket#allow an optional `cost:` keyword argument (default 1). Allow the request
#   only if at least `cost` tokens are available, and then spend all of them. A cost above the
#   bucket's capacity can never succeed: raise ArgumentError.
#
# Challenge 2 - The fixed window, and its flaw.
#   Add a FixedWindowCounter.new(limit:, window_seconds:, clock:) class with an allow method that
#   resets its count at every window boundary. Then see the flaw the chapter describes: it
#   lets 2x the limit through around a boundary.

require_relative "rate_limiter"

RSpec.describe "Chapter 01 Challenges" do
  let(:fake_clock_class) do
    Class.new do
      attr_accessor :now

      def initialize(now = 0.0)
        @now = now.to_f
      end

      def call
        @now
      end
    end
  end

  describe "Challenge 1: Weighted requests" do
    it "spends several tokens on a costly request" do
      bucket = TokenBucket.new(capacity: 10, refill_rate: 1, clock: fake_clock_class.new)
      expect(bucket.allow(cost: 5)).to be(true)
      expect(bucket.allow(cost: 5)).to be(true)
      expect(bucket.allow(cost: 1)).to be(false)
    end

    it "spends nothing when tokens are insufficient" do
      bucket = TokenBucket.new(capacity: 10, refill_rate: 1, clock: fake_clock_class.new)
      bucket.allow(cost: 8)
      expect(bucket.allow(cost: 5)).to be(false) # only 2 left
      expect(bucket.allow(cost: 2)).to be(true) # those 2 were not spent by the refusal
    end

    it "defaults cost to 1" do
      bucket = TokenBucket.new(capacity: 2, refill_rate: 1, clock: fake_clock_class.new)
      expect([bucket.allow, bucket.allow, bucket.allow]).to eq([true, true, false])
    end

    it "raises ArgumentError when cost exceeds capacity" do
      bucket = TokenBucket.new(capacity: 10, refill_rate: 1, clock: fake_clock_class.new)
      expect { bucket.allow(cost: 11) }.to raise_error(ArgumentError)
    end
  end

  describe "Challenge 2: Fixed window and its boundary flaw" do
    it "allows up to the limit per window" do
      clock = fake_clock_class.new
      window = FixedWindowCounter.new(limit: 5, window_seconds: 1, clock: clock)
      expect(8.times.count { window.allow }).to eq(5)
      clock.now = 1.0
      expect(8.times.count { window.allow }).to eq(5)
    end

    it "lets twice the limit through across a window boundary" do
      clock = fake_clock_class.new(0.99)
      window = FixedWindowCounter.new(limit: 10, window_seconds: 1, clock: clock)
      first = 10.times.count { window.allow }
      clock.now = 1.01 # 0.02 s later, but a new window
      second = 10.times.count { window.allow }
      expect(first + second).to eq(20) # the sliding window counter allows only 10
    end
  end
end
