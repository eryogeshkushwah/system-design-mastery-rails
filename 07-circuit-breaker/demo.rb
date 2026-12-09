# frozen_string_literal: true

# Demo: a dependency goes down for 10 seconds. What do callers experience?
#
# SIMULATION: no network. A request every 0.1 s for 30 s, and a pretend dependency that answers
# in 0.05 s when healthy and times out after 2 s when down (t=5 to t=15). Calls overlap, as they
# do in real servers: results arrive when their latency says so. Output is the same on every run.

require_relative "circuit_breaker"

REQUESTS = 300
INTERVAL = 0.1
DOWN_FROM = 5.0
DOWN_UNTIL = 15.0
HEALTHY_SECONDS = 0.05
TIMEOUT_SECONDS = 2.0

class SimulatedClock
  attr_accessor :now

  def initialize
    @now = 0.0
  end

  def call
    @now
  end
end

def push_event(events, event)
  time, order = event[0], event[1]
  idx = events.bsearch_index { |e| (e[0] <=> time).nonzero? ? e[0] > time : e[1] > order }
  idx.nil? ? events.push(event) : events.insert(idx, event)
end

def run(use_breaker:)
  clock = SimulatedClock.new
  breaker = CircuitBreaker.new(
    window_size: 10,
    minimum_calls: 5,
    failure_rate_threshold: 0.5,
    open_seconds: 3.0,
    half_open_trials: 2,
    clock: clock
  )
  # Events: [time, order, kind, failed, permit]. kind is :request or :result.
  events = Array.new(REQUESTS) { |n| [(n * INTERVAL).round(3), n, :request, false, nil] }
  order = REQUESTS
  stats = { timeouts: 0, waiting: 0.0, fast: 0, ok: 0, in_flight_at_trip: -1 }
  in_flight = 0

  until events.empty?
    clock.now, _, kind, failed, permit = events.shift
    if kind == :result
      in_flight -= 1
      if use_breaker
        was_closed = breaker.state == CircuitBreaker::State::CLOSED
        breaker.release(permit, failed: failed)
        if was_closed && breaker.state == CircuitBreaker::State::OPEN && stats[:in_flight_at_trip] < 0
          stats[:in_flight_at_trip] = in_flight
        end
      end
      next
    end

    begin
      permit = use_breaker ? breaker.acquire : nil
    rescue CircuitBreaker::CircuitOpenError
      stats[:fast] += 1 # failed in 0 s; the caller can show a fallback right away
      next
    end

    down = clock.now >= DOWN_FROM && clock.now < DOWN_UNTIL
    latency = down ? TIMEOUT_SECONDS : HEALTHY_SECONDS
    stats[down ? :timeouts : :ok] += 1
    stats[:waiting] += latency
    in_flight += 1
    push_event(events, [(clock.now + latency).round(3), order, :result, down, permit])
    order += 1
  end

  [stats, breaker.transitions]
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def format_float_commas(number)
  whole, frac = format("%.1f", number).split(".")
  "#{format_commas(whole)}.#{frac}"
end

def main
  puts format("SIMULATION: %d requests, one every %g s; the dependency is down from t=%g to t=%g",
              REQUESTS, INTERVAL, DOWN_FROM, DOWN_UNTIL)
  puts
  without, = run(use_breaker: false)
  with_breaker, transitions = run(use_breaker: true)
  puts "[1/2] Breaker state changes (trip at >=50% failures over the last 10 calls,"
  puts "      stay open 3 s, then allow 2 trial calls)"
  transitions.each do |at, old, new_state, reason|
    puts format("      t=%5.2f  %9s -> %-9s  %s", at, old, new_state, reason)
  end
  puts "      When it first tripped, #{with_breaker[:in_flight_at_trip]} requests were " \
       "already in flight to the dead service."
  puts

  puts "[2/2] What callers experienced"
  puts format("      %-34s%11s%10s", "", "no breaker", "breaker")
  [
    ["requests that waited for a timeout", :timeouts, ->(v) { format_commas(v) }],
    ["seconds spent waiting in total", :waiting, ->(v) { format_float_commas(v) }],
    ["failed fast, in 0 s", :fast, ->(v) { format_commas(v) }],
    ["succeeded", :ok, ->(v) { format_commas(v) }]
  ].each do |label, key, fmt|
    puts format("      %-34s%11s%10s", label, fmt.call(without[key]), fmt.call(with_breaker[key]))
  end

  lost = without[:ok] - with_breaker[:ok]
  recovered_at = transitions.last[0]
  puts format("      The cost: %d requests that would have succeeded were refused between t=%g",
              lost, DOWN_UNTIL)
  puts format("      (dependency back) and t=%.2f (breaker closed).", recovered_at)
  puts

  saved = without[:waiting] - with_breaker[:waiting]
  puts format("RESULT: the breaker turned %s slow timeouts into instant failures, saving %s s of waiting,",
              format_commas(without[:timeouts] - with_breaker[:timeouts]),
              format_float_commas(saved))
  puts "        and sent #{with_breaker[:timeouts]} requests (not #{without[:timeouts]}) " \
       "to a service that was down."
end

main if __FILE__ == $PROGRAM_NAME
