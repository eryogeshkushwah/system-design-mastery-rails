# frozen_string_literal: true

# A URL shortener: base62 codes, two ways to make them, and a cache in front of the store.
#
# A *URL shortener* turns https://example.com/a/very/long/path into a short code like `aZ3`. It
# saves the pair, and when someone opens the short link it looks the code up and redirects them.
#
# Reading order:
#   1. URLShortener.encode_base62 / decode_base62 - turn a number into a short string and back.
#   2. SequentialCodes / RandomCodes              - two ways to choose the next code.
#   3. URLShortener                               - store, cache (chapter 02's LRU cache), lookups.
#
# Terms used below:
#   base62    - writing numbers with 62 symbols (0-9, a-z, A-Z) instead of 10, so they're short
#               and safe to put in a URL.
#   enumerate - guess valid codes by walking through them in order (aaa, aab, aac, ...).

# Reuse chapter 02's cache by requiring it, not copying it.
require_relative "../02-lru-cache/lru_cache"

# 1, 2, 3, ... in base62. Shortest possible codes, never a collision, but guessable.
class SequentialCodes
  def initialize
    @counter = 0
  end

  def next_code(_taken)
    @counter += 1
    URLShortener.encode_base62(@counter)
  end
end

# A random fixed-length code. Unguessable, but two links could get the same code.
class RandomCodes
  attr_reader :length, :collisions

  def initialize(length, rng)
    raise ArgumentError, "length must be >= 1, got #{length}" if length < 1

    @length = length
    @rng = rng # injected, so specs and the demo are repeatable
    @collisions = 0
  end

  def next_code(taken)
    capacity = URLShortener::BASE**@length
    if taken.size >= capacity
      taken_in_space = taken.each_key.count do |code|
        code.length == @length && code.each_char.all? { |c| URLShortener::ALPHABET.include?(c) }
      end
      if taken_in_space >= capacity
        raise IndexError, "all #{capacity} codes of length #{@length} are taken"
      end
    end

    loop do
      code = Array.new(@length) { URLShortener::ALPHABET[@rng.rand(URLShortener::BASE)] }.join
      return code unless taken.key?(code)

      # Rare until the code space fills up (the "birthday problem"), but it must be
      # handled: overwriting would silently send someone else's link to your URL.
      @collisions += 1
    end
  end
end

# Stores short codes -> long URLs, with an LRU cache in front of the store.
class URLShortener
  ALPHABET = (("0".."9").to_a + ("a".."z").to_a + ("A".."Z").to_a).join.freeze
  BASE = ALPHABET.length # 62

  attr_reader :store_reads

  def self.encode_base62(number)
    raise ArgumentError, "number must be >= 0, got #{number}" if number < 0
    return ALPHABET[0] if number.zero?

    digits = []
    while number > 0
      number, remainder = number.divmod(BASE)
      digits << ALPHABET[remainder]
    end
    digits.reverse.join # we produced the lowest digit first
  end

  def self.decode_base62(code)
    raise ArgumentError, "base62 code cannot be empty" if code.empty?

    number = 0
    code.each_char do |char|
      position = ALPHABET.index(char)
      raise ArgumentError, "not a base62 character: #{char.inspect}" if position.nil?

      number = number * BASE + position
    end
    number
  end

  def initialize(codes, cache_capacity: 100)
    @codes = codes
    @store = {} # stands in for the database: code -> long URL
    @cache = LRUCache.new(capacity: cache_capacity)
    @store_reads = 0 # how often we had to go to the "database"
  end

  def shorten(url)
    unless url.start_with?("http://", "https://")
      # Refuse javascript:, data: and friends: a shortener must not become a way to
      # disguise a script behind an innocent-looking link.
      raise ArgumentError, "only http(s) URLs can be shortened: #{url.inspect}"
    end

    code = @codes.next_code(@store)
    @store[code] = url
    code
  end

  # The URL for `code`. Checks the cache first; the store only on a miss.
  def resolve(code)
    url = @cache.get(code)
    return url unless url.nil?

    @store_reads += 1
    url = @store[code]
    raise KeyError, "unknown code: #{code.inspect}" if url.nil?

    @cache.put(code, url)
    url
  end

  def cache_hit_rate
    @cache.hit_rate
  end

  def length
    @store.size
  end
  alias size length
end
