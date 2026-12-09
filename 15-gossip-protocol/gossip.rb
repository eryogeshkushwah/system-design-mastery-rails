# frozen_string_literal: true

# Gossip: spread information through a cluster by having random pairs of nodes chat.
#
# With hundreds or thousands of nodes, you can't have one node tell everyone everything (it
# becomes a bottleneck and a single point of failure), and you can't have everyone tell everyone
# (N x N messages). In *gossip*, every node periodically picks a few random peers and swaps what
# it knows. Like a rumour, news reaches everyone in a number of rounds that grows with the
# *logarithm* of the cluster size, while each node sends only a few messages per round.
#
# Reading order:
#   1. GossipProtocol::Node    - a versioned key/value view of the world, and how to merge views.
#   2. GossipProtocol::Cluster - rounds of random exchanges, message loss, crashes, and
#                                heartbeats that let nodes notice which peers have died.
#
# Terms used below:
#   round     - one period in which every live node gossips once.
#   fanout    - how many random peers each node contacts per round.
#   version   - each key carries a number; when two views disagree, the higher version wins
#               (a tie goes to the larger value, so every node picks the same one).
#   heartbeat - a counter each node increments every round. If a peer's heartbeat stops
#               rising for `timeout` rounds, that peer is suspected dead.

require "set"

module GossipProtocol
  # A cluster member with a versioned key/value view and heartbeat timestamps.
  class Node
    attr_accessor :id, :alive, :view, :last_heard

    def initialize(id, alive: true, view: nil, last_heard: nil)
      @id = id
      @alive = alive
      @view = view || {} # key -> [version, value]
      @last_heard = last_heard || {} # peer -> round its heartbeat rose
    end

    def merge(other, now)
      other.each do |key, (version, value)|
        # Higher version wins. Two writers can pick the same version, so a tie needs a rule
        # too, and every node must apply the same one: comparing [version, value] pairs
        # makes the larger value win everywhere, whatever order the copies arrived in.
        current = @view[key] || [-1, ""]
        next unless ([version, value] <=> current) > 0

        @view[key] = [version, value]
        @last_heard[key[3..].to_i] = now if key.start_with?("hb:") # proof that peer was alive recently
      end
    end
  end

  # A simulated cluster running push-pull gossip rounds.
  class Cluster
    attr_reader :nodes, :fanout, :loss, :timeout, :heartbeats, :round, :messages

    def initialize(size, rng, fanout: 1, loss: 0.0, timeout: 5, heartbeats: true)
      if size < 2 || fanout < 1 || fanout >= size || loss < 0 || loss >= 1 || timeout < 1
        raise ArgumentError, "need size >= 2, 1 <= fanout < size, 0 <= loss < 1, timeout >= 1"
      end

      @nodes = Array.new(size) { |i| Node.new(i) }
      @fanout = fanout
      @loss = loss
      @timeout = timeout
      @heartbeats = heartbeats # off when we only want to time how fast one rumour spreads
      @round = 0
      @rng = rng
      @messages = 0
    end

    # A node learns something new: store it with a version higher than any it has seen.
    def set(node_id, key, value)
      node = @nodes[node_id]
      current_version = (node.view[key] || [0, ""])[0]
      node.view[key] = [current_version + 1, value]
    end

    def tick
      @round += 1
      live = @nodes.select(&:alive)
      if @heartbeats
        live.each do |node|
          beat = (node.view["hb:#{node.id}"] || [0, ""])[0] + 1
          node.view["hb:#{node.id}"] = [beat, ""] # "I'm alive", one count higher
        end
      end
      start = live.each_with_object({}) { |node, hash| hash[node.id] = node.view.dup }
      live.each do |node|
        # Random peers, not a fixed ring: no single crash can cut the information flow.
        random_peers(node.id).each do |index|
          peer = @nodes[index]
          exchange(node, peer, start) if peer.alive # a dead peer just doesn't answer
        end
      end
    end

    # How many live nodes hold `key` = `value`.
    def knows(key, value)
      @nodes.count { |n| n.alive && (n.view[key] || [0, ""])[1] == value }
    end

    def rounds_until_all_know(key, value, limit: 100)
      target = @nodes.count(&:alive)
      (0..limit).each do |elapsed|
        return elapsed if knows(key, value) == target

        tick
      end
      nil
    end

    # Peers whose heartbeat `observer` hasn't seen rise for more than `timeout` rounds.
    def suspects(observer)
      node = @nodes[observer]
      # Every node knows the membership, so a peer it has never heard from counts as heard at
      # round 0: one that died before its first heartbeat reached anyone is still suspected.
      # Defaulting here, not filling last_heard up front, avoids a size x size table.
      Set.new(
        @nodes.select do |peer|
          peer.id != observer && @round - (node.last_heard[peer.id] || 0) > @timeout
        end.map(&:id)
      )
    end

    private

    def exchange(sender, receiver, start)
      # Push-pull: each side sends its view, so news travels in both directions at once.
      # Each direction is a separate message that may be lost. Views are taken from the
      # START of the round: news learned this round can't hop onward until the next one.
      [[sender, receiver], [receiver, sender]].each do |source, target|
        @messages += 1
        target.merge(start[source.id], @round) if @rng.rand >= @loss
      end
    end

    def random_peers(node_id)
      # Pick `fanout` distinct indexes from everyone except ourselves, without building a list
      # of all other nodes when fanout is small (that would make each round cost size x size).
      pool_size = @nodes.length - 1
      picks = if @fanout * 2 < pool_size
                chosen = []
                while chosen.length < @fanout
                  pick = @rng.rand(pool_size)
                  chosen << pick unless chosen.include?(pick)
                end
                chosen
              else
                (0...pool_size).to_a.sample(@fanout, random: @rng)
              end
      picks.map { |index| index >= node_id ? index + 1 : index }
    end
  end
end
