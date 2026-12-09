# frozen_string_literal: true

# Challenges for chapter 07. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit circuit_breaker.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Slow calls count as failures.
#   A dependency that answers in 9 seconds is as bad as one that's down. Give CircuitBreaker
#   an optional slow_call_seconds: argument (default nil = off) and give release an optional
#   duration: keyword argument. A call slower than slow_call_seconds counts as a failure even if
#   it succeeded.
#
# Challenge 2 - Jittered open duration.
#   100 instances that trip together half-open together and stampede the dependency. Give
#   CircuitBreaker an optional rng: argument (a Random). When given, each trip stays open for
#   a random time between open_seconds and 1.5 * open_seconds.

require_relative "circuit_breaker"

RSpec.describe "Chapter 07 Challenges" do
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

  describe "Challenge 1: Slow calls count as failures" do
    it "trips on slow successes" do
      breaker = CircuitBreaker.new(
        window_size: 4,
        minimum_calls: 4,
        failure_rate_threshold: 0.5,
        slow_call_seconds: 2.0,
        clock: fake_clock_class.new
      )
      4.times { breaker.release(breaker.acquire, failed: false, duration: 5.0) }
      expect(breaker.state).to eq(CircuitBreaker::State::OPEN)
    end

    it "does not trip on fast successes" do
      breaker = CircuitBreaker.new(
        window_size: 4,
        minimum_calls: 4,
        slow_call_seconds: 2.0,
        clock: fake_clock_class.new
      )
      4.times { breaker.release(breaker.acquire, failed: false, duration: 0.1) }
      expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
    end

    it "is off by default" do
      breaker = CircuitBreaker.new(window_size: 4, minimum_calls: 4, clock: fake_clock_class.new)
      4.times { breaker.release(breaker.acquire, failed: false, duration: 99.0) }
      expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
    end
  end

  describe "Challenge 2: Jittered open duration" do
    def open_duration(seed)
      clock = fake_clock_class.new
      breaker = CircuitBreaker.new(
        window_size: 2,
        minimum_calls: 2,
        open_seconds: 10,
        rng: Random.new(seed),
        clock: clock
      )
      2.times { breaker.release(breaker.acquire, failed: true) }
      clock.now += 0.1 while breaker.state == CircuitBreaker::State::OPEN
      clock.now.round(1)
    end

    it "varies open duration between instances" do
      durations = (0...20).map { |seed| open_duration(seed) }.uniq
      expect(durations.length).to be > 5
      expect(durations).to all(be_between(10.0, 15.1))
    end
  end
end
