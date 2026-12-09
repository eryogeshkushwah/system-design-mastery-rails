# frozen_string_literal: true

# Demo: how fast gossip spreads, how it survives loss and crashes, and how it detects deaths.
#
# SIMULATION: every node lives in one process, a "message" is a hash copy, message loss is a
# seeded coin flip, and time is counted in rounds. Output is the same on every run.

require "set"
require_relative "gossip"

FANOUT = 1 # peers each node gossips with per round
LOSS = 0.3     # part 2: share of messages lost
CRASHED = 0.2  # part 2: share of nodes crashed
TIMEOUTS = [2, 6].freeze # part 3: a short and a long failure-detection timeout, in rounds

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def spread(size, loss: 0.0, crashed: 0.0)
  rng = Random.new(size)
  cluster = GossipProtocol::Cluster.new(size, rng, fanout: FANOUT, loss: loss, heartbeats: false)
  cluster.nodes[1..].sample((size * crashed).to_i, random: rng).each { |node| node.alive = false }
  cluster.set(0, "config", "v2")
  rounds = cluster.rounds_until_all_know("config", "v2")
  [rounds, cluster.messages]
end

def main
  puts "SIMULATION: nodes in one process, messages are hash copies, time is in rounds"
  puts

  plural = FANOUT > 1 ? "s" : ""
  puts "[1/3] One node learns 'config = v2'. Each node gossips with #{FANOUT} random peer#{plural} per round."
  puts format("      %8s%24s%13s%19s", "nodes", "rounds until all know", "log2(nodes)", "messages per node")
  results = {}
  [10, 100, 1000, 10_000].each do |size|
    rounds, messages = spread(size)
    results[size] = [rounds, messages.to_f / size]
    puts format("      %8s%24d%13.1f%19.1f",
                format_commas(size), rounds, Math.log2(size), messages.to_f / size)
  end
  puts

  clean, = spread(1000)
  lossy, = spread(1000, loss: LOSS, crashed: CRASHED)
  puts format("[2/3] 1,000 nodes again, but %.0f%% of messages are lost and %.0f%% of nodes have crashed",
              LOSS * 100, CRASHED * 100)
  puts "      rounds until every live node knows: #{lossy} (vs #{clean} with no failures)"
  puts

  puts "[3/3] Failure detection: node 7 of 50 crashes at round 20. Each node suspects a peer"
  puts "      whose heartbeat counter hasn't risen for more than `timeout` rounds."
  puts "      With 20% message loss, how many (observer, healthy peer) pairs were ever"
  puts "      wrongly suspected? #{format_commas(50 * 49)} pairs are possible."
  puts format("      %9s%17s%13s%13s", "timeout", "first to notice", "all noticed", "wrong pairs")
  detection = {}
  TIMEOUTS.each do |timeout|
    cluster = GossipProtocol::Cluster.new(50, Random.new(9), fanout: FANOUT, loss: 0.2, timeout: timeout)
    wrong = Set.new
    noticed = {}
    60.times do
      cluster.nodes[7].alive = false if cluster.round == 20
      cluster.tick
      dead = Set.new(cluster.nodes.reject(&:alive).map(&:id))
      cluster.nodes.each do |node|
        next unless node.alive

        suspected = cluster.suspects(node.id)
        (suspected - dead).each { |peer| wrong.add([node.id, peer]) } # healthy, suspected
        noticed[node.id] = cluster.round if dead.include?(7) && suspected.include?(7) && !noticed.key?(node.id)
      end
    end
    false_alarms = wrong.size
    first = noticed.values.min - 20
    last = noticed.values.max - 20
    detection[timeout] = [first, last, false_alarms]
    puts format("      %9d%17s%13s%13s",
                timeout, "+#{first} rounds", "+#{last} rounds", format_commas(false_alarms))
  end
  puts

  rounds_10k, per_node_10k = results[10_000]
  puts format("RESULT: 10,000 nodes learned an update in %d rounds, each node sending %.0f messages",
              rounds_10k, per_node_10k / rounds_10k)
  puts format("        a round, and the rumour still spread with %.0f%% loss and %.0f%% of nodes dead.",
              LOSS * 100, CRASHED * 100)
  short = detection[TIMEOUTS[0]]
  long = detection[TIMEOUTS[1]]
  puts "        A short timeout noticed the crash sooner (+#{short[0]} vs +#{long[0]} rounds) but wrongly"
  puts "        suspected #{format_commas(short[2])} healthy pairs, against #{format_commas(long[2])} with the longer one."
end

main if __FILE__ == $PROGRAM_NAME
