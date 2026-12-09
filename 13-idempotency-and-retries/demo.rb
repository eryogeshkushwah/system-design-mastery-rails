# frozen_string_literal: true

# Demo: lost responses that cause double charges, and retry storms that cause outages.
#
# SIMULATION: no network and no real payments. The "payment service" is a counter, a lost
# response is a coin flip from a seeded generator, and retry timing is computed, not slept.
# Output is the same on every run.

require_relative "idempotency"

PAYMENTS = 1000
LOSS_RATE = 0.2 # chance the reply is lost AFTER the charge succeeds
MAX_ATTEMPTS = 4
CLIENTS = 1000
RETRIES = 3 # per client in part 3
BASE = 0.1  # seconds
CAP = 2.0   # seconds

class SimulatedClock
  attr_accessor :now

  def initialize
    @now = 0.0
  end

  def call
    @now
  end
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

# Returns [customers charged more than once, total charges made].
def run_payments(use_keys)
  rng = Random.new(1)
  store = Idempotency::IdempotencyStore.new(ttl_seconds: 86_400, clock: SimulatedClock.new)
  charges = Hash.new(0)
  PAYMENTS.times do |order|
    customer = "customer-#{order}"
    charge = lambda do
      charges[customer] += 1 # the money really moves here
      "receipt-#{order}"
    end

    MAX_ATTEMPTS.times do
      if use_keys
        store.handle("order-#{order}", { amount: 50 }, &charge)
      else
        charge.call
      end
      break if rng.rand >= LOSS_RATE # client got the reply: done. Otherwise times out and retries.
    end
  end
  double = charges.values.count { |count| count > 1 }
  [double, charges.values.sum]
end

def busiest_10ms(arrival_times)
  # A server feels load per millisecond, not per second: count requests per 10 ms slot.
  arrival_times.map { |t| (t * 100).to_i }.tally.values.max
end

def main
  puts format("SIMULATION: %s payments; %.0f%% of replies are lost after the charge succeeds; clients retry",
              format_commas(PAYMENTS), LOSS_RATE * 100)
  puts

  puts "[1/3] Client retries until it hears back (up to #{MAX_ATTEMPTS} attempts)"
  puts format("      %-24s%23s%15s", "", "charged twice or more", "total charges")
  [["no idempotency key", false], ["with idempotency key", true]].each do |label, use_keys|
    double, total = run_payments(use_keys)
    puts format("      %-24s%23s%15s", label, format_commas(double), format_commas(total))
  end
  puts

  store = Idempotency::IdempotencyStore.new(ttl_seconds: 86_400, clock: SimulatedClock.new)
  store.handle("order-42", { amount: 50 }) { "receipt-42" }
  replay = store.handle("order-42", { amount: 50 }) { "receipt-NEW" }
  reused = begin
    store.handle("order-42", { amount: 5000 }) { "receipt-??" }
    "accepted"
  rescue Idempotency::IdempotencyConflict
    "rejected"
  end
  puts "[2/3] The same key again:"
  puts "      same parameters      -> #{replay.inspect} (stored result replayed, nothing re-run)"
  puts "      different parameters -> #{reused} (a client bug; guessing could charge $5,000)"
  puts

  rng = Random.new(3)
  puts format("[3/3] A blip: %s clients fail at the same moment and each retry %d times (base %g s, cap %g s)",
              format_commas(CLIENTS), RETRIES, BASE, CAP)
  puts format("      %-22s%14s%23s", "backoff", "total retries", "busiest 10 ms window")
  peaks = {}
  [["exponential", false], ["exponential + jitter", true]].each do |label, jitter|
    arrivals = []
    CLIENTS.times do
      elapsed = 0.0
      Idempotency.backoff_delays(RETRIES, BASE, CAP, jitter, rng).each do |delay|
        elapsed += delay
        arrivals << elapsed
      end
    end
    peaks[jitter] = busiest_10ms(arrivals)
    puts format("      %-22s%14s%14s requests",
                label, format_commas(arrivals.length), format_commas(peaks[jitter]))
  end
  puts
  puts "RESULT: without keys, lost replies turned retries into double charges; with keys,"
  puts "        every customer paid once. Without jitter, every client retried in the same"
  puts "        10 ms (#{format_commas(peaks[false])} requests). Jitter sent the same number of retries but"
  verb = peaks[true] < peaks[false] ? "cut" : "raised" # see "Predict, then run"
  puts "        #{verb} that peak to #{format_commas(peaks[true])}."
end

main if __FILE__ == $PROGRAM_NAME
