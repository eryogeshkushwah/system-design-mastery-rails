# frozen_string_literal: true

# Specs for search.rb.

require "set"
require_relative "../search"

RSpec.describe InvertedIndex do
  def index_of(*texts)
    index = InvertedIndex::Index.new
    texts.each_with_index { |text, doc_id| index.add(doc_id, text) }
    index
  end

  describe ".tokenize" do
    it "lowercases, splits, and drops stop words" do
      expect(described_class.tokenize("The Red-Shoes, for RUNNING!")).to eq(%w[red shoes running])
    end
  end

  describe InvertedIndex::Index do
    describe "#add" do
      it "builds sorted document ID postings lists" do
        index = index_of("red shoes", "blue shoes", "red hat")
        expect(index.postings["shoes"]).to eq([0, 1])
        expect(index.postings["red"]).to eq([0, 2])
      end

      it "requires documents to arrive in increasing ID order and only once" do
        index = index_of("a b", "c d")
        expect { index.add(0, "again") }.to raise_error(ArgumentError)
        expect { index.add(1, "duplicate") }.to raise_error(ArgumentError)
      end
    end

    describe "#search_all" do
      it "returns documents containing every query word" do
        index = index_of("red running shoes", "red hat", "blue running shoes", "red shoes")
        expect(index.search_all("red shoes")).to eq([0, 3])
        expect(index.search_all("purple")).to eq([])
        expect(index.search_all("the and")).to eq([])
      end

      it "returns a copy for single-word queries" do
        index = described_class.new
        index.add(1, "red cat")
        index.add(2, "blue cat")
        result = index.search_all("cat")
        result.delete(1)
        expect(index.search_all("cat")).to eq([1, 2])
      end

      it "matches a full scan on random text" do
        rng = Random.new(4)
        vocabulary = (0...60).map { |n| "w#{n}" }
        texts = Array.new(2000) { Array.new(6) { vocabulary[rng.rand(vocabulary.length)] }.join(" ") }
        index = index_of(*texts)
        50.times do
          query = vocabulary.sample(rng.rand(1..3), random: rng).join(" ")
          words = Set.new(InvertedIndex.tokenize(query))
          expected = []
          texts.each_with_index do |t, d|
            expected << d if words.subset?(Set.new(InvertedIndex.tokenize(t)))
          end
          expect(index.search_all(query)).to eq(expected), query
        end
      end

      it "keeps searches with a rare word cheap" do
        texts = (["common word"] * 5000) + ["common rare"]
        index = index_of(*texts)
        expect(index.search_all("rare common")).to eq([5000])
        expect(index.examined).to be < 50
      end

      it "matches brute-force search and complete on skewed randomized inputs" do
        words = %w[apple apricot banana band cat catalog dog door rare zebra the and of]
        # Skew weights so common words have >8x longer postings than rare ones,
        # exercising both merge-walk and binary-search probing in search_all.
        weights = [30, 12, 25, 10, 20, 8, 18, 6, 1, 2, 15, 15, 15]
        cumulative = []
        total = 0
        weights.each do |w|
          total += w
          cumulative << total
        end
        pick_weighted = lambda do |rng, count|
          Array.new(count) do
            target = rng.rand(total)
            idx = cumulative.bsearch_index { |c| c > target }
            words[idx]
          end
        end

        prefixes = ["", "a", "ap", "ba", "ca", "d", "r", "z", "zz", "AP"]
        10.times do |seed|
          rng = Random.new(seed)
          docs = Array.new(120) { pick_weighted.call(rng, rng.rand(1..5)).join(" ") }
          index = index_of(*docs)
          doc_sets = docs.map { |text| Set.new(InvertedIndex.tokenize(text)) }

          25.times do
            q_words = Array.new(rng.rand(1..3)) { words[rng.rand(words.length)] }
            query = q_words.join(" ")
            terms = Set.new(InvertedIndex.tokenize(query))
            expected = if terms.empty?
                         []
                       else
                         doc_sets.each_index.select { |d| terms.subset?(doc_sets[d]) }
                       end
            expect(index.search_all(query)).to eq(expected), "seed=#{seed} query=#{query.inspect}"
          end

          # Explicit rare + common query to guarantee the probing path runs.
          probed = index.search_all("rare apple")
          expected_probed = doc_sets.each_index.select { |d| Set.new(%w[rare apple]).subset?(doc_sets[d]) }
          expect(probed).to eq(expected_probed), "seed=#{seed}"

          all_counts = Hash.new(0)
          doc_sets.each { |s| s.each { |w| all_counts[w] += 1 } }
          prefixes.each do |prefix|
            top = [2, 5, 20][rng.rand(3)]
            low = prefix.downcase
            expected_complete = all_counts.select { |w, _c| w.start_with?(low) }
                                          .sort_by { |w, c| [-c, w] }
                                          .first(top)
            expect(index.complete(prefix, top: top)).to eq(expected_complete), "seed=#{seed} prefix=#{prefix.inspect}"
          end
        end
      end
    end

    describe "#bm25" do
      it "gives rare words more weight than common ones" do
        index = index_of(*(["shoes"] * 50), "trail")
        ranked = index.bm25("trail shoes", top: 51).map(&:first)
        expect(ranked[0]).to eq(50) # the one "trail" doc beats all 50 "shoes" docs
      end

      it "gives diminishing returns for repeating a word" do
        index = index_of("shoes " * 30, "shoes waterproof trail", *(["hat"] * 20))
        ranked = index.bm25("waterproof trail shoes").map(&:first)
        expect(ranked[0]).to eq(1)
      end

      it "returns no results when nothing matches" do
        expect(index_of("red hat").bm25("shoes")).to eq([])
      end
    end

    describe "#complete" do
      it "returns prefix suggestions most common first" do
        index = index_of("water bottle", "waterproof jacket", "waterproof boots", "wallet")
        expect(index.complete("wat")).to eq([["waterproof", 2], ["water", 1]])
        expect(index.complete("zzz")).to eq([])
        # Regression test: the prefix wasn't lowercased like the indexed words, so "Wat" found nothing.
        expect(index.complete("Wat")).to eq(index.complete("wat"))
      end

      it "updates suggestions when new documents are added" do
        index = index_of("water")
        index.complete("wa")
        index.add(1, "wallet")
        expect(index.complete("wa")).to include(["wallet", 1])
      end
    end
  end
end
