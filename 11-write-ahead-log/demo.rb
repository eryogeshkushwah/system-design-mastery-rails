# frozen_string_literal: true

# Demo: crash a key-value store in three different ways and recover it from its log.
#
# SIMULATION: the files are real (in a temporary folder that is deleted afterwards), but the
# "crashes" are simulated: we drop the store object without closing it properly, or damage the
# log file's bytes the way a crash mid-write or a bad disk sector would. Output is the same on
# every run.

require "pathname"
require "tmpdir"
require_relative "write_ahead_log"

DAMAGED_BYTE = 30 # part 2: which byte of the log a bad disk flips (30 is inside record 1)
WRITES = 2_000    # part 3: many writes to few keys, so the log outgrows the data
KEYS = 50

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

# Simulate a crash: the process dies; nothing in memory survives. (We close the file
# handle only so the operating system lets us reopen it, which matters on Windows.)
def crash(store)
  store.close
end

def main
  puts "SIMULATION: real files in a temporary folder; crashes are simulated"
  puts

  kept = nil
  replay_before = 0
  after_replayed = 0

  Dir.mktmpdir do |folder|
    directory = Pathname.new(folder)

    store = WriteAheadLog::KeyValueStore.new(directory)
    (1..5).each { |n| store.set("user:#{n}", "balance=#{n * 10}") }
    store.delete("user:3")
    expected = store.data.dup
    crash(store)
    store = WriteAheadLog::KeyValueStore.new(directory)
    puts "[1/3] 5 writes and 1 delete, then the process crashes"
    puts "      recovered: replayed #{store.replayed} records -> #{store.data.length} keys, " \
         "identical to before: #{store.data == expected}"
    puts

    wal = directory / "wal.log"
    size = wal.size
    store.set("user:6", "balance=60")
    torn_at = size + (wal.size - size) / 2
    crash(store)
    File.truncate(wal, torn_at) # the power went out halfway through the last append
    store = WriteAheadLog::KeyValueStore.new(directory)
    puts "[2/3] Crash halfway through writing a 7th record (a torn write)"
    puts "      recovered: replayed #{store.replayed} records, discarded " \
         "#{store.discarded_bytes} bytes of half-written junk at the end"
    puts "      user:6 present: #{store.data.key?('user:6')} (it was never fully written, " \
         "so it was never acknowledged)"

    store.set("user:6", "balance=60")
    crash(store)
    total = WriteAheadLog::Log.read_valid(wal)[0].length
    raw = File.binread(wal)
    raw.setbyte(DAMAGED_BYTE, raw.getbyte(DAMAGED_BYTE) ^ 0xFF) # one damaged byte
    File.binwrite(wal, raw)
    begin
      damaged = WriteAheadLog::KeyValueStore.new(directory)
      kept = damaged.replayed
      damaged.close
    rescue WriteAheadLog::CorruptLogError
      kept = nil
    end

    if kept.nil?
      puts "      Separately: flip one byte inside record 1 of #{total}. That's not a torn write:"
      puts "      there are good records after it. The store refused to start, and the log is still " \
           "#{format_commas(wal.size)} bytes:"
      puts "      nothing was deleted. (Cutting at the damage would have thrown away " \
           "#{total - 1} good records.)"
    else
      where = DAMAGED_BYTE == -1 ? "the last byte" : "byte #{DAMAGED_BYTE}"
      puts "      Separately: flip #{where} of the log. The damage reaches the end, so it looks"
      puts "      exactly like a torn write: the store started with #{kept} of #{total} records, " \
           "and the last"
      puts "      record was cut off."
    end
    puts

    fresh = directory / "fresh"
    fresh.mkdir
    store = WriteAheadLog::KeyValueStore.new(fresh, sync: false) # skip fsync: thousands of syncs are slow
    WRITES.times { |n| store.set("counter:#{n % KEYS}", n.to_s) }
    log_bytes = (fresh / "wal.log").size
    crash(store)
    before = WriteAheadLog::KeyValueStore.new(fresh, sync: false)
    replay_before = before.replayed
    before.checkpoint
    snapshot_bytes = (fresh / "snapshot.json").size
    crash(before)
    after = WriteAheadLog::KeyValueStore.new(fresh, sync: false)
    after_replayed = after.replayed
    puts "[3/3] #{format_commas(WRITES)} writes to #{format_commas(KEYS)} keys. Recovery time " \
         "grows with the log, not the data:"
    puts "      before checkpoint: log #{format_commas(log_bytes)} bytes, recovery replays " \
         "#{format_commas(replay_before)} records"
    puts "      after checkpoint:  snapshot #{format_commas(snapshot_bytes)} bytes, recovery " \
         "replays #{after.replayed} records, #{format_commas(after.data.length)} keys"
    after.close
  end
  puts

  if kept.nil?
    puts "RESULT: every acknowledged write survived the crashes; the half-written record was"
    puts "        cut off, damage mid-log stopped recovery instead of deleting data; and a"
  else
    puts "RESULT: the crashes lost nothing acknowledged, but the damaged last record looked"
    puts "        like a torn write and was cut off: user:6, acknowledged, is gone; and a"
  end
  puts "        checkpoint cut recovery from #{format_commas(replay_before)} replayed records " \
       "to #{after_replayed}."
end

main if __FILE__ == $PROGRAM_NAME
