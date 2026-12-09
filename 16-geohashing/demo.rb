# frozen_string_literal: true

# Demo: geohash cell sizes, the edge problem, and nearby search vs scanning everything.
#
# SIMULATION: the points are random locations around London from a seeded generator, standing in
# for shops or drivers. Distances are real great-circle distances. Output is the same on every run.

require "set"
require_relative "geohash"

LONDON = [51.5074, -0.1278].freeze
POINTS = 50_000
QUERIES = 20
RADIUS_KM = 0.5
PRECISION = 6

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def cell_size_km(geohash)
  lat_min, lat_max, lon_min, lon_max = Geohashing.bounds(geohash)
  width = Geohashing.haversine_km(lat_min, lon_min, lat_min, lon_max)
  height = Geohashing.haversine_km(lat_min, lon_min, lat_max, lon_min)
  [width, height]
end

def common_prefix_length(left, right)
  left.chars.zip(right.chars).take_while { |a, b| a == b }.length
end

def main
  puts "SIMULATION: random points around London stand in for shops; distances are real"
  puts

  puts "[1/3] Cell size at London's latitude (#{LONDON[0]}, #{LONDON[1]}):"
  puts format("      %8s%10s%24s", "length", "geohash", "cell width x height")
  (4..7).each do |length|
    code = Geohashing.encode(*LONDON, length)
    width, height = cell_size_km(code)
    puts format("      %8d%10s%24s", length, code, format("%.2f km x %.2f km", width, height))
  end
  puts

  west = [51.4779, -0.0005]
  east = [51.4779, 0.0005]
  hash_w = Geohashing.encode(*west, PRECISION)
  hash_e = Geohashing.encode(*east, PRECISION)
  shared = common_prefix_length(hash_w, hash_e)
  puts "[2/3] The edge problem: two points either side of the Greenwich meridian"
  puts format("      %s and %s: %.0f m apart, shared prefix: %d characters",
              hash_w, hash_e, Geohashing.haversine_km(*west, *east) * 1000, shared)
  puts

  rng = Random.new(42)
  index = Geohashing::GeoIndex.new(PRECISION)
  points = []
  POINTS.times do |n|
    lat = LONDON[0] + rng.rand(-0.1..0.1)
    lon = LONDON[1] + rng.rand(-0.15..0.15)
    points << ["shop-#{n}", lat, lon]
    index.add("shop-#{n}", lat, lon)
  end

  examined_nine = 0
  mismatches = 0
  missed_one_cell = 0
  total_found = 0
  QUERIES.times do
    lat = LONDON[0] + rng.rand(-0.08..0.08)
    lon = LONDON[1] + rng.rand(-0.12..0.12)
    exact = Set.new(
      points.select { |_name, p_lat, p_lon| Geohashing.haversine_km(lat, lon, p_lat, p_lon) <= RADIUS_KM }
            .map(&:first)
    )
    found = index.nearby(lat, lon, RADIUS_KM)
    examined_nine += index.examined
    mismatches += 1 if found != exact
    one_cell = index.nearby(lat, lon, RADIUS_KM, include_neighbours: false)
    missed_one_cell += (exact - one_cell).size
    total_found += exact.size
  end

  puts format("[3/3] %s shops. %d searches for shops within %g km (geohash length %d)",
              format_commas(POINTS), QUERIES, RADIUS_KM, PRECISION)
  puts format("      %-30s%28s%10s", "method", "distance checks per search", "results")
  puts format("      %-30s%28s%10s", "check every shop", format_commas(POINTS), "exact")
  result_label = mismatches.zero? ? "exact" : "#{mismatches} wrong"
  puts format("      %-30s%28s%10s",
              "geohash cell + 8 neighbours", format_commas(examined_nine / QUERIES), result_label)
  puts "      only the shops in my own cell, the shortcut, missed #{format_commas(missed_one_cell)} of " \
       "#{format_commas(total_found)} real results"
  puts

  checked = "searching 9 cells checked #{format_commas(examined_nine / QUERIES)} shops instead of #{format_commas(POINTS)}"
  if mismatches > 0
    width, height = cell_size_km(Geohashing.encode(*LONDON, PRECISION))
    puts "RESULT: #{checked}, but #{mismatches} of #{QUERIES} searches"
    puts format("        came back wrong: a %.2f km x %.2f km cell is too small for a %g km radius,",
                width, height, RADIUS_KM)
    puts "        so the circle reaches past the 8 neighbours. Cells must be at least radius_km across."
    return
  end

  puts "RESULT: #{checked} and returned exactly the"
  missed_share = missed_one_cell.to_f / total_found
  puts format("        same results. Skipping the neighbours missed %.0f%% of them, because nearby",
              missed_share * 100)
  puts "        points can sit in different cells, even cells with no shared prefix."
end

main if __FILE__ == $PROGRAM_NAME
