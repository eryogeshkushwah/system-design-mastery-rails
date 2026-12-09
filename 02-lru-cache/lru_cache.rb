# frozen_string_literal: true

# An LRU cache with O(1) get and put, built from a hash map and a doubly linked list.
#
# A *cache* keeps a small copy of data that is slow to fetch (from a database, disk, or another
# service) so the next request for it is fast. Memory is limited, so when the cache is full it must
# *evict* (throw away) something. LRU, "least recently used", evicts the entry nobody has touched
# for the longest time, betting that what was used recently will be used again soon.
#
# Reading order:
#   1. LRUCache::Node - one entry in the recency list.
#   2. LRUCache       - the Hash for O(1) lookup, the list for O(1) "who is oldest?".
#
# Terms used below:
#   hit      - the key was in the cache.
#   miss     - it wasn't; the caller has to fetch it the slow way.
#   O(1)     - takes the same time whether the cache holds 10 entries or 10 million.
#   sentinel - a dummy node at each end of the list, so inserts and removals never have to
#              check "am I at the edge?".

class LRUCache
  # One entry in the doubly linked recency list.
  class Node
    attr_accessor :key, :value, :prev, :next

    def initialize(key, value)
      @key = key
      @value = value
      # A new node points at itself, so prev/next are never nil and need no nil checks.
      @prev = self
      @next = self
    end
  end

  attr_reader :capacity, :hits, :misses

  # Holds at most `capacity` entries. When full, `put` evicts the least recently used one.
  #
  # Recency order lives in a doubly linked list: most recent next to `@head`, least recent next
  # to `@tail`. The Hash maps each key straight to its node, so finding an entry, moving it to the
  # front, and dropping the oldest one are all O(1). No step ever walks the list.
  def initialize(capacity:)
    # A float capacity (e.g. from memory / entry_size) would never equal @map.size,
    # so the cache would never evict; reject anything that is not a whole number up front.
    unless capacity.is_a?(Integer) && capacity >= 1
      raise ArgumentError, "capacity must be a whole number >= 1, got #{capacity.inspect}"
    end

    @capacity = capacity
    @hits = 0
    @misses = 0
    @map = {}
    # Sentinels hold no data. With them, every real node always has a prev and a next.
    @head = Node.new(nil, nil)
    @tail = Node.new(nil, nil)
    @head.next = @tail
    @tail.prev = @head
  end

  # Return the value for `key` and mark it most recently used, or `default` on a miss.
  def get(key, default = nil)
    node = @map[key]
    if node.nil?
      @misses += 1
      return default
    end

    @hits += 1
    # Reading counts as "using": move it to the front so it is evicted last.
    unlink(node)
    push_front(node)
    node.value
  end

  # Insert or update `key`. Returns the [key, value] evicted to make room, if any.
  def put(key, value)
    node = @map[key]
    unless node.nil?
      node.value = value
      unlink(node)
      push_front(node)
      return nil
    end

    evicted = nil
    if @map.size >= @capacity
      # The node just before the tail sentinel is the least recently used.
      oldest = @tail.prev
      unlink(oldest)
      @map.delete(oldest.key)
      evicted = [oldest.key, oldest.value]
    end

    node = Node.new(key, value)
    @map[key] = node
    push_front(node)
    evicted
  end

  # Keys from most to least recently used. O(n); for display and specs only.
  def keys
    result = []
    node = @head.next
    while node != @tail
      result << node.key
      node = node.next
    end
    result
  end

  def hit_rate
    lookups = @hits + @misses
    lookups.zero? ? 0.0 : @hits.to_f / lookups
  end

  def length
    @map.size
  end
  alias size length

  def include?(key)
    # A plain membership check. Deliberately does NOT count as a use or move the entry.
    @map.key?(key)
  end

  private

  # ---- linked-list plumbing: each is a handful of pointer swaps, so O(1) ----

  def unlink(node)
    node.prev.next = node.next
    node.next.prev = node.prev
  end

  def push_front(node)
    node.prev = @head
    node.next = @head.next
    @head.next.prev = node
    @head.next = node
  end
end
