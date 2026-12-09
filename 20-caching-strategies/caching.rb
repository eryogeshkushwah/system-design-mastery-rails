# frozen_string_literal: true

# Caching strategies: when to fill the cache, when to write through it, and stampedes.
#
# Chapter 02 built a cache. This chapter is about *using* one in front of a database: who loads
# data into it, what happens on a write, and what happens when a very popular entry expires and
# thousands of requests notice at the same moment.
#
# Reading order:
#   1. CachingStrategies::Database             - counts reads and writes, so strategies can be compared.
#   2. CacheAside, WriteThrough, WriteBack     - three ways to put a cache in front of it.
#   3. CachingStrategies.simulate_hot_key      - one hot entry expiring, with three defences.
#
# Terms used below:
#   cache-aside   - the app reads the cache; on a miss it loads from the database and fills the
#                   cache. On a write it updates the database and deletes the cached copy.
#   write-through - every write goes to the database AND the cache, so the cache stays warm.
#   write-back    - writes go only to the cache and reach the database later, in batches.
#   stampede      - a hot entry expires and many requests reload it from the database at once.

require "set"

module CachingStrategies
  # Counting in-memory key-value store standing in for a database.
  class Database
    attr_accessor :data
    attr_reader :reads, :writes

    def initialize
      @data = {}
      @reads = 0
      @writes = 0
    end

    def read(key)
      @reads += 1
      @data[key]
    end

    def write(key, value)
      @writes += 1
      @data[key] = value
    end
  end

  # Lazy-loading cache: reads fill on miss; writes update the database and invalidate the cache.
  class CacheAside
    attr_reader :db, :cache, :hits, :misses

    def initialize(db)
      @db = db
      @cache = {}
      @hits = 0
      @misses = 0
    end

    def hit_rate
      lookups = @hits + @misses
      lookups.zero? ? 0.0 : @hits.to_f / lookups
    end

    def get(key)
      if @cache.key?(key)
        @hits += 1
        return @cache[key]
      end

      @misses += 1
      value = @db.read(key) # miss: load it, then keep a copy
      @cache[key] = value unless value.nil?
      value
    end

    def set(key, value)
      @db.write(key, value)
      # Delete rather than update: two writers updating the cache in the wrong order could
      # leave the OLDER value cached. Deleting means the next read loads the truth.
      @cache.delete(key)
    end
  end

  # Eager cache: every write updates both the database and the cache.
  class WriteThrough < CacheAside
    def set(key, value)
      @db.write(key, value)
      @cache[key] = value # warm immediately, even if nobody ever reads it
    end
  end

  # Buffered cache: writes land only in the cache and are flushed to the database in batches.
  class WriteBack < CacheAside
    attr_reader :dirty

    def initialize(db)
      super(db)
      @dirty = Set.new # in the cache but not yet in the database
    end

    def set(key, value)
      @cache[key] = value
      @dirty.add(key) # ten writes to one key between flushes cost ONE database write
    end

    def flush
      @dirty.sort.each { |key| @db.write(key, @cache[key]) }
      flushed = @dirty.size
      @dirty = Set.new
      flushed
    end

    # The cache node dies. Dirty entries never reached the database: they're gone.
    def crash
      lost = @dirty.size
      @cache = {}
      @dirty = Set.new
      lost
    end
  end

  StampedeResult = Data.define(:db_loads, :waited, :early_by)

  module_function

  # One hot cache entry that expires at `expiry`; recomputing it takes `recompute` seconds.
  #
  # mode "naive":         every request that finds it expired recomputes it.
  # mode "single-flight": the first one recomputes; the others wait for that one result.
  # mode "xfetch":        before expiry, each request recomputes early with a probability that
  #                       rises as expiry nears (Vattani et al., VLDB 2015).
  def simulate_hot_key(arrivals, expiry, recompute, mode, rng, beta: 1.0)
    raise ArgumentError, "unknown mode #{mode.inspect}" unless %w[naive single-flight xfetch].include?(mode)
    raise ArgumentError, "recompute must be positive" if recompute <= 0
    raise ArgumentError, "beta must be positive" if beta <= 0

    loads = 0
    waited = 0
    original_expiry = expiry
    first_start = nil
    lands_at = nil # when the first recompute already under way will refresh the cache

    arrivals.sort.each do |now|
      if !lands_at.nil? && now >= lands_at
        expiry = Float::INFINITY # fresh again: everyone after this hits
        lands_at = nil
      end

      if now < expiry
        # Still valid. XFetch's test from the paper: recompute early if
        # now - delta * beta * ln(random()) >= expiry. ln(random()) is negative, so this
        # "pretends it's later than it is" by a random amount that's usually small.
        # rand can return exactly 0.0, where log is undefined; 1.0 (no head start) is the safe
        # stand-in (unlike Python, 0.0 is truthy in Ruby so check .zero? explicitly).
        if mode == "xfetch" && lands_at.nil?
          draw = rng.rand
          draw = 1.0 if draw.zero?
          if now - (recompute * beta * Math.log(draw)) >= expiry
            loads += 1
            waited += 1
            lands_at = now + recompute
            first_start ||= now
          end
        end
        next
      end

      if mode == "single-flight" && !lands_at.nil?
        waited += 1 # join the recompute already in flight instead of starting another
        next
      end

      loads += 1
      waited += 1 # this request reloads from the database
      if lands_at.nil?
        lands_at = now + recompute
        first_start ||= now
      end
    end

    early = first_start.nil? ? 0.0 : [0.0, original_expiry - first_start].max
    StampedeResult.new(loads, waited, early)
  end
end
