# frozen_string_literal: true

# Demo: replicate writes, crash the leader, partition the cluster, then run 200 chaos tests.
#
# SIMULATION: five nodes in one process, a network that is a lookup table, and time in 10 ms
# ticks. Crashes and partitions are scheduled by seeded random generators, so the output is the
# same on every run.

require_relative "raft"

RUNS = 200
STEPS = 600

def settle(cluster, ticks: 20)
  ticks.times { cluster.tick }
end

def leader_of(cluster)
  cluster.run_until_leader(2000)
  cluster.leaders[0][0]
end

def format_logs(cluster, node_ids)
  node_ids.map do |i|
    entries = cluster.logs[i].map { |e| e.command.split.last }.join(",")
    "n#{i}:#{entries.empty? ? '-' : entries}"
  end.join("  ")
end

# Random crashes, restarts, partitions and writes. Returns [violations, entries applied].
def chaos(seed, check_log_on_vote:)
  rng = Random.new(seed)
  cluster = RaftConsensus::RaftCluster.new(5, Random.new(seed * 7 + 1), check_log_on_vote: check_log_on_vote)
  STEPS.times do |step|
    if (step % 5).zero?
      cluster.leaders.each do |leader_id, _|
        cluster.propose(leader_id, "set k=#{step}")
      end
    end
    roll = rng.rand
    if roll < 0.02
      cluster.nodes[rng.rand(cluster.nodes.length)].alive = false
    elsif roll < 0.05
      cluster.nodes.each { |node| node.alive = true } # restarts keep their log: Raft stores it on disk
    elsif roll < 0.07
      ids = (0...5).to_a.shuffle(random: rng)
      cut = rng.rand(1..4)
      cluster.partition(ids[0...cut], ids[cut..])
    elsif roll < 0.09
      cluster.heal
    end
    cluster.tick
  end
  [RaftConsensus.safety_violations(cluster), cluster.applied.values.map(&:length).max]
end

def main
  puts "SIMULATION: 5 nodes in one process, 10 ms ticks, seeded crashes and partitions"
  puts

  cluster = RaftConsensus::RaftCluster.new(5, Random.new(4))
  leader = leader_of(cluster)
  ["set x=1", "set x=2", "set y=7"].each { |command| cluster.propose(leader, command) }
  settle(cluster)
  puts "[1/4] Leader n#{leader} replicates 3 writes"
  puts "      logs: #{format_logs(cluster, (0...5).to_a)}"
  puts "      committed on every node: #{cluster.commit_index.values.uniq.sort} " \
       "-> every node applied #{cluster.applied[0].inspect}"
  puts

  lost_index = cluster.propose(leader, "set z=9") # appended, but never replicated...
  cluster.nodes[leader].alive = false # ...because the leader dies before its next heartbeat
  new_leader = leader_of(cluster)
  cluster.propose(new_leader, "set z=5")
  settle(cluster)
  before = format_logs(cluster, [leader])
  cluster.nodes[leader].alive = true
  settle(cluster)
  puts "[2/4] n#{leader} appends 'set z=9' at index #{lost_index}, then crashes before " \
       "sending it to anyone"
  puts "      n#{new_leader} is elected and commits 'set z=5'. n#{leader} restarts with #{before}"
  puts "      after catching up: #{format_logs(cluster, [leader])}"
  puts "      z=9 was never committed, so no client was ever told it succeeded"
  puts

  old = leader_of(cluster)
  others = cluster.nodes.map(&:id).reject { |id| id == old }
  cluster.partition([old, others[0]], others[1..])
  accepted = [1, 2].map { |n| cluster.propose(old, "set w=#{n}") }
  settle(cluster, ticks: 60)
  stuck = cluster.commit_index[old]
  majority_leader = cluster.leaders.map(&:first).find { |i| i != old }
  cluster.propose(majority_leader, "set w=100")
  settle(cluster)
  cluster.heal
  settle(cluster)
  kept = cluster.logs[old].map(&:command)
  puts "[3/4] Partition: old leader n#{old} + n#{others[0]} (2 of 5) vs the other 3"
  puts "      n#{old} accepted writes at indexes #{accepted.inspect} but its commit index stayed at " \
       "#{stuck}: no majority"
  puts "      the majority elected n#{majority_leader} and committed 'set w=100'."
  puts "      After healing, n#{old} #{kept.include?('set w=1') ? 'kept' : 'discarded'} its 2 " \
       "uncommitted writes;"
  puts "      every node applied the same #{cluster.applied[old].length} commands: " \
       "#{RaftConsensus.safety_violations(cluster).zero?}"
  puts

  puts "[4/4] #{RUNS} chaos runs: #{STEPS} ticks each of random crashes, restarts, " \
       "partitions and writes"
  puts "      Unsafe run = two nodes applied different commands at the same log position."
  puts format("      %-40s%14s", "vote rule", "unsafe runs")
  results = {}
  [
    ["Raft: candidate's log must be current", true],
    ["ignore the logs when voting", false]
  ].each do |label, check|
    outcomes = (0...RUNS).map { |seed| chaos(seed, check_log_on_vote: check) }
    results[check] = outcomes.count { |violations, _| violations > 0 }
    puts format("      %-40s%14d", label, results[check])
  end
  puts

  puts "RESULT: committed writes survived a leader crash and a partition. In #{RUNS} chaos " \
       "runs Raft's"
  puts "        voting rule allowed #{results[true]} safety violations; without it, " \
       "#{results[false]} runs ended with nodes"
  puts "        disagreeing about what had been committed."
end

main if __FILE__ == $PROGRAM_NAME
