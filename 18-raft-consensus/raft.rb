# frozen_string_literal: true

# Raft log replication: make a cluster agree on one ordered list of commands.
#
# Chapter 10 elected a leader. That alone doesn't keep data safe: the leader must copy every
# write to the others, decide when a write is *committed* (safe to tell the client "done"), and a
# new leader must never lose a committed write. Raft does this with a replicated *log*: every
# node keeps the same list of commands in the same order, and applies them to its own copy of
# the data. Same commands, same order, same result everywhere.
#
# Reading order:
#   1. RaftConsensus::Entry, RaftCluster - each node's log; extends chapter 10's Cluster by requiring it.
#   2. RaftCluster#grants_vote?          - chapter 10's vote, plus Raft's rule: only vote for a
#                                          candidate whose log is at least as up to date as yours.
#   3. RaftCluster#send_heartbeats       - heartbeats now carry log entries (AppendEntries).
#   4. RaftCluster#advance_commit        - an entry is committed once a majority stores it.
#
# Terms used below:
#   index     - position in the log, counting from 1.
#   committed - stored on a majority. Raft guarantees a committed entry is never lost or
#               changed, even if leaders crash.
#   applied   - executed on a node's own copy of the data, strictly in log order.

# Reuse chapter 10's election by requiring it, not copying it.
require_relative "../10-leader-election/leader_election"

module RaftConsensus
  Entry = Data.define(:term, :command)

  class LeaderState
    attr_reader :next_index, :match_index

    def initialize(next_index = {}, match_index = {})
      @next_index = next_index   # next entry to send each follower
      @match_index = match_index # highest entry known stored there
    end
  end

  class RaftCluster < LeaderElection::Cluster
    attr_reader :logs, :commit_index, :applied, :check_log_on_vote

    def initialize(size, rng, check_log_on_vote: true)
      super(size, rng)
      @logs = @nodes.to_h { |n| [n.id, []] }
      @commit_index = @nodes.to_h { |n| [n.id, 0] } # entries 1..commit_index committed
      @applied = @nodes.to_h { |n| [n.id, []] }
      @check_log_on_vote = check_log_on_vote # false only to show why the rule exists
      @leading = {}
    end

    # ---- clients ----

    # Append a command at a node that believes it's leader. Returns its index, or nil.
    #
    # Appending is NOT committing: the client must wait until commit_index reaches it.
    def propose(leader_id, command)
      leader = @nodes[leader_id]
      return nil if !leader.alive || leader.role != LeaderElection::Role::LEADER

      @logs[leader_id] << Entry.new(term: leader.term, command: command)
      @leading[leader_id].match_index[leader_id] = @logs[leader_id].length
      @logs[leader_id].length
    end

    private

    # ---- election, with Raft's log check ----

    def up_to_date?(candidate, voter)
      # Compare last entries: a later term wins; same term, the longer log wins.
      last_key = ->(log) { [log.empty? ? 0 : log[-1].term, log.length] }
      (last_key.call(@logs[candidate.id]) <=> last_key.call(@logs[voter.id])) >= 0
    end

    def grants_vote?(voter, candidate)
      # Chapter 10's one-vote-per-term rule, plus: never elect someone missing entries you
      # have. Committed entries are on a majority, so every winner must have them.
      log_ok = !@check_log_on_vote || up_to_date?(candidate, voter)
      super && log_ok
    end

    def become_leader(node)
      # Start optimistic (every follower is assumed up to date) and back off on mismatch.
      size = @logs[node.id].length
      next_index = @nodes.to_h { |n| [n.id, size + 1] }
      match_index = @nodes.to_h { |n| [n.id, 0] }
      match_index[node.id] = size
      @leading[node.id] = LeaderState.new(next_index, match_index)
      super # chapter 10: become leader and announce it
    end

    # ---- replication ----

    def send_heartbeats(leader)
      super # chapter 10: terms, stepping down, timers
      return unless leader.role == LeaderElection::Role::LEADER

      state = @leading[leader.id]
      @nodes.each do |follower|
        next if follower.equal?(leader) || !reachable?(leader, follower)

        append_entries(leader, follower, state)
      end
      advance_commit(leader, state)
    end

    def append_entries(leader, follower, state)
      log = @logs[leader.id]
      theirs = @logs[follower.id]
      # Consistency check: the follower must hold the entry just before the new ones, with
      # the same term. If not, back up one entry and try again until the logs agree.
      previous = 0
      loop do
        previous = state.next_index[follower.id] - 1
        break if previous.zero? || (previous <= theirs.length && theirs[previous - 1].term == log[previous - 1].term)

        state.next_index[follower.id] = previous
      end
      # From the agreement point on, the leader's log wins: conflicting entries are replaced.
      @logs[follower.id] = (theirs[0...previous] || []) + (log[previous..] || [])
      state.match_index[follower.id] = log.length
      state.next_index[follower.id] = log.length + 1
      known = [@commit_index[leader.id], log.length].min
      @commit_index[follower.id] = [@commit_index[follower.id], known].max
      apply_entries(follower.id)
    end

    def advance_commit(leader, state)
      log = @logs[leader.id]
      log.length.downto(@commit_index[leader.id] + 1) do |index|
        # Only entries from the leader's own term are committed by counting copies; older
        # ones become committed along with them (Raft paper, section 5.4.2).
        break if log[index - 1].term != leader.term

        copies = @nodes.count { |n| state.match_index.fetch(n.id, 0) >= index }
        if copies > @nodes.length / 2
          @commit_index[leader.id] = index
          break
        end
      end
      apply_entries(leader.id)
    end

    def apply_entries(node_id)
      done = @applied[node_id]
      entries = @logs[node_id][done.length...@commit_index[node_id]]
      entries&.each { |entry| done << entry.command }
    end
  end

  module_function

  # Pairs of nodes that applied DIFFERENT commands at the same position. Must always be 0.
  def safety_violations(cluster)
    applied = cluster.applied.values
    violations = 0
    applied.each_with_index do |a, i|
      applied[(i + 1)..].each do |b|
        min_len = [a.length, b.length].min
        violations += 1 if (0...min_len).any? { |k| a[k] != b[k] }
      end
    end
    violations
  end
end
