# frozen_string_literal: true

# Full-text search: an inverted index, BM25 ranking, and prefix typeahead.
#
# Finding documents that contain "trail running shoes" by reading every document is too slow at
# any real size. A search engine flips the problem around: for every word it keeps the list of
# documents containing it, an *inverted index*, like the index at the back of a book. A query
# then only touches the lists for its own words.
#
# Reading order:
#   1. InvertedIndex.tokenize            - text -> lowercase words, minus very common "stop words".
#   2. InvertedIndex::Index#add          - build the postings lists.
#   3. InvertedIndex::Index#search_all   - documents containing every query word (list intersection),
#                                          switching to binary search when one list is much shorter.
#   4. InvertedIndex::Index#bm25         - rank documents by relevance.
#   5. InvertedIndex::Index#complete     - typeahead: the most common words starting with a prefix.
#
# Terms used below:
#   postings list           - for one word, the sorted IDs of the documents that contain it.
#   term frequency (tf)     - how many times a word appears in one document.
#   document frequency (df) - how many documents contain the word. Rare words say more.
#   BM25                    - a ranking formula: rewards rare words, gives diminishing credit for
#                             repeating a word, and adjusts for document length.

require "set"

module InvertedIndex
  STOP_WORDS = Set.new(%w[a an and the for of with in on to is]).freeze

  module_function

  def tokenize(text)
    text.downcase.scan(/[a-z0-9]+/).reject { |word| STOP_WORDS.include?(word) }
  end

  # In-memory inverted index supporting exact AND queries, BM25 ranking, and prefix typeahead.
  class Index
    attr_reader :postings, :term_counts, :lengths, :examined

    def initialize
      @postings = {}    # word -> sorted document IDs
      @term_counts = {} # document -> { word => tf }
      @lengths = {}
      @examined = 0     # postings entries looked at by the last search_all
      @last_id = -1
      @vocabulary = nil # sorted words, rebuilt lazily for typeahead
    end

    def add(doc_id, text)
      raise ArgumentError, "document #{doc_id} already indexed" if @lengths.key?(doc_id)
      if doc_id < @last_id
        raise ArgumentError, "add documents in increasing ID order, so postings stay sorted"
      end

      @last_id = doc_id
      words = InvertedIndex.tokenize(text)
      counts = words.tally
      @term_counts[doc_id] = counts
      @lengths[doc_id] = words.length
      counts.each_key do |word|
        (@postings[word] ||= []) << doc_id # IDs only grow: still sorted
      end
      @vocabulary = nil # new words may have arrived
    end

    # Documents containing EVERY query word, by intersecting sorted postings lists.
    def search_all(query)
      lists = InvertedIndex.tokenize(query).uniq.map { |w| @postings.fetch(w, []) }.sort_by(&:length)
      return [] if lists.empty?

      # Start from the shortest list: the answer can never be longer than it.
      # Dup: returning the index's own array would let a caller edit the index.
      result = lists[0].dup
      @examined = lists[0].length

      lists[1..].each do |other|
        if other.length > 8 * result.length
          result = probe(result, other)
          next
        end

        merged = []
        i = 0
        j = 0
        while i < result.length && j < other.length # walk both sorted lists once
          @examined += 1
          if result[i] == other[j]
            merged << result[i]
            i += 1
            j += 1
          elsif result[i] < other[j]
            i += 1
          else
            j += 1
          end
        end
        result = merged
      end

      result
    end

    # Top documents for the query, scored with BM25 (any query word may match).
    def bm25(query, k1: 1.2, b: 0.75, top: 10)
      total = @lengths.length
      average = total.zero? ? 0.0 : @lengths.values.sum.to_f / total
      scores = Hash.new(0.0)

      InvertedIndex.tokenize(query).uniq.each do |word|
        matches = @postings.fetch(word, [])
        # idf: a word in few documents is worth much more than one in nearly all of them.
        idf = Math.log(1.0 + ((total - matches.length + 0.5) / (matches.length + 0.5)))
        matches.each do |doc|
          tf = @term_counts[doc][word]
          # tf saturates: the 10th "shoes" adds far less than the 1st. Long documents are
          # damped (b) so they don't win just by containing more words.
          norm = tf * (k1 + 1.0) / (tf + (k1 * (1.0 - b + (b * @lengths[doc] / average))))
          scores[doc] += idf * norm
        end
      end

      scores.sort_by { |doc, score| [-score, doc] }.first(top)
    end

    # Words starting with `prefix`, most documents first. Binary search, not a scan.
    def complete(prefix, top: 5)
      @vocabulary ||= @postings.keys.sort
      prefix = prefix.downcase # the index holds tokenized (lowercase) words
      start_idx = @vocabulary.bsearch_index { |w| w >= prefix } || @vocabulary.length
      # "\uFFFF" sorts after every character a word can contain, so this lands just past
      # the last word that starts with the prefix.
      end_bound = "#{prefix}\uFFFF"
      end_idx = @vocabulary.bsearch_index { |w| w >= end_bound } || @vocabulary.length
      found = @vocabulary[start_idx...end_idx].map { |w| [w, @postings[w].length] }
      found.sort_by { |w, count| [-count, w] }.first(top)
    end

    private

    # Intersect a short list with a much longer one by binary-searching the long one.
    #
    # Walking both costs about long.length steps; this costs about short.length * log2(long.length).
    def probe(short, long)
      found = []
      low = 0
      short.each do |doc|
        low = (low...long.length).bsearch { |idx| long[idx] >= doc } || long.length # never search behind last match
        @examined += [1, (long.length - low).bit_length].max # steps of a binary search
        found << doc if low < long.length && long[low] == doc
      end
      found
    end
  end
end
