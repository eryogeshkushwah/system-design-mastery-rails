# frozen_string_literal: true

# Demo: elect a leader, kill it, split the network, and see why timeouts are random.
#
# SIMULATION: five nodes in one process, a network that is a lookup table (so a "partition" is
# two groups that can't see each other), and time advanced in 10 ms ticks. Random timeouts come
# from a seeded generator, so the output is the same on every run.

require_relative "leader_election"

SIZE = 5

def describe_leaders(cluster)
  leaders = cluster.leaders
  return "none" if leaders.empty?

  leaders.map { |node, term| "node #{node} (term #{term})" }.join(", ")
end

# How many of `trials` fresh clusters fail to elect anyone within 2 s, and the average
# time to a leader among those that succeed.
def split_vote_trial(timeout_ms, trials)
  rng = Random.new(7)
  failed = 0
  times = []
  trials.times do
    took = LeaderElection::Cluster.new(SIZE, rng, timeout_ms: timeout_ms).run_until_leader(2000)
    if took.nil?
      failed += 1
    else
      times << took
    end
  end
  avg = times.empty? ? Float::NAN : times.sum / times.length.to_f
  [failed, avg]
end

def main
  puts "SIMULATION: #{SIZE} nodes in memory, 10 ms ticks, heartbeats every 50 ms, " \
       "election timeout 150-300 ms"
  puts

  cluster = LeaderElection::Cluster.new(SIZE, Random.new(5))
  took = cluster.run_until_leader(2000)
  first_id, = cluster.leaders[0]
  puts format("[1/4] Start-up: leader after %.0f ms -> %s", took, describe_leaders(cluster))

  50.times { cluster.tick }
  crash_at = cluster.now
  cluster.nodes[first_id].alive = false
  took = cluster.run_until_leader(2000)
  second_id, = cluster.leaders[0]
  puts format("[2/4] Node %d crashes at t=%.0f ms. New leader %.0f ms later -> %s",
              first_id, crash_at, took, describe_leaders(cluster))
  cluster.nodes[first_id].alive = true # it restarts as a follower and catches up
  30.times { cluster.tick }
  puts

  others = cluster.nodes.map(&:id).reject { |id| id == second_id }
  minority = [second_id, others[0]]
  majority = others[1..]
  cluster.partition(minority, majority)
  100.times { cluster.tick }
  during = describe_leaders(cluster)
  cluster.heal
  10.times { cluster.tick }
  puts "[3/4] Partition: nodes #{minority.sort} cut off from #{majority.sort} for 1 s"
  puts "      during: nodes that believe they lead: #{during}"
  puts "      after healing: #{describe_leaders(cluster)}"
  has_majority = majority.length > SIZE / 2
  puts "      The old leader never lost its belief while cut off. It only stepped down when it"
  if has_majority
    puts "      saw a higher term. Its side had #{minority.length} of #{SIZE} votes, so it could " \
         "not have been elected."
  else
    puts "      saw a higher term. Each side had #{minority.length} of #{SIZE} votes: neither " \
         "could elect anyone."
  end
  puts

  trials = 100
  fixed_failed, = split_vote_trial([150, 150], trials)
  random_failed, random_avg = split_vote_trial([150, 300], trials)
  puts "[4/4] #{trials} fresh clusters each: can they elect anyone within 2 s?"
  puts format("      %-22s%10s%20s", "election timeout", "no leader", "avg time to leader")
  puts format("      %-22s%10d%20s", "fixed 150 ms", fixed_failed, "-")
  puts format("      %-22s%10d%17.0f ms", "random 150-300 ms", random_failed, random_avg)
  puts
  puts format("RESULT: a crashed leader was replaced in %.0f ms. During the partition %s",
              took, has_majority ? "two nodes" : "neither side")
  if has_majority
    puts "        believed they led, in different terms; only the majority side could act."
  else
    puts "        had a majority, so no new leader was elected: the cluster could not act."
  end
  puts "        With identical timeouts, #{fixed_failed} of #{trials} clusters never elected " \
       "anyone: every vote split."
end

main if __FILE__ == $PROGRAM_NAME
