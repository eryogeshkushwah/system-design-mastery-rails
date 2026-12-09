# frozen_string_literal: true

# Challenges for chapter 16. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit geohash.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Decode to a point.
#   Add Geohashing.decode(geohash) -> [lat, lon, lat_error, lon_error]: the centre of the cell,
#   plus half its height and width (how far the real point could be from the centre).
#
# Challenge 2 - The k nearest.
#   Add Geohashing::GeoIndex#k_nearest(lat, lon, k) -> Array of [name, distance_km], nearest
#   first. Start with the cell and its neighbours, and keep widening the ring of cells until you
#   are SURE nothing outside could be closer than your k-th result. Must match brute force
#   exactly.

require_relative "geohash"

RSpec.describe "Chapter 16 Challenges" do
  describe "Challenge 1: Decode to a point" do
    it "lands within the error bounds on round-trip" do
      rng = Random.new(1)
      200.times do
        lat = rng.rand(-80.0..80.0)
        lon = rng.rand(-170.0..170.0)
        c_lat, c_lon, e_lat, e_lon = Geohashing.decode(Geohashing.encode(lat, lon, 8))
        expect((c_lat - lat).abs).to be <= e_lat
        expect((c_lon - lon).abs).to be <= e_lon
      end
    end

    it "produces smaller errors for longer hashes" do
      expect(Geohashing.decode("u4pruydqqvj")[2]).to be < Geohashing.decode("u4pru")[2]
    end
  end

  describe "Challenge 2: The k nearest" do
    it "matches brute force" do
      rng = Random.new(2)
      index = Geohashing::GeoIndex.new(6)
      points = []
      2000.times do |n|
        lat = 40.7 + rng.rand(-0.05..0.05)
        lon = -74.0 + rng.rand(-0.07..0.07)
        points << ["p#{n}", lat, lon]
        index.add("p#{n}", lat, lon)
      end
      10.times do
        lat = 40.7 + rng.rand(-0.04..0.04)
        lon = -74.0 + rng.rand(-0.06..0.06)
        exact = points.map { |name, p_lat, p_lon| [Geohashing.haversine_km(lat, lon, p_lat, p_lon), name] }
                      .sort
                      .first(5)
        got = index.k_nearest(lat, lon, 5)
        expect(got.map(&:first)).to eq(exact.map(&:last))
      end
    end

    it "widens the search for sparse data" do
      index = Geohashing::GeoIndex.new(7)
      index.add("far", 40.75, -74.0) # several cells away from the query
      expect(index.k_nearest(40.70, -74.0, 1).map(&:first)).to eq(["far"])
    end
  end
end
