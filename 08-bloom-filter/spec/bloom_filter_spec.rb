# frozen_string_literal: true

# Specs for bloom_filter.rb.

require_relative "../bloom_filter"

RSpec.describe BloomFilter do
  describe ".optimal_size" do
    it "needs about 10 bits per item for 1% false positives" do
      bits, hashes = described_class.optimal_size(1000, 0.01)
      expect(bits / 1000.0).to be_within(0.02).of(9.59)
      expect(hashes).to eq(7)
    end

    it "costs more bits for a lower error rate" do
      expect(described_class.optimal_size(1000, 0.1)[0]).to be <
        described_class.optimal_size(1000, 0.001)[0]
    end

    it "raises ArgumentError on invalid arguments" do
      [[0, 0.01], [100, 0], [100, 1], [100, -0.5]].each do |args|
        expect { described_class.optimal_size(*args) }.to raise_error(ArgumentError)
      end
      expect { described_class.new(0, 3) }.to raise_error(ArgumentError)
    end
  end

  describe "membership" do
    it "contains nothing when empty" do
      bloom = described_class.for_capacity(100, 0.01)
      expect(bloom).not_to include("anything")
      expect(bloom.predicted_false_positive_rate).to eq(0.0)
    end

    it "never produces a false negative" do
      # The property everything relies on: "no" is always correct.
      bloom = described_class.for_capacity(5000, 0.01)
      keys = Array.new(5000) { |n| "k#{n}" }
      keys.each { |key| bloom.add(key) }
      expect(keys.all? { |key| bloom.include?(key) }).to be(true)
    end

    it "keeps the false-positive rate close to the target" do
      bloom = described_class.for_capacity(5000, 0.01)
      5000.times { |n| bloom.add("in#{n}") }
      rate = (0...20_000).count { |n| bloom.include?("out#{n}") } / 20_000.0
      expect(rate).to be < 0.02
      expect(bloom.predicted_false_positive_rate).to be_within(0.002).of(0.01)
    end

    it "degrades when overfilled" do
      bloom = described_class.for_capacity(500, 0.01)
      5000.times { |n| bloom.add("in#{n}") }
      rate = (0...5000).count { |n| bloom.include?("out#{n}") } / 5000.0
      expect(rate).to be > 0.3
    end

    it "never treats non-strings as members" do
      bloom = described_class.new(64, 3)
      bloom.add("1")
      expect(bloom).not_to include(1)
    end

    it "rounds size_bytes up to whole bytes" do
      expect(described_class.new(9, 1).size_bytes).to eq(2)
    end
  end
end
