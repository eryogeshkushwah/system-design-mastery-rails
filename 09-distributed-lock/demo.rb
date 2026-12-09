# frozen_string_literal: true

# Demo: two classic distributed-lock bugs, and the fixes that stop them.
#
# SIMULATION: one in-memory lock service, in-memory storage, and a clock we move by hand. A
# "GC pause" is simply the clock jumping forward while a client does nothing. Output is the same
# on every run.

require_relative "distributed_lock"

TTL = 10.0   # seconds
PAUSE = 15.0 # part 3: how long A freezes (a GC pause) while it holds the lock

class SimulatedClock
  attr_accessor :now

  def initialize
    @now = 0.0
  end

  def call
    @now
  end
end

# A's lease expires, B takes the lock, then A 'releases'. Who holds it afterwards?
def release_bug(safe:)
  clock = SimulatedClock.new
  locks = DistributedLock::LockService.new(clock: clock)
  lease_a = locks.acquire("invoice-7", "A", TTL)
  clock.now = 12.0 # A was slow; its lease expired at t=10
  locks.acquire("invoice-7", "B", TTL)
  if safe
    locks.release(lease_a)
  else
    locks.release_unchecked("invoice-7")
  end
  working = ["B"] # B still thinks it holds the lock
  working << "C" unless locks.acquire("invoice-7", "C", TTL).nil?
  working
end

# [B's write went through (or nil if B never got the lock), A's write, final file]
def gc_pause(check_tokens:)
  clock = SimulatedClock.new
  locks = DistributedLock::LockService.new(clock: clock)
  storage = DistributedLock::FencedStorage.new(check_tokens: check_tokens)
  lease_a = locks.acquire("report", "A", TTL)
  clock.now = PAUSE # A is frozen in a GC pause; its lease expires at t=TTL
  lease_b = locks.acquire("report", "B", TTL)
  b_wrote = lease_b.nil? ? nil : storage.write("report.csv", "written by B", token: lease_b.token)
  clock.now = PAUSE + 1 # A wakes up, still believing it holds the lock
  stale = clock.call >= lease_a.expires_at # A's lease ran out while it was frozen
  a_wrote = storage.write("report.csv", "written by A#{stale ? ' (stale)' : ''}", token: lease_a.token)
  [b_wrote, a_wrote, storage.data["report.csv"]]
end

def main
  puts format("SIMULATION: one lock service, lease TTL %g s, simulated clock", TTL)
  puts

  clock = SimulatedClock.new
  locks = DistributedLock::LockService.new(clock: clock)
  first = locks.acquire("job", "A", TTL)
  refused = locks.acquire("job", "B", TTL)
  clock.now = TTL
  after = locks.acquire("job", "B", TTL)
  puts "[1/3] Leases"
  puts "      t=0:  A acquires 'job' -> token #{first.token}; B tries -> " \
       "#{refused.nil? ? 'refused' : 'granted'}"
  puts "      t=10: A never renewed, the lease expired; B tries again -> token #{after.token}"
  puts

  puts "[2/3] A's lease expired and B took the lock. Then A 'releases' it."
  [
    ["DEL without checking the owner", false],
    ["release only if token matches", true]
  ].each do |label, safe|
    working = release_bug(safe: safe)
    puts format("      %-32s -> working at once: %s", label, working.join(", "))
  end
  puts

  puts format("[3/3] A pauses for %g s while holding the lock (TTL %g s). B tries to take it and write.",
              PAUSE, TTL)
  puts "      A wakes up and writes too:"
  outcome = {}
  b_got_lock = true
  [
    ["storage ignores tokens", false],
    ["storage checks tokens", true]
  ].each do |label, check|
    b_wrote, a_wrote, final = gc_pause(check_tokens: check)
    outcome[check] = final
    b_got_lock = !b_wrote.nil?
    b_said = b_wrote.nil? ? "B never got the lock" : "B's write #{b_wrote ? 'ok' : 'rejected'}"
    puts format("      %-24s %s, A's write %s -> file says '%s'",
                label, b_said, a_wrote ? "ok" : "rejected", final)
  end
  puts
  unless b_got_lock
    puts "RESULT: the pause ended before the lease did, so B never got the lock and only A"
    puts "        wrote. Safe this time, but nothing bounds how long a real pause can last."
    return
  end
  puts "RESULT: a lease alone did not stop two clients writing. Without fencing, the file"
  puts "        ended up '#{outcome[false]}'. With fencing tokens the stale"
  puts "        write was rejected and the file says '#{outcome[true]}'."
end

main if __FILE__ == $PROGRAM_NAME
