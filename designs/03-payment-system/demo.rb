# frozen_string_literal: true

# Run the payment system: double charges, unknown outcomes, and the nightly reconciliation.

require_relative "payment_service"

ORDERS = 2_000
PRICE = 4_999 # cents: every order is $49.99
API_LOSS = 0.2 # share of the API's replies to the shop that are lost, so the shop retries
PROVIDER_LOSS = [0.05, 0.05].freeze # share of the worker's requests, and of the provider's replies, lost
CRASH = 0.05 # chance a worker dies after the provider charged, before the ledger records it
VISIBILITY = 30.0 # seconds before an unacked charge job is handed out again

# Time only moves when the demo says so, so every run prints the same numbers.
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

def dollars(cents)
  whole, frac = cents.divmod(100)
  format("$%s.%02d", format_commas(whole), frac)
end

# Every order through the system, then every job drained. Same seeds for every design.
def run(api_keys, provider_keys, timeout_means_failed: false)
  clock = SimulatedClock.new
  network = Random.new(1)
  workers = Random.new(2)
  provider = Designs::PaymentSystem::CardProvider.new(
    lost_requests: PROVIDER_LOSS[0],
    lost_replies: PROVIDER_LOSS[1],
    rng: Random.new(3)
  )
  service = Designs::PaymentSystem::PaymentService.new(
    provider,
    clock: clock,
    api_keys: api_keys,
    provider_keys: provider_keys,
    timeout_means_failed: timeout_means_failed,
    visibility_timeout: VISIBILITY
  )
  ORDERS.times do |n|
    loop do # the shop retries with the same key until it hears back
      clock.now += 0.1
      service.pay("order-#{n}", PRICE, "order-#{n}")
      break if network.rand >= API_LOSS
    end
  end
  while service.jobs.length > 0
    while service.work { workers.rand < CRASH }
      # keep working while visible jobs remain
    end
    clock.now += VISIBILITY + 1 # every unacked job becomes visible again
  end
  service
end

def main
  puts "SIMULATION: an in-memory payment system built from chapters 06, 13 and 14"
  puts

  puts format("[1/3] %s orders of %s. Lost: %.0f%% of the API's replies to the shop,",
              format_commas(ORDERS), dollars(PRICE), API_LOSS * 100)
  puts format("      %.0f%% of charge requests and %.0f%% of the provider's replies. %.0f%% of the time a worker",
              PROVIDER_LOSS[0] * 100, PROVIDER_LOSS[1] * 100, CRASH * 100)
  puts "      dies after the charge, before recording it. Each of these means a retry."
  puts format("      %-26s%9s%25s%13s", "idempotency keys", "payments", "orders charged 2+ times", "overcharged")
  services = {}
  [
    ["none", false, false],
    ["shop to API only", true, false],
    ["shop to API to provider", true, true]
  ].each do |label, api, provider|
    service = services[label] = run(api, provider)
    extra = service.reconcile["charged twice"]
    orders = extra.map(&:order).uniq.length
    puts format("      %-26s%9s%25s%13s",
                label,
                format_commas(service.order_of.length),
                format_commas(orders),
                dollars(extra.sum(&:amount)))
  end
  puts

  guessed = run(true, true, timeout_means_failed: true)
  wrong = guessed.reconcile["charged, marked failed"]
  failed = guessed.order_of.each_key.count { |p| guessed.status(p) == "Failed" }
  puts "[2/3] The provider didn't answer. Did the charge happen? Two ways to handle it:"
  puts "      call it a failure:          #{format_commas(failed)} orders marked failed; " \
       "#{format_commas(wrong.length)} of those customers were charged"
  retried = services["shop to API to provider"].reconcile
  puts "      retry it with the same key: #{retried.values.sum(&:length)} " \
       "mismatches: a lost request is resent, a lost reply replayed"
  puts

  worst = services["none"]
  before = worst.reconcile
  history = worst.order_of.keys.each_with_object({}) { |p, h| h[p] = worst.ledger.read(p) } # to prove nothing is edited
  before.each_value do |charges|
    charges.each { |charge| worst.refund(charge) }
  end
  refunded = before.values.flatten.sum(&:amount)
  streams = worst.order_of.keys + before.values.flatten.map { |charge| worst.class.refund_stream(charge) }
  events_after = streams.sum { |stream| worst.ledger.read(stream).length }
  kept = history.all? { |p, old| worst.ledger.read(p)[0, old.length] == old }
  events_before = history.values.sum(&:length)
  puts "[3/3] Nightly reconciliation on the no-keys system: refund every charge the ledger can't explain"
  puts "      before: #{format_commas(before.values.sum(&:length))} unexplained charges; refunded #{dollars(refunded)}"
  puts "      after:  #{worst.reconcile.values.sum(&:length)} unexplained charges; " \
       "ledger grew from #{format_commas(events_before)} to #{format_commas(events_after)} events, " \
       "#{kept ? 'none edited' : 'SOME EDITED'}"
  puts

  twice = services.transform_values { |service| service.reconcile["charged twice"].map(&:order).uniq.length }
  twice["none"] = before["charged twice"].map(&:order).uniq.length # counted before refunds
  puts "RESULT: orders charged more than once: #{format_commas(twice['none'])} without keys, " \
       "#{format_commas(twice['shop to API only'])} with keys at the API alone,"
  puts "        #{twice['shop to API to provider']} with the same key passed on to the " \
       "provider. Calling a timeout a failure"
  puts "        charged #{format_commas(wrong.length)} customers for failed orders. Reconciling refunded " \
       "all #{format_commas(before.values.sum(&:length))} extra charges."
end

main if __FILE__ == $PROGRAM_NAME
