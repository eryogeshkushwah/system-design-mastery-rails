# frozen_string_literal: true

# Leader election the way Raft does it: terms, randomized timeouts, majority votes.
#
# Many systems need exactly one node in charge (to order writes, assign work, own a lock). If it
# dies, the others must notice and agree on a replacement, without two nodes both believing
# they're in charge for long, and without a human.
#
# Reading order:
#   1. LeaderElection::Role, Node - each node's state: role, term, who it voted for, when it gives up waiting.
#   2. LeaderElection::Cluster    - an in-memory network with partitions, and a `tick` that advances time.
#
# Terms used below:
#   term              - an election round number. It only goes up. A node that sees a higher
#                       term than its own knows its information is stale and steps down.
#   heartbeat         - "I'm still the leader", sent regularly to everyone.
#   election timeout  - how long a follower waits without a heartbeat before starting an
#                       election. Randomized per node, so they rarely all start at once.
#   majority          - more than half of ALL nodes (3 of 5), reachable or not. Two groups can
#                       never both have a majority, so two leaders can't win the same term.
#
# This chapter covers only the election. Replicating data through the leader is chapter 18.

module LeaderElection
  module Role
    FOLLOWER = "follower"
    CANDIDATE = "candidate"
    LEADER = "leader"
  end

  class Node
    attr_accessor :id, :role, :term, :voted_for, :election_deadline, :alive

    def initialize(id, role: Role::FOLLOWER, term: 0, voted_for: nil, election_deadline: 0.0, alive: true)
      @id = id
      @role = role
      @term = term
      @voted_for = voted_for
      @election_deadline = election_deadline # ms; when to give up on the leader
      @alive = alive
    end
  end

  class Cluster
    attr_reader :nodes, :now

    def initialize(size, rng, timeout_ms: [150, 300], heartbeat_ms: 50)
      raise ArgumentError, "size must be >= 1, got #{size}" if size < 1
      unless timeout_ms[0] > 0 && timeout_ms[0] <= timeout_ms[1] && heartbeat_ms < timeout_ms[0]
        raise ArgumentError, "need 0 < timeout_min <= timeout_max and heartbeat < timeout_min"
      end

      @nodes = Array.new(size) { |i| Node.new(i) }
      @now = 0.0
      @rng = rng
      @timeout_ms = [timeout_ms[0].to_f, timeout_ms[1].to_f]
      @heartbeat_ms = heartbeat_ms.to_f
      @next_heartbeat = 0.0
      @group = @nodes.to_h { |node| [node.id, 0] } # same number = can talk
      @nodes.each { |node| reset_timer(node) }
    end

    # ---- the network ----

    def partition(*groups)
      groups.each_with_index do |group, number|
        group.each { |node_id| @group[node_id] = number }
      end
    end

    def heal
      @group = @nodes.to_h { |node| [node.id, 0] }
    end

    # ---- the protocol ----

    def tick(step_ms = 10)
      @now += step_ms
      if @now >= @next_heartbeat
        @nodes.select { |n| n.alive && n.role == Role::LEADER }.each do |leader|
          send_heartbeats(leader)
        end
        @next_heartbeat = @now + @heartbeat_ms
      end

      # Everyone whose timer ran out becomes a candidate *at the same moment*, before any
      # votes are counted. That's what lets identical timeouts cause split votes.
      timed_out = @nodes.select do |n|
        n.alive && n.role != Role::LEADER && @now >= n.election_deadline
      end
      timed_out.each do |node|
        node.term += 1
        node.role = Role::CANDIDATE
        node.voted_for = node.id
        reset_timer(node)
      end
      timed_out.each do |node|
        request_votes(node) if node.role == Role::CANDIDATE
      end
    end

    # [[node_id, term], ...] for every live node that currently believes it is leader.
    def leaders
      @nodes.select { |n| n.alive && n.role == Role::LEADER }.map { |n| [n.id, n.term] }
    end

    # Tick until some live node is leader; the time taken, or nil if limit_ms passes.
    def run_until_leader(limit_ms)
      start = @now
      while @now - start < limit_ms
        tick
        return @now - start unless leaders.empty?
      end
      nil
    end

    private

    def reachable?(a, b)
      a.alive && b.alive && @group[a.id] == @group[b.id]
    end

    def reset_timer(node)
      min_ms, max_ms = @timeout_ms
      node.election_deadline = @now + @rng.rand(min_ms..max_ms)
    end

    def see_term(node, term)
      # Seeing a higher term means our own information is stale: step down and follow.
      return unless term > node.term

      node.term = term
      node.role = Role::FOLLOWER
      node.voted_for = nil
    end

    def send_heartbeats(leader)
      @nodes.each do |other|
        next if other.equal?(leader) || !reachable?(leader, other)

        if other.term > leader.term
          see_term(leader, other.term) # a newer leader exists: step down
          return
        end
        see_term(other, leader.term)
        other.role = Role::FOLLOWER
        reset_timer(other)
      end
    end

    def request_votes(candidate)
      votes = 1 # it voted for itself
      @nodes.each do |other|
        next if other.equal?(candidate) || !reachable?(candidate, other)

        if other.term > candidate.term
          see_term(candidate, other.term) # a newer term exists: stop campaigning
          return
        end
        see_term(other, candidate.term)
        if grants_vote?(other, candidate)
          other.voted_for = candidate.id
          reset_timer(other)
          votes += 1
        end
      end
      become_leader(candidate) if candidate.role == Role::CANDIDATE && votes > @nodes.length / 2
    end

    def grants_vote?(voter, candidate)
      # One vote per term, first come first served: that's what makes "majority" unique.
      voter.term == candidate.term && (voter.voted_for.nil? || voter.voted_for == candidate.id)
    end

    def become_leader(node)
      node.role = Role::LEADER
      send_heartbeats(node) # announce at once, before anyone else times out
    end
  end
end
