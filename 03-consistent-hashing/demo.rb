# frozen_string_literal: true

# Demo: what happens to 10,000 keys when you add a fifth server.
#
# SIMULATION: the "servers" are just names, and no data really moves. We compute where every key
# lives before and after, and count the differences. Output is the same on every run.

require "open3"
require "rbconfig"
require_relative "consistent_hashing"

KEYS = (0...10_000).map { |n| "user:#{n}" }.freeze
SERVERS = %w[cache-a cache-b cache-c cache-d].freeze
NEW_SERVER = "cache-e"

# Run `"user:42".hash` in a fresh Ruby process.
def builtin_hash_in_new_process
  out, status = Open3.capture2(RbConfig.ruby, "-e", 'puts "user:42".hash')
  raise "ruby subprocess failed" unless status.success?

  out.strip.to_i
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def main
  count = SERVERS.length + 1 # servers once the new one joins
  puts "SIMULATION: #{format_commas(KEYS.length)} keys spread over #{SERVERS.length} " \
       "cache servers, then one more is added"
  puts

  puts "[1/3] Why not Ruby's built-in String#hash? Same key, two processes:"
  2.times do |i|
    h = builtin_hash_in_new_process
    puts "      process #{i + 1}: \"user:42\".hash = #{h} (% 4 = #{h % 4})"
  end
  puts "      Each process salts String hashes differently, so two app servers would disagree"
  puts "      about where a key lives. This chapter uses MD5 instead: same answer everywhere."
  puts

  total = KEYS.length
  before = KEYS.each_with_object({}) { |key, h| h[key] = ConsistentHashing.modulo_node(key, SERVERS) }
  after = KEYS.each_with_object({}) { |key, h| h[key] = ConsistentHashing.modulo_node(key, SERVERS + [NEW_SERVER]) }
  naive_moved = KEYS.count { |key| before[key] != after[key] }

  ring = HashRing.new(vnodes_per_node: 100)
  SERVERS.each { |server| ring.add_node(server) }
  ring_before = KEYS.each_with_object({}) { |key, h| h[key] = ring.node_for(key) }
  ring.add_node(NEW_SERVER)
  ring_after = KEYS.each_with_object({}) { |key, h| h[key] = ring.node_for(key) }
  moved = KEYS.select { |key| ring_before[key] != ring_after[key] }
  moved_to_new = moved.count { |key| ring_after[key] == NEW_SERVER }

  puts "[2/3] Add server number #{count}. How many keys now live somewhere else?"
  puts format("      %-24s%12s%9s", "method", "keys moved", "share")
  puts format("      %-24s%12s%8.1f%%", "hash(key) % N", format_commas(naive_moved), naive_moved.to_f / total * 100)
  puts format("      %-24s%12s%8.1f%%", "hash ring, 100 vnodes", format_commas(moved.length), moved.length.to_f / total * 100)
  puts format("      The ideal is 1/%d = %.0f%%. Of the ring's moved keys, %s went to the new server",
              count, 100.0 / count, format_commas(moved_to_new))
  puts "      and #{moved.length - moved_to_new} moved between old servers."
  puts

  puts "[3/3] Why virtual nodes? Keys per server (#{count} servers, ideal " \
       "#{format_commas(total / count)} each):"
  puts format("      %-16s%8s%8s%14s", "vnodes/server", "fewest", "most", "most / ideal")
  worst = {}
  [1, 10, 100, 1000].each do |vnodes|
    sized = HashRing.new(vnodes_per_node: vnodes)
    (SERVERS + [NEW_SERVER]).each { |server| sized.add_node(server) }
    counts = KEYS.map { |key| sized.node_for(key) }.tally
    worst[vnodes] = counts.values.max.to_f / (total.to_f / count)
    puts format("      %-16d%8s%8s%13.2fx",
                vnodes,
                format_commas(counts.values.min),
                format_commas(counts.values.max),
                worst[vnodes])
  end
  puts
  puts format("RESULT: adding a server moved %.0f%% of keys with hash %% N and %.0f%% with a hash ring.",
              naive_moved.to_f / total * 100, moved.length.to_f / total * 100)
  puts format("        With 1 point per server the busiest server got %.2fx its fair share; with 100, %.2fx.",
              worst[1], worst[100])
end

main if __FILE__ == $PROGRAM_NAME
