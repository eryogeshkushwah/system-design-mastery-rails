# frozen_string_literal: true

# Demo: fan-out, a worker crash, a late ack, and a poison message.
#
# SIMULATION: queues live in memory, "workers" are plain method calls, and time is a clock we
# move by hand. Charging a card is a counter going up. Output is the same on every run.

require_relative "message_queue"

TIMEOUT = 30.0 # visibility timeout, in simulated seconds

class SimulatedClock
  attr_accessor :now

  def initialize(start = 0.0)
    @now = start.to_f
  end

  def call
    @now
  end
end

def main
  clock = SimulatedClock.new
  puts "SIMULATION: in-memory queues, simulated workers and a simulated clock"
  puts

  orders = MessageQueue::Topic.new("orders")
  email = MessageQueue::Queue.new("email", TIMEOUT, clock: clock)
  billing = MessageQueue::Queue.new("billing", TIMEOUT, clock: clock)
  orders.subscribe(email)
  orders.subscribe(billing)
  (1..3).each { |n| orders.publish("order #{n}") }
  puts "[1/3] Publish 3 orders to a topic with 2 subscribed queues"
  puts "      email queue: #{email.length} messages, billing queue: #{billing.length} messages."
  puts "      Each subscriber gets its own copy and reads at its own pace."
  puts

  puts format("[2/3] Billing worker A takes all 3 at t=0 (timeout %.0f s), charges them,", TIMEOUT)
  puts "      acks only the first, then crashes"
  charges = Hash.new(0)
  taken = Array.new(3) { billing.receive }
  taken.each { |message| charges[message.id] += 1 }
  billing.delete(taken[0].receipt)
  clock.now = 31.0
  redelivered = []
  while (message = billing.receive)
    redelivered << message
  end
  puts "      t=31: the other #{redelivered.length} became visible again. Worker B takes them:"
  redelivered.each do |message|
    puts "        #{message.id}  receive ##{message.receive_count}  receipt #{message.receipt}"
  end
  clock.now = 40.0
  late = billing.delete(taken[1].receipt)
  puts "      t=40: worker A comes back and acks with its old receipt #{taken[1].receipt}: " \
       "#{late ? 'accepted' : 'rejected'}"
  if late
    puts "            (nobody took it in between, so A's receipt is still the latest)"
  else
    puts "            (B owns that message now; A must not delete it out from under B)"
  end
  seen = charges.keys
  duplicates = 0
  charged_with_check = 0
  redelivered.each do |message|
    if seen.include?(message.id)
      duplicates += 1 # without the check, these get charged again
    else
      charged_with_check += 1 # with it, only unseen ids are charged
    end
    billing.delete(message.receipt)
  end
  puts "      Without an idempotency check: #{duplicates} cards charged twice. " \
       "With one: #{charged_with_check}."
  puts

  clock.now = 0.0
  dlq = MessageQueue::Queue.new("payments-dlq", TIMEOUT, clock: clock)
  payments = MessageQueue::Queue.new("payments", TIMEOUT, max_receives: 3, dead_letter: dlq, clock: clock)
  ["pay 10", "pay ???", "pay 25"].each { |body| payments.send(body) }
  puts "[3/3] 'pay ???' always fails. max_receives=3, then it goes to the dead-letter queue"
  4.times do
    outcome = "not received"
    while (message = payments.receive)
      if message.body == "pay ???"
        outcome = "failed, receive ##{message.receive_count}"
        next # no ack: it will come back after the timeout
      end
      payments.delete(message.receipt)
    end
    puts format("      t=%3.0f: 'pay ???' %-22s queue %d, dead-letter %d",
                clock.now, outcome, payments.length, dlq.length)
    clock.now += TIMEOUT + 1
  end
  puts
  puts "RESULT: a crash before the ack meant #{duplicates} messages were delivered twice;"
  puts "        only idempotent processing made that safe. The stale receipt could not"
  puts "        delete a message another worker owned, and the poison message left the"
  puts "        queue after #{payments.max_receives} receives instead of looping forever."
end

main if __FILE__ == $PROGRAM_NAME
