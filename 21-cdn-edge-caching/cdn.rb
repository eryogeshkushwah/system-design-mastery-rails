# frozen_string_literal: true

# A CDN edge cache: serve from nearby, revalidate cheaply, and get the cache key right.
#
# A *CDN* (content delivery network) runs caches, called *edges*, in many cities. A user talks to
# the nearest edge; only when the edge doesn't have a fresh copy does it ask your server, the
# *origin*. Done well, the origin sees a small fraction of the traffic and users get answers from
# a few milliseconds away.
#
# Reading order:
#   1. CDNEdgeCaching::Origin         - the real server: content, versions (ETags), and caching headers.
#   2. CDNEdgeCaching.normalized_key  - which requests count as "the same thing" (the most common CDN mistake).
#   3. CDNEdgeCaching::Edge           - fresh hit, stale-while-revalidate, conditional revalidation, or full miss.
#
# Terms used below (all standard HTTP):
#   max-age                - how many seconds a response stays fresh in a cache.
#   ETag                   - a version label for a response, like "v7".
#   If-None-Match / 304    - "I have version v7: still current?" If yes, the origin answers
#                            304 Not Modified with no body, so the edge keeps its copy.
#   stale-while-revalidate - after max-age, keep serving the stale copy for a few more seconds
#                            while refreshing it in the background, so nobody waits.

require "set"
require "uri"

module CDNEdgeCaching
  TRACKING_PARAMS = Set.new(%w[utm_source utm_medium utm_campaign fbclid gclid]).freeze
  KEY_CACHE = {} # bounded memo cache: the same URLs repeat constantly; parse each spelling once
  private_constant :KEY_CACHE

  Entry = Data.define(:etag, :stored_at)

  module_function

  def raw_key(url)
    url # every distinct spelling of a URL is its own cache entry
  end

  # Drop tracking parameters and sort the rest: same page, same key.
  #
  # URI.decode_www_form keeps blank values (`?download` -> `["download", ""]`). Dropping blank
  # values would give that URL the same key as the plain one, and the edge would serve one
  # response for both.
  def normalized_key(url)
    return KEY_CACHE[url] if KEY_CACHE.key?(url)

    uri = URI.parse(url)
    params = URI.decode_www_form(uri.query.to_s)
                .reject { |k, _v| TRACKING_PARAMS.include?(k) }
    # Sort by name only, preserving original relative order for repeated parameter names:
    # ?sort=price&sort=date may be a different page from ?sort=date&sort=price.
    sorted_params = params.each_with_index
                          .sort_by { |(k, _v), idx| [k, idx] }
                          .map(&:first)
    authority = if uri.host.nil?
                  ""
                elsif uri.port && uri.port != uri.default_port
                  "#{uri.host}:#{uri.port}"
                else
                  uri.host
                end
    result = "#{uri.scheme}://#{authority}#{uri.path}?#{URI.encode_www_form(sorted_params)}"
    KEY_CACHE.shift if KEY_CACHE.size >= 100_000
    KEY_CACHE[url] = result
  end

  # Simulated origin server tracking requests, bytes sent, and content versions.
  class Origin
    attr_reader :versions, :body_bytes, :max_age, :swr, :requests, :bytes_sent

    def initialize(versions, body_bytes, max_age, stale_while_revalidate: 0.0)
      @versions = versions # callable (path, time) -> content version number
      @body_bytes = body_bytes
      @max_age = max_age
      @swr = stale_while_revalidate
      @requests = 0
      @bytes_sent = 0
    end

    # Returns [status, etag]. A matching If-None-Match gets a 304 with no body.
    def fetch(url, now, if_none_match: nil)
      @requests += 1
      etag = "\"v#{@versions.call(URI.parse(url).path, now)}\""
      return [304, etag] if if_none_match == etag # "your copy is still current": headers only, no body

      @bytes_sent += @body_bytes
      [200, etag]
    end
  end

  # CDN edge cache deciding HIT, STALE, REVALIDATED (304), or MISS per request.
  class Edge
    attr_reader :origin, :key, :use_etags, :entries, :outcomes, :first_fetches

    def initialize(origin, key: CDNEdgeCaching.method(:normalized_key), use_etags: true)
      @origin = origin
      @key = key
      @use_etags = use_etags
      @entries = {}
      @outcomes = Hash.new(0)
      @first_fetches = 0 # misses for keys this edge had never seen
    end

    # Serve one request. Returns how: "HIT", "STALE", "REVALIDATED" (304), or "MISS".
    def get(url, now)
      cache_key = @key.call(url)
      entry = @entries[cache_key]
      age = entry ? now - entry.stored_at : nil

      outcome = if entry && age < @origin.max_age
                  "HIT"
                elsif entry && age < @origin.max_age + @origin.swr
                  # serve the old copy now; refresh behind the user's back
                  refresh(url, cache_key, entry, now)
                  "STALE"
                elsif entry
                  refresh(url, cache_key, entry, now) == 304 ? "REVALIDATED" : "MISS"
                else
                  _, etag = @origin.fetch(url, now)
                  @entries[cache_key] = Entry.new(etag, now)
                  @first_fetches += 1
                  "MISS"
                end

      @outcomes[outcome] += 1
      outcome
    end

    def hit_rate
      total = @outcomes.values.sum
      return 0.0 if total.zero?

      served_here = @outcomes["HIT"] + @outcomes["STALE"]
      served_here.to_f / total
    end

    private

    def refresh(url, cache_key, entry, now)
      # Conditional request: send our ETag; an unchanged page costs headers, not the body.
      status, etag = @origin.fetch(url, now, if_none_match: @use_etags ? entry.etag : nil)
      @entries[cache_key] = Entry.new(etag, now)
      status
    end
  end
end
