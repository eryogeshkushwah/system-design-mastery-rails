# frozen_string_literal: true

# Challenges for chapter 22. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit search.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Phrase search.
#   "running shoes" in quotes means those words next to each other, in that order. Make
#   InvertedIndex::Index also remember each word's positions in each document, and add
#   InvertedIndex::Index#search_phrase(phrase) -> sorted Array of document IDs containing the
#   exact phrase (after tokenizing, so stop words are ignored).
#
# Challenge 2 - OR queries.
#   Add InvertedIndex::Index#search_any(query) -> sorted Array of document IDs containing AT LEAST
#   ONE query word, with no duplicates. Merge the sorted postings lists rather than sorting
#   everything again.

require_relative "search"

RSpec.describe "Chapter 22 Challenges" do
  def index_of(*texts)
    index = InvertedIndex::Index.new
    texts.each_with_index { |text, doc_id| index.add(doc_id, text) }
    index
  end

  describe "Challenge 1: Phrase search" do
    it "requires words to be adjacent and in order" do
      index = index_of("trail running shoes", "running trail shoes", "shoes for running", "running shoes")
      expect(index.search_phrase("running shoes")).to eq([0, 3])
    end

    it "ignores stop words like everywhere else" do
      index = index_of("shoes for running", "running shoes")
      expect(index.search_phrase("shoes for running")).to eq([0])
    end

    it "finds nothing for unknown words" do
      expect(index_of("red hat").search_phrase("blue hat")).to eq([])
    end
  end

  describe "Challenge 2: OR queries" do
    it "returns the union without duplicates" do
      index = index_of("red hat", "blue hat", "red shoes", "green scarf")
      expect(index.search_any("red blue")).to eq([0, 1, 2])
      expect(index.search_any("hat shoes")).to eq([0, 1, 2])
    end

    it "returns empty array when nothing matches" do
      expect(index_of("red hat").search_any("purple")).to eq([])
    end
  end
end
