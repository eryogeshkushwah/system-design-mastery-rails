# frozen_string_literal: true

# A Bloom filter: "definitely not here" or "probably here", in a few bits per item.
#
# Before doing something expensive (reading a file from disk, calling another service) you often
# want to ask "could this key possibly exist?". A *Bloom filter* answers that using a small array
# of bits, far smaller than storing the keys themselves. The price: it sometimes says "probably
# yes" for a key that was never added. That's a *false positive*. It never says "no" for a key
# that was added (no *false negatives*), so a "no" lets you skip the expensive work safely.
#
# Reading order:
#   1. BloomFilter.optimal_size - how many bits and hash functions for n items at error rate p.
#   2. BloomFilter              - add, include?, and the predicted false-positive rate.
#
# Terms used below:
#   m - number of bits.   k - hash functions per item.   n - items added.

require "digest"

class BloomFilter
  attr_reader :bits, :hash_count, :items_added

  # [bits, hash_count] that give `false_positive_rate` once `expected_items` are added.
  #
  # These are the standard formulas: m = -n ln(p) / (ln 2)^2 and k = (m / n) ln 2.
  def self.optimal_size(expected_items, false_positive_rate)
    raise ArgumentError, "expected_items must be >= 1, got #{expected_items}" if expected_items < 1
    unless false_positive_rate > 0 && false_positive_rate < 1
      raise ArgumentError, "false_positive_rate must be between 0 and 1, got #{false_positive_rate}"
    end

    bits = (-expected_items * Math.log(false_positive_rate) / (Math.log(2)**2)).ceil
    hash_count = [1, ((bits.to_f / expected_items) * Math.log(2)).round].max
    [bits, hash_count]
  end

  def self.for_capacity(expected_items, false_positive_rate)
    bits, hash_count = optimal_size(expected_items, false_positive_rate)
    new(bits, hash_count)
  end

  def initialize(bits, hash_count)
    raise ArgumentError, "bits and hash_count must both be >= 1" if bits < 1 || hash_count < 1

    @bits = bits
    @hash_count = hash_count
    @items_added = 0
    # One bit per position, packed 8 to a byte: this is where the memory saving comes from.
    @array = "\x00".b * ((bits + 7) / 8)
  end

  def add(item)
    positions(item).each do |position|
      byte_idx = position / 8
      @array.setbyte(byte_idx, @array.getbyte(byte_idx) | (1 << (position % 8)))
    end
    @items_added += 1
  end

  # false means definitely never added. true means probably added.
  def include?(item)
    return false unless item.is_a?(String)

    # Every one of the k bits must be set; a single 0 proves the item was never added.
    positions(item).all? do |position|
      (@array.getbyte(position / 8) & (1 << (position % 8))) != 0
    end
  end

  # (1 - e^(-k n / m))^k: the chance all k bits of a never-added item happen to be set.
  def predicted_false_positive_rate
    fill = 1.0 - Math.exp(-@hash_count * @items_added.to_f / @bits)
    fill**@hash_count
  end

  def size_bytes
    @array.bytesize
  end

  private

  def positions(item)
    # We need k independent-looking positions. Instead of k different hash functions, take
    # two 64-bit halves of one strong hash (h1, h2) and use h1 + i*h2. This "double hashing"
    # trick behaves like k hashes for a Bloom filter, at the cost of one.
    h1, h2 = Digest::SHA256.digest(item.encode("UTF-8")).unpack("Q>Q>")
    h2 |= 1 # odd: a step of 0 is impossible if bits is even
    Array.new(@hash_count) { |i| (h1 + i * h2) % @bits }
  end
end
