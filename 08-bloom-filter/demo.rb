# frozen_string_literal: true

# Demo: size a Bloom filter, measure its error rate, then overfill it.
#
# SIMULATION: the keys are generated strings; "disk reads" are counted, not performed. Output is
# the same on every run.

require_relative "bloom_filter"

CAPACITY = 20_000
TARGET = 0.01
PRESENT = (0...CAPACITY).map { |n| "user:#{n}" }.freeze
ABSENT = (0...CAPACITY).map { |n| "visitor:#{n}" }.freeze # never added

# Just the characters of the keys: the least any exact set could store.
def raw_key_bytes(keys)
  keys.sum { |key| key.encode("UTF-8").bytesize }
end

def measured_false_positive_rate(bloom)
  ABSENT.count { |key| bloom.include?(key) }.to_f / ABSENT.length
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def main
  puts "SIMULATION: #{format_commas(CAPACITY)} generated keys; disk reads are counted, not performed"
  puts

  puts "[1/3] How big is a filter for #{format_commas(CAPACITY)} keys?"
  puts format("      %-14s%9s%8s%11s", "target error", "bits/key", "hashes", "size")
  [0.1, 0.01, 0.001].each do |rate|
    bits, hashes = BloomFilter.optimal_size(CAPACITY, rate)
    puts format("      %-14s%9.1f%8d%8.1f KB",
                format("%.1f%%", rate * 100),
                bits.to_f / CAPACITY,
                hashes,
                bits.to_f / 8 / 1024)
  end
  puts "      For comparison, just the raw bytes of the keys: " \
       "#{format_commas((raw_key_bytes(PRESENT) / 1024.0).round)} KB, before any set overhead"
  puts

  bloom = BloomFilter.for_capacity(CAPACITY, TARGET)
  PRESENT.each { |key| bloom.add(key) }
  missed = PRESENT.count { |key| !bloom.include?(key) }
  measured = measured_false_positive_rate(bloom)
  puts format("[2/3] Add %s keys to a %g%% filter, then ask about %s keys never added",
              format_commas(CAPACITY), TARGET * 100, format_commas(ABSENT.length))
  puts "      false negatives (added keys reported missing): #{missed}"
  puts format("      false positives: measured %.2f%%, predicted %.2f%%",
              measured * 100, bloom.predicted_false_positive_rate * 100)
  puts "      disk reads for the #{format_commas(ABSENT.length)} missing keys: " \
       "#{format_commas((measured * ABSENT.length).round)} instead of #{format_commas(ABSENT.length)}"
  puts

  puts "[3/3] Keep adding past the capacity it was sized for"
  puts format("      %-14s%15s", "keys added", "measured error")
  overfilled = BloomFilter.for_capacity(CAPACITY, TARGET)
  added = 0
  rates = {}
  [1, 2, 5].each do |multiple|
    while added < CAPACITY * multiple
      overfilled.add("extra:#{added}")
      added += 1
    end
    rates[multiple] = measured_false_positive_rate(overfilled)
    puts format("      %-14s%14.2f%%", format_commas(added), rates[multiple] * 100)
  end
  puts
  puts format("RESULT: %.1f KB answered 'definitely not here' for %.0f%% of missing keys,",
              bloom.size_bytes / 1024.0, (1.0 - measured) * 100)
  puts "        with zero false negatives."
  puts format("        Overfilled 5x, the same filter was wrong %.0f%% of the time. Size it for your real count.",
              rates[5] * 100)
end

main if __FILE__ == $PROGRAM_NAME
