# frozen_string_literal: true

# Run the chat app: ordering across servers, retries on a bad network, and flaky phones.

require "set"
require_relative "chat_service"

PAIRS = 1_000
SKEW = 0.080 # chat-2's clock runs 80 ms behind chat-1's
MESSAGES = 2_000
REQUEST_LOSS = 0.2
REPLY_LOSS = 0.2
MEMBERS = 100
GROUP_MESSAGES = 300
OFFLINE = 20
CRASH = 0.05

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

# Replies sorted above their question: by server timestamp, and by sequence number.
def ordering(rng)
  clock = SimulatedClock.new
  service = Designs::ChatApp::ChatService.new({ "chat-1" => 0.0, "chat-2" => -SKEW }, clock: clock)
  by_time = 0
  by_seq = 0
  PAIRS.times do |n|
    service.create("dm-#{n}", ["ana-#{n}", "ben-#{n}"])
    clock.now += 1.0
    question = service.send_message("ana-#{n}", "dm-#{n}", "lunch?", "q", via: "chat-1")
    clock.now += rng.rand(0.020..0.500) # ben answers 20 to 500 ms later
    reply = service.send_message("ben-#{n}", "dm-#{n}", "yes!", "r", via: "chat-2")
    by_time += 1 if reply.sent_at < question.sent_at
    by_seq += 1 if reply.seq < question.seq
  end
  [by_time, by_seq]
end

# [send attempts, messages stored] for MESSAGES messages on a lossy network.
def flaky_network(dedupe)
  rng = Random.new(11) # same losses for both runs
  clock = SimulatedClock.new
  service = Designs::ChatApp::ChatService.new({ "chat-1" => 0.0 }, clock: clock, dedupe_retries: dedupe)
  service.create("group", %w[ana ben cat])
  attempts = 0
  MESSAGES.times do |n|
    loop do
      attempts += 1
      clock.now += 0.5
      next if rng.rand < REQUEST_LOSS # lost on the way in: nothing happened, so the phone resends

      service.send_message("ana", "group", "message #{n}", "ana-msg-#{n}", via: "chat-1")
      break if rng.rand >= REPLY_LOSS # the phone got its ack
      # Lost on the way back: stored, but the phone can't know that. It resends.
    end
  end
  [attempts, service.history("ana", "group").length]
end

def group_delivery(rng)
  clock = SimulatedClock.new
  service = Designs::ChatApp::ChatService.new({ "chat-1" => 0.0 }, clock: clock, visibility_timeout: 30.0)
  users = Array.new(MEMBERS) { |n| "user-#{n}" }
  service.create("team", users)
  phones = users.each_with_object({}) { |user, map| map[user] = Designs::ChatApp::Phone.new(service, user) }
  away = Set.new(users.sample(OFFLINE, random: rng)) # these phones are off for the first half
  GROUP_MESSAGES.times do |n|
    clock.now += 2.0
    phones[users.sample(random: rng)].send_message("team", "message #{n}", "m#{n}", via: "chat-1")
    phones.each do |user, phone|
      next if (away.include?(user) && n < GROUP_MESSAGES / 2) || rng.rand < 0.7

      phone.sync { rng.rand < CRASH }
    end
  end
  clock.now += 60.0 # past the visibility timeout: every unacked notice is visible again
  phones.each_value(&:sync)
  [service, phones]
end

def main
  puts "SIMULATION: an in-memory chat app built from chapters 06 and 13"
  puts

  rng = Random.new(42)
  by_time, by_seq = ordering(rng)
  puts "[1/3] #{format_commas(PAIRS)} chats: ana asks on chat-1, ben replies 20 to 500 ms later on chat-2,"
  puts format("      whose clock runs %.0f ms behind. Replies sorted ABOVE the question:", SKEW * 1000)
  puts format("      by server timestamp: %s (%.1f%%); by sequence number: %d",
              format_commas(by_time), by_time.to_f / PAIRS * 100, by_seq)
  puts

  runs = { false => flaky_network(false), true => flaky_network(true) }
  attempts = runs[true][0]
  puts format("[2/3] ana sends %s messages; %.0f%% of requests and %.0f%% of replies are lost,",
              format_commas(MESSAGES), REQUEST_LOSS * 100, REPLY_LOSS * 100)
  puts "      so her phone resends: #{format_commas(attempts)} attempts in all. Messages stored:"
  [[false, "without client_message_id"], [true, "with client_message_id"]].each do |dedupe, label|
    stored = runs[dedupe][1]
    puts format("      %-26s %6s  (%s duplicates)",
                label, format_commas(stored), format_commas(stored - MESSAGES))
  end
  puts

  service, phones = group_delivery(rng)
  sent = GROUP_MESSAGES * (MEMBERS - 1)
  handed_out = phones.values.sum(&:notices)
  stale = phones.values.sum(&:stale_notices)
  complete = phones.count { |user, phone| phone.shown["team"] == service.history(user, "team") }
  reads = phones.values.sum(&:log_reads)
  puts "[3/3] A group of #{MEMBERS} sends #{GROUP_MESSAGES} messages. #{OFFLINE} phones are " \
       "offline for the first half,"
  puts format("      and every phone crashes before acking %.0f%% of the notices it handles", CRASH * 100)
  puts "      notices sent: #{format_commas(sent)}; handed out: #{format_commas(handed_out)} " \
       "(#{format_commas(handed_out - sent)} redelivered after a crash)"
  puts "      notices already covered by an earlier log read, dropped: #{format_commas(stale)}"
  puts "      log reads: #{format_commas(reads)} (each one fetches every message missing from the screen)"
  puts "      phones showing every message exactly once, in order: #{complete} of #{MEMBERS}"
  puts
  puts format("RESULT: timestamps from two clocks misordered %.1f%% of replies; sequence numbers, %d.",
              by_time.to_f / PAIRS * 100, by_seq)
  puts "        Without deduplication, retries stored #{format_commas(runs[false][1] - MESSAGES)} " \
       "duplicate messages; with it, #{runs[true][1] - MESSAGES}."
  puts "        #{format_commas(handed_out - sent)} redelivered notices later, #{complete} of #{MEMBERS} " \
       "phones show every message once, in order."
end

main if __FILE__ == $PROGRAM_NAME
