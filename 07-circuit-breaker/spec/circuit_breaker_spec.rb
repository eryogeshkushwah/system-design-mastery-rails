# frozen_string_literal: true

# Specs for circuit_breaker.rb. Time is a FakeClock moved by hand.

require_relative "../circuit_breaker"

RSpec.describe CircuitBreaker do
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

  let(:clock) { fake_clock_class.new }
  let(:breaker) do
    described_class.new(
      window_size: 4,
      minimum_calls: 4,
      failure_rate_threshold: 0.5,
      open_seconds: 10,
      half_open_trials: 2,
      clock: clock
    )
  end

  let(:dependency_error) { Class.new(StandardError) }
  let(:cancelled_error) { Class.new(Exception) } # rubocop:disable Lint/InheritException

  def fail_calls(times)
    times.times do
      expect { breaker.call { raise dependency_error, "dependency down" } }.to raise_error(dependency_error)
    end
  end

  def succeed_calls(times)
    times.times do
      expect(breaker.call { "ok" }).to eq("ok")
    end
  end

  def trip!
    fail_calls(4)
    expect(breaker.state).to eq(CircuitBreaker::State::OPEN)
  end

  it "starts closed and passes results and errors through" do
    expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
    succeed_calls(1)
    fail_calls(1) # the caller sees the real exception, not a wrapper
  end

  it "does not trip before minimum_calls" do
    fail_calls(3)
    expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
  end

  it "trips when the failure rate reaches the threshold" do
    succeed_calls(2)
    fail_calls(2) # 2 of 4 = 50%
    expect(breaker.state).to eq(CircuitBreaker::State::OPEN)
  end

  it "lets old failures slide out of the window" do
    fail_calls(1)
    succeed_calls(3) # 1 of 4 = 25%
    succeed_calls(1) # the failure slides out: 0 of 4
    fail_calls(1) # 1 of 4 again
    expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
  end

  it "fails fast when open without invoking the block" do
    trip!
    calls = []
    expect { breaker.call { calls << 1 } }.to raise_error(CircuitBreaker::CircuitOpenError)
    expect(calls).to eq([])
  end

  it "half-opens after open_seconds and limits trial calls" do
    trip!
    clock.now = 10
    expect(breaker.state).to eq(CircuitBreaker::State::HALF_OPEN)
    breaker.acquire
    breaker.acquire
    expect { breaker.acquire }.to raise_error(CircuitBreaker::CircuitOpenError) # only 2 trials at once
  end

  it "closes after enough successful trials and resets counting" do
    trip!
    clock.now = 10
    succeed_calls(2)
    expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
    fail_calls(3) # counting starts fresh after closing
    expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
  end

  it "reopens and restarts the pause on a failed trial" do
    trip!
    clock.now = 10
    fail_calls(1)
    expect(breaker.state).to eq(CircuitBreaker::State::OPEN)
    clock.now = 19.9
    expect(breaker.state).to eq(CircuitBreaker::State::OPEN)
    clock.now = 20
    expect(breaker.state).to eq(CircuitBreaker::State::HALF_OPEN)
  end

  it "treats non-StandardError cancellations during a trial as failures" do
    trip!
    clock.now = 10
    expect { breaker.call { raise cancelled_error } }.to raise_error(cancelled_error)
    expect(breaker.state).to eq(CircuitBreaker::State::OPEN)
    clock.now = 20
    succeed_calls(2)
    expect(breaker.state).to eq(CircuitBreaker::State::CLOSED)
  end

  it "ignores results from permits issued before a state change" do
    slow = breaker.acquire # a slow call started while closed
    trip!
    clock.now = 10
    expect(breaker.state).to eq(CircuitBreaker::State::HALF_OPEN)
    breaker.release(slow, failed: true) # it finally fails, but it's old news
    expect(breaker.state).to eq(CircuitBreaker::State::HALF_OPEN)
  end

  it "records transitions with timestamps and reasons" do
    trip!
    at, old_state, new_state, reason = breaker.transitions[0]
    expect([at, old_state, new_state]).to eq([0.0, CircuitBreaker::State::CLOSED, CircuitBreaker::State::OPEN])
    expect(reason).to include("4 of last 4")
  end

  it "raises ArgumentError on invalid configuration" do
    [
      { window_size: 3, minimum_calls: 5 },
      { minimum_calls: 0 },
      { failure_rate_threshold: 0 },
      { failure_rate_threshold: 1.5 },
      { open_seconds: 0 },
      { half_open_trials: 0 }
    ].each do |kwargs|
      expect { described_class.new(**kwargs) }.to raise_error(ArgumentError)
    end
  end
end
