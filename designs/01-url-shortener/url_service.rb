# frozen_string_literal: true

# Design a URL shortener, end to end: four chapters wired together into one service.
#
# SIMULATION: the "servers" are objects, the "database" is a Hash, and time is a number the
# caller moves forward. What's real is the logic: every piece below is required, unchanged,
# from the chapter that teaches it.
#
# The path of a request:
#   client -> rate limiter (chapter 01: one token bucket per client)
#     shorten:  random 7-character code (chapter 05) -> database
#     redirect: cache cluster -> database, only on a cache miss
#   cache cluster = several cache servers, each an LRU cache (chapter 02), and a router that
#                   picks the server for each code: a hash ring (chapter 03) or hash % N.
#
# Terms used below:
#   cache server - one machine holding part of the cache. Each code lives on exactly one.
#   router       - the rule that maps a code to its cache server.
#   429          - the HTTP status for "too many requests"; 404 is "not found".

# Require the chapters, never copy them.
require_relative "../../01-rate-limiter/rate_limiter"
require_relative "../../02-lru-cache/lru_cache"
require_relative "../../03-consistent-hashing/consistent_hashing"
require_relative "../../05-url-shortener/url_shortener"

module Designs
  module URLShortenerDesign
    # The client sent too much, too fast. A real server answers 429 with this delay.
    class RateLimited < RuntimeError
      attr_reader :retry_after

      def initialize(client, retry_after)
        super(format("%<client>s is rate limited; retry in %<delay>.2f s", client: client, delay: retry_after))
        @retry_after = retry_after
      end
    end

    # Several LRU cache servers. The router decides which server holds each code.
    class CacheCluster
      attr_reader :routing

      def initialize(servers, capacity_each, routing: "ring")
        unless %w[ring modulo].include?(routing)
          raise ArgumentError, "routing must be 'ring' or 'modulo', got #{routing.inspect}"
        end
        raise ArgumentError, "a cache cluster needs at least one server" if servers.empty?

        @routing = routing
        @capacity = capacity_each
        @servers = {}
        @ring = HashRing.new(vnodes_per_node: 100)
        servers.each { |server| add_server(server) }
      end

      def add_server(name)
        if @servers.key?(name)
          # Check before touching anything: replacing the cache first would empty a live
          # server's cache and only then fail.
          raise ArgumentError, "cache server #{name.inspect} is already in the cluster"
        end

        # A new server starts empty: every code that now routes to it is a miss at first.
        # How many codes move is the whole difference between the two routers.
        @servers[name] = LRUCache.new(capacity: @capacity)
        @ring.add_node(name)
      end

      def server_for(code)
        return @ring.node_for(code) if @routing == "ring"

        ConsistentHashing.modulo_node(code, @servers.keys) # insertion order: stable for every caller
      end

      def get(code)
        @servers[server_for(code)].get(code)
      end

      def put(code, url)
        @servers[server_for(code)].put(code, url)
      end

      def lookups_per_server
        @servers.transform_values { |cache| cache.hits + cache.misses }
      end
    end

    # The whole shortener: rate limiting, code generation, caching and the database.
    class URLService
      attr_reader :cache, :codes, :database_reads, :rejected

      def initialize(cache, codes, burst:, rate_per_second:, clock:)
        raise ArgumentError, "burst must be >= 1, got #{burst}" if burst < 1
        raise ArgumentError, "rate_per_second must be > 0, got #{rate_per_second}" if rate_per_second <= 0

        @cache = cache
        @codes = codes
        @burst = burst
        @rate = rate_per_second
        @clock = clock
        @buckets = {} # one per client, created on first request
        @database = {} # stands in for the real database: code -> URL
        @database_reads = 0
        @rejected = 0
      end

      def shorten(client, url)
        admit!(client)
        unless url.start_with?("http://", "https://")
          # Chapter 05's rule: never let the shortener disguise a javascript: or data: link.
          raise ArgumentError, "only http(s) URLs can be shortened: #{url.inspect}"
        end

        code = @codes.next_code(@database)
        @database[code] = url
        code
      end

      # The long URL for `code`. Raises KeyError (a 404) for an unknown code.
      def redirect(client, code)
        admit!(client)
        url = @cache.get(code)
        return url unless url.nil?

        @database_reads += 1
        url = @database[code]
        if url.nil?
          # Not cached: an unknown code costs a database read every time it's asked for.
          # That's why the rate limiter matters for scrapers that guess codes.
          raise KeyError, "unknown code: #{code.inspect}"
        end

        @cache.put(code, url)
        url
      end

      def length
        @database.size
      end
      alias size length

      private

      def admit!(client)
        # The limiter runs before any other work, so a flood costs us one bucket check per
        # request instead of a database read. Real systems key this on API key or IP address.
        bucket = (@buckets[client] ||= TokenBucket.new(capacity: @burst, refill_rate: @rate, clock: @clock))
        return if bucket.allow

        @rejected += 1
        raise RateLimited.new(client, bucket.retry_after)
      end
    end
  end
end
