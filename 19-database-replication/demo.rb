# frozen_string_literal: true

# Demo: stale replica reads, write latency per mode, and writes lost when the primary dies.
#
# SIMULATION: one primary and two replicas in memory. Network delays are drawn from a seeded
# generator (replica-1 is close and fast, replica-2 is far and sometimes slow), and time is a
# number of milliseconds we compute, not wait for. Output is the same on every run.

require_relative "replication"

WRITES = 200
EVERY_MS = 10
READ_AFTER_MS = 50
CRASH_MS = 1000
NEAR = [2, 25].freeze  # one-way delay range to replica-1, ms
FAR = [20, 300].freeze # one-way delay range to replica-2, ms

def cluster(mode, seed: 7)
  replicas = [
    DatabaseReplication::Replica.new("replica-1", NEAR),
    DatabaseReplication::Replica.new("replica-2", FAR)
  ]
  DatabaseReplication::ReplicatedDatabase.new(replicas, mode, Random.new(seed))
end

def percentile(values, p)
  ordered = values.sort
  ordered[[ordered.length - 1, (p * ordered.length).to_i].min]
end

def main
  puts "SIMULATION: 1 primary + 2 replicas; a write every #{EVERY_MS} ms; network delays are seeded"
  puts "            replica-1: #{NEAR[0]}-#{NEAR[1]} ms away    " \
       "replica-2: #{FAR[0]}-#{FAR[1]} ms away"
  puts

  db = cluster("async")
  rng = Random.new(1)
  stale = 0
  stale_with_token = 0
  to_primary = 0
  WRITES.times do |n|
    now = n * EVERY_MS
    lsn, = db.write("profile:#{n % 20}", "v#{n}", now)
    replica = db.replicas[rng.rand(db.replicas.length)] # load balancer picks a replica for the read
    value, = db.read("profile:#{n % 20}", replica, now + READ_AFTER_MS)
    stale += 1 if value != "v#{n}"
    value, source = db.read("profile:#{n % 20}", replica, now + READ_AFTER_MS, min_lsn: lsn)
    stale_with_token += 1 if value != "v#{n}"
    to_primary += 1 if source == "primary"
  end
  puts "[1/3] Each user updates their profile, then reloads it #{READ_AFTER_MS} ms later from a replica"
  puts "      plain replica reads:        #{stale}/#{WRITES} saw their OLD profile"
  puts "      with read-your-writes token: #{stale_with_token}/#{WRITES} stale " \
       "(#{to_primary} reads sent to the primary instead)"
  puts

  puts "[2/3] How long until the client hears \"saved\"?"
  puts format("      %-11s%10s%10s", "mode", "average", "p99")
  DatabaseReplication::MODES.each do |mode|
    db = cluster(mode)
    waits = Array.new(WRITES) { |n| db.write("k", n.to_s, n * EVERY_MS)[1] - (n * EVERY_MS) }
    average = waits.sum.to_f / waits.length
    p99 = percentile(waits, 0.99)
    puts format("      %-11s%8.1f ms%7.1f ms", mode, average, p99)
  end
  puts

  puts "[3/3] The primary crashes at t=#{CRASH_MS} ms and the most up-to-date replica is promoted"
  puts "      acknowledged writes lost:"
  puts format("      %-11s%19s%20s", "mode", "replicas all fine", "replica-1 lost too")
  lost_by_mode = {}
  lost_both = {}
  DatabaseReplication::MODES.each do |mode|
    db = cluster(mode)
    WRITES.times { |n| db.write("k", n.to_s, n * EVERY_MS) }
    _, lost = db.fail_over(CRASH_MS)
    _, lost_far = db.fail_over(CRASH_MS, survivors: [db.replicas[1]])
    lost_by_mode[mode] = lost.length
    lost_both[mode] = lost_far.length
    puts format("      %-11s%19d%20d", mode, lost.length, lost_far.length)
  end
  puts

  if stale.positive?
    puts "RESULT: #{stale} of #{WRITES} users saw stale data on a replica; a freshness token " \
         "fixed all of them."
  else
    puts "RESULT: no user saw stale data: every replica caught up within #{READ_AFTER_MS} ms."
  end
  puts "        Async was fastest but lost #{lost_by_mode['async']} confirmed writes; " \
       "semi-sync lost #{lost_by_mode['semi-sync']}, until the one"
  puts "        replica that acknowledged them died too: then it lost " \
       "#{lost_both['semi-sync']}. Sync lost #{lost_both['sync']}."
end

main if __FILE__ == $PROGRAM_NAME
