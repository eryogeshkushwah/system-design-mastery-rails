# frozen_string_literal: true

# Demo: a bank account stored as events: history, time travel, a race, and snapshots.
#
# SIMULATION: the event store is an in-memory list per account, and the "two servers" are two
# objects in one process. Output is the same on every run.

require_relative "event_sourcing"

WITHDRAW = 60 # what each of the two racing servers tries to take out
EVENTS = 10_436 # deliberately not a multiple of SNAPSHOT_EVERY
SNAPSHOT_EVERY = 1000

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def main
  puts "SIMULATION: an in-memory event store; two 'servers' are two objects in one process"
  puts

  store = EventSourcing::EventStore.new
  stream = "account-7"
  store.append(stream, "Opened", 0, expected_version: 0)
  store.append(stream, "Deposited", 100, expected_version: 1)
  store.append(stream, "Withdrew", 30, expected_version: 2)
  store.append(stream, "Deposited", 50, expected_version: 3)
  store.append(stream, "Withdrew", 50, expected_version: 4)
  account = EventSourcing::Account.load(store, stream)

  puts "[1/4] The stored events, and the state they add up to"
  store.read(stream).each do |event|
    puts format("      v%d  %-10s%5d", event.version, event.kind, event.amount)
  end
  puts "      replayed -> balance #{account.balance} at version #{account.version}"
  puts

  then_state = EventSourcing::Account.load(store, stream, upto_version: 4)
  puts "[2/4] Time travel: the balance as of version 4 was #{then_state.balance}. A normal table"
  puts "      that stores only the latest balance can't answer that."
  puts

  puts "[3/4] Two servers both read version #{account.version} (balance #{account.balance}) " \
       "and both try to withdraw #{WITHDRAW}"
  finals = {}
  [["no version check", false], ["expected_version check", true]].each do |label, check|
    race = EventSourcing::EventStore.new
    store.read(stream).each { |e| race.append(stream, e.kind, e.amount, expected_version: nil) }
    server_a = EventSourcing::Account.load(race, stream)
    server_b = EventSourcing::Account.load(race, stream)
    outcomes = []
    [["A", server_a], ["B", server_b]].each do |name, view|
      begin
        if check
          view.withdraw(race, stream, WITHDRAW)
        else
          race.append(stream, "Withdrew", WITHDRAW, expected_version: nil)
        end
        outcomes << "#{name} ok"
      rescue EventSourcing::ConcurrencyError
        retry_view = EventSourcing::Account.load(race, stream) # re-read and decide again
        begin
          retry_view.withdraw(race, stream, WITHDRAW)
          outcomes << "#{name} ok after retry"
        rescue ArgumentError
          outcomes << "#{name} refused on retry (balance #{retry_view.balance})"
        end
      end
    end
    final = finals[check] = EventSourcing::Account.load(race, stream).balance
    puts format("      %-24s%s -> balance %d", label, outcomes.join(", "), final)
  end
  puts

  long_stream = "account-busy"
  long_store = EventSourcing::EventStore.new
  snapshots = EventSourcing::SnapshotStore.new(every: SNAPSHOT_EVERY)
  long_store.append(long_stream, "Opened", 0, expected_version: 0)
  live = EventSourcing::Account.load(long_store, long_stream)
  EVENTS.times do
    live.apply(long_store.append(long_stream, "Deposited", 1, expected_version: live.version))
    snapshots.maybe_save(long_stream, live)
  end
  full = EventSourcing::Account.load(long_store, long_stream)
  fast = EventSourcing::Account.load(long_store, long_stream, snapshot: snapshots.latest(long_stream))
  puts "[4/4] An account with #{format_commas(full.version)} events. Rebuilding its state:"
  puts "      from the first event:     replayed #{format_commas(full.events_applied)} events -> " \
       "balance #{format_commas(full.balance)}"
  puts "      from the latest snapshot: replayed #{format_commas(fast.events_applied)} events -> " \
       "balance #{format_commas(fast.balance)}"
  puts

  puts "RESULT: the balance was always derived from events, so history and time travel came"
  cut = "#{format_commas(full.events_applied)} events to #{format_commas(fast.events_applied)}."
  if finals[false] < 0
    puts "        free. Without a version check two withdrawals overdrew the account; with one,"
    puts "        the second was re-decided and refused. Snapshots cut a rebuild from"
    puts "        #{cut}"
  else
    puts "        free. Both withdrawals fit, so the version check only made B re-read " \
         "(balance #{finals[true]})."
    puts "        Snapshots cut a rebuild from #{cut}"
  end
end

main if __FILE__ == $PROGRAM_NAME
