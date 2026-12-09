# frozen_string_literal: true

# Challenges for chapter 08. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit bloom_filter.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Union.
#   Add BloomFilter#union(other) -> a NEW filter containing everything either filter contains.
#   It's a bitwise OR of the two bit arrays. Filters with a different number of bits or hashes
#   can't be combined: raise ArgumentError.
#
# Challenge 2 - Estimate how many items were added.
#   Add BloomFilter#estimated_count -> Float, using only the bits: with X bits set,
#   n = -(m / k) * ln(1 - X / m). It should land close to the true count.

require_relative "bloom_filter"

RSpec.describe "Chapter 08 Challenges" do
  describe "Challenge 1: Union" do
    it "returns a new filter containing both sets without modifying originals" do
      left = BloomFilter.new(2048, 4)
      right = BloomFilter.new(2048, 4)
      50.times do |n|
        left.add("l#{n}")
        right.add("r#{n}")
      end
      both = left.union(right)
      expect((0...50).all? { |n| both.include?("l#{n}") && both.include?("r#{n}") }).to be(true)
      expect(left).not_to include("r0") # the originals are unchanged
    end

    it "raises ArgumentError for mismatched filters" do
      expect { BloomFilter.new(1024, 3).union(BloomFilter.new(2048, 3)) }.to raise_error(ArgumentError)
      expect { BloomFilter.new(1024, 3).union(BloomFilter.new(1024, 4)) }.to raise_error(ArgumentError)
    end
  end

  describe "Challenge 2: Estimate how many items were added" do
    it "estimates close to the true count" do
      bloom = BloomFilter.for_capacity(5000, 0.01)
      3000.times { |n| bloom.add("k#{n}") }
      expect(bloom.estimated_count).to be_within(150).of(3000)
    end

    it "estimates zero for an empty filter" do
      expect(BloomFilter.new(1024, 3).estimated_count).to eq(0)
    end
  end
end
