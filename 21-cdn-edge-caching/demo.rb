# frozen_string_literal: true

# Demo: a CDN in front of one origin: load, latency, ETags, stale-while-revalidate, cache keys.
#
# SIMULATION: 5 edge caches and 1 origin in memory. Requests, pages and update times come from a
# seeded generator. Latency uses two stated assumptions, not measurements: a user is 20 ms
# (round trip) from the nearest edge, and an edge is 150 ms from the origin. Output is the same
# on every run.

require_relative "cdn"

EDGES = 5
PAGES = 200
REQUESTS = 50_000
MINUTES = 10
USER_TO_EDGE_MS = 20
EDGE_TO_ORIGIN_MS = 150
BODY_BYTES = 50_000
MAX_AGE = 60
SWR = 30 # seconds: Cache-Control max-age and stale-while-revalidate

TRAFFIC_CACHE = {}

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def weighted_choices(rng, items, weights, count)
  cumulative = []
  total = 0.0
  weights.each do |w|
    total += w
    cumulative << total
  end
  Array.new(count) do
    target = rng.rand * total
    idx = cumulative.bsearch_index { |c| c > target } || (cumulative.length - 1)
    items[idx]
  end
end

# [time, edge, url]. Page k is requested with weight 1/k; some links carry tracking.
def traffic(tracking)
  return TRAFFIC_CACHE[tracking] if TRAFFIC_CACHE.key?(tracking)

  rng = Random.new(5)
  items = (1..PAGES).to_a
  weights = items.map { |k| 1.0 / k }
  pages = weighted_choices(rng, items, weights, REQUESTS)
  out = pages.map do |page|
    lang = rng.rand(2).zero? ? "en" : "fr"
    query = ["lang=#{lang}", "page=#{page % 3}"]
    if tracking
      query = query.shuffle(random: rng) # different sites link with parameters in a different order
      query << "utm_source=site#{rng.rand(50)}" if rng.rand < 0.5
    end
    url = "https://shop.example/product/#{page}?#{query.join('&')}"
    [rng.rand * (MINUTES * 60), rng.rand(EDGES), url]
  end
  TRAFFIC_CACHE[tracking] = out.sort_by(&:first)
end

def page_versions(seed: 9)
  rng = Random.new(seed) # each page changes on its own schedule: every 2 to 20 minutes
  (1..PAGES).each_with_object({}) do |k, h|
    h["/product/#{k}"] = 120.0 + (rng.rand * (1200.0 - 120.0))
  end
end

def run_simulation(max_age:, swr: 0.0, etags: true, key: CDNEdgeCaching.method(:normalized_key), tracking: false)
  period = page_versions
  versions = ->(path, now) { (now / period[path]).to_i }
  origin = CDNEdgeCaching::Origin.new(versions, BODY_BYTES, max_age, stale_while_revalidate: swr)
  edges = Array.new(EDGES) { CDNEdgeCaching::Edge.new(origin, key: key, use_etags: etags) }
  traffic(tracking).each do |now, edge, url|
    edges[edge].get(url, now)
  end
  [origin, edges]
end

def waited_on_origin(edges)
  edges.sum { |e| e.outcomes["MISS"] + e.outcomes["REVALIDATED"] }
end

def main
  puts "SIMULATION: #{EDGES} edge caches + 1 origin; #{format_commas(REQUESTS)} requests over #{MINUTES} " \
       "minutes to #{PAGES} pages"
  puts "            assumed round trips: user-edge #{USER_TO_EDGE_MS} ms, edge-origin " \
       "#{EDGE_TO_ORIGIN_MS} ms"
  puts

  origin, edges = run_simulation(max_age: MAX_AGE)
  waits = waited_on_origin(edges)
  cdn_ms = USER_TO_EDGE_MS + (EDGE_TO_ORIGIN_MS * waits.to_f / REQUESTS)
  puts "[1/4] Pages cached for #{MAX_AGE} s (Cache-Control: max-age=#{MAX_AGE})"
  puts format("      %-16s%16s%14s", "", "origin requests", "avg latency")
  puts format("      %-16s%16s%11d ms", "no CDN", format_commas(REQUESTS), USER_TO_EDGE_MS + EDGE_TO_ORIGIN_MS)
  puts format("      %-16s%16s%11.0f ms", "with CDN", format_commas(origin.requests), cdn_ms)
  puts

  with_tags, = run_simulation(max_age: MAX_AGE, etags: true)
  without, = run_simulation(max_age: MAX_AGE, etags: false)
  revalidated = edges.sum { |e| e.outcomes["REVALIDATED"] }
  puts "[2/4] Expired copies are revalidated with If-None-Match"
  puts "      #{format_commas(revalidated)} came back 304 Not Modified (no body). Origin bytes sent: " \
       "#{format('%.0f', with_tags.bytes_sent / 1e6)} MB with ETags,"
  puts "      #{format('%.0f', without.bytes_sent / 1e6)} MB without."
  puts

  _, swr_edges = run_simulation(max_age: MAX_AGE, swr: SWR)
  first = swr_edges.sum(&:first_fetches)
  puts "[3/4] Add stale-while-revalidate=#{SWR}: requests that waited on the origin"
  puts "      without: #{format_commas(waits)}    with: #{format_commas(waited_on_origin(swr_edges))} " \
       "(#{format_commas(first)} of them a page's first request at that edge,"
  puts "      the rest pages nobody asked for in over #{MAX_AGE + SWR} s)"
  puts

  _, raw_edges = run_simulation(max_age: MAX_AGE, key: CDNEdgeCaching.method(:raw_key), tracking: true)
  _, norm_edges = run_simulation(max_age: MAX_AGE, key: CDNEdgeCaching.method(:normalized_key), tracking: true)
  raw_hits = raw_edges.sum(&:hit_rate) / EDGES
  norm_hits = norm_edges.sum(&:hit_rate) / EDGES
  puts "[4/4] Real links carry tracking parameters (?utm_source=...) in any order"
  puts format("      cache key = full URL:        hit rate %.1f%%", raw_hits * 100)
  puts format("      tracking stripped, sorted:   hit rate %.1f%%", norm_hits * 100)
  puts

  puts "RESULT: the CDN cut origin requests from #{format_commas(REQUESTS)} to " \
       "#{format_commas(origin.requests)} and average latency from " \
       "#{USER_TO_EDGE_MS + EDGE_TO_ORIGIN_MS} to #{format('%.0f', cdn_ms)} ms."
  puts format("        A careless cache key dropped the hit rate from %.0f%% to %.0f%% for the same pages.",
              norm_hits * 100, raw_hits * 100)
end

main if __FILE__ == $PROGRAM_NAME
