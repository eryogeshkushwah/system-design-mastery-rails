# frozen_string_literal: true

# Demo: search 50,000 products with an inverted index, rank them, and autocomplete.
#
# SIMULATION: the catalog is generated from word lists with a seeded generator; three extra
# listings are written by hand to show how ranking can be gamed. Output is the same on every run.

require "set"
require_relative "search"

PRODUCTS = 50_000
BRANDS = %w[Altra Brooks Nordic Peak Summit Vanta Kestrel Orbit].freeze
COLORS = %w[red blue black white green grey orange navy].freeze
TYPES = [
  "running shoes", "hiking boots", "rain jacket", "backpack", "trail running shoes",
  "socks", "water bottle", "headlamp", "tent", "sleeping bag"
].freeze
FEATURES = %w[
  waterproof lightweight breathable insulated durable reflective
  packable cushioned recycled wide
].freeze
QUERY = "waterproof trail running shoes"

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

# Made-up product model names (like "wavora"), so the vocabulary is realistically big.
def model_names(rng, count)
  syllables = %w[ka lo ve ra zen tor mi wa pex dri sol nu]
  names = Set.new
  while names.size < count
    syllable_count = rng.rand(2..3)
    names.add(Array.new(syllable_count) { syllables[rng.rand(syllables.length)] }.join)
  end
  names.to_a.sort
end

def catalog
  rng = Random.new(8)
  models = model_names(rng, 1500)
  genders = %w[men women kids]
  Array.new(PRODUCTS) do
    words = [
      BRANDS[rng.rand(BRANDS.length)],
      models[rng.rand(models.length)],
      COLORS[rng.rand(COLORS.length)],
      *FEATURES.sample(2, random: rng),
      TYPES[rng.rand(TYPES.length)],
      "for",
      genders[rng.rand(genders.length)]
    ]
    words.join(" ")
  end
end

def main
  titles = catalog
  index = InvertedIndex::Index.new
  titles.each_with_index { |title, doc_id| index.add(doc_id, title) }
  puts "SIMULATION: #{format_commas(PRODUCTS)} generated product titles, e.g. '#{titles[0]}'"
  puts

  rare = "#{InvertedIndex.tokenize(titles[0])[1]} shoes" # a model name plus a common word
  puts "[1/3] Find products containing every word. Reading all titles checks #{format_commas(PRODUCTS)}."
  puts format("      %-34s%17s%7s%14s", "query", "postings checked", "found", "same as scan")
  examined = 0
  [QUERY, rare].each do |query|
    found = index.search_all(query)
    words = Set.new(InvertedIndex.tokenize(query))
    scanned = []
    titles.each_with_index do |title, doc_id|
      scanned << doc_id if words.subset?(Set.new(InvertedIndex.tokenize(title)))
    end
    examined = index.examined
    puts format("      %-34s%17s%7s%14s",
                query,
                format_commas(examined),
                format_commas(found.length),
                (found == scanned).to_s)
  end
  puts "      The cost depends on the RAREST word: common words have long lists."
  puts

  stuffed = ("shoes " * 15) + "cheap shoes best shoes"
  honest = "Kestrel waterproof trail running shoes with grippy soles"
  plain = "Orbit grey running shoes"
  [stuffed, honest, plain].each_with_index do |text, offset|
    index.add(PRODUCTS + offset, text)
  end
  names = {
    PRODUCTS => "keyword-stuffed listing",
    PRODUCTS + 1 => "waterproof trail runner",
    PRODUCTS + 2 => "plain running shoe"
  }
  query_words = Set.new(InvertedIndex.tokenize(QUERY))
  naive = names.keys.sort_by do |doc_id|
    [-query_words.sum { |w| index.term_counts[doc_id].fetch(w, 0) }, doc_id]
  end
  ranked = index.bm25(QUERY, top: PRODUCTS).map(&:first).select { |doc_id| names.key?(doc_id) }
  puts "[2/3] Three new listings. Ranking them for the same query:"
  puts format("      %-10s%-28s%s", "position", "count matching words", "BM25")
  3.times do |position|
    puts format("      %-10d%-28s%s", position + 1, names[naive[position]], names[ranked[position]])
  end
  puts

  vocabulary = index.postings.size
  puts "[3/3] Typeahead over #{format_commas(vocabulary)} distinct words, as the user types"
  %w[w wa wat].each do |prefix|
    suggestions = index.complete(prefix, top: 3).map { |w, n| "#{w} (#{format_commas(n)})" }.join(", ")
    puts "      '#{prefix}' -> #{suggestions}"
  end
  puts

  puts "RESULT: a query with a rare word checked #{format_commas(examined)} postings instead of " \
       "#{format_commas(PRODUCTS)} titles,"
  puts "        with identical results."
  puts "        Counting matches put the #{names[naive[0]]} first; BM25 put the"
  puts "        #{names[ranked[0]]} first."
end

main if __FILE__ == $PROGRAM_NAME
