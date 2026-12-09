# frozen_string_literal: true

# Specs for geohash.rb.

require "set"
require_relative "../geohash"

RSpec.describe Geohashing do
  describe ".encode and .bounds" do
    it "matches the reference example" do
      # The widely used reference value for (57.64911, 10.40744).
      expect(described_class.encode(57.64911, 10.40744, 11)).to eq("u4pruydqqvj")
    end

    it "extends the shorter hash with a longer one" do
      expect(described_class.encode(51.5, -0.12, 8)).to start_with(described_class.encode(51.5, -0.12, 4))
    end

    it "places any point inside its decoded cell bounds" do
      rng = Random.new(1)
      500.times do
        lat = rng.rand(-89.0..89.0)
        lon = rng.rand(-179.0..179.0)
        lat_min, lat_max, lon_min, lon_max = described_class.bounds(described_class.encode(lat, lon, 7))
        expect(lat).to be_between(lat_min, lat_max)
        expect(lon).to be_between(lon_min, lon_max)
      end
    end

    it "raises ArgumentError on invalid input" do
      [[91, 0, 5], [0, 181, 5], [0, 0, 0]].each do |args|
        expect { described_class.encode(*args) }.to raise_error(ArgumentError)
      end
    end

    it "rejects empty geohashes and names bad characters in bounds" do
      expect { described_class.bounds("") }.to raise_error(ArgumentError)
      expect { described_class.bounds("u1a") }.to raise_error(ArgumentError, /"a"/)
    end
  end

  describe ".neighbours" do
    it "returns eight distinct neighbours of the same length" do
      cells = described_class.neighbours("gcpvj0")
      expect(cells.uniq.length).to eq(8)
      expect(cells.all? { |c| c.length == 6 && c != "gcpvj0" }).to be(true)
    end

    it "crosses the Greenwich meridian" do
      west = described_class.encode(51.4779, -0.0005, 6)
      east = described_class.encode(51.4779, 0.0005, 6)
      expect(described_class.neighbours(west)).to include(east)
    end

    it "wraps at the date line" do
      east_edge = described_class.encode(0.0, 179.99, 4)
      expect(described_class.neighbours(east_edge)).to include(described_class.encode(0.0, -179.99, 4))
    end
  end

  describe ".haversine_km" do
    it "computes one degree of latitude as about 111.19 km" do
      expect(described_class.haversine_km(0, 0, 1, 0)).to be_within(0.05).of(111.19)
    end

    it "returns zero for distance to self" do
      expect(described_class.haversine_km(51.5, -0.1, 51.5, -0.1)).to eq(0.0)
    end
  end

  describe Geohashing::GeoIndex do
    it "matches brute-force search when searching 9 cells" do
      rng = Random.new(2)
      index = described_class.new(6)
      points = []
      3000.times do |n|
        lat = 48.85 + rng.rand(-0.05..0.05)
        lon = 2.35 + rng.rand(-0.07..0.07)
        points << [n.to_s, lat, lon]
        index.add(n.to_s, lat, lon)
      end
      30.times do
        lat = 48.85 + rng.rand(-0.04..0.04)
        lon = 2.35 + rng.rand(-0.06..0.06)
        exact = Set.new(
          points.select { |_n, p_lat, p_lon| Geohashing.haversine_km(lat, lon, p_lat, p_lon) <= 0.5 }
                .map(&:first)
        )
        expect(index.nearby(lat, lon, 0.5)).to eq(exact)
        expect(index.examined).to be < points.length
      end
    end

    it "misses a point just across the edge when searching only the own cell" do
      index = described_class.new(6)
      index.add("east", 51.4779, 0.0005)
      expect(index.nearby(51.4779, -0.0005, 0.2)).to eq(Set["east"])
      expect(index.nearby(51.4779, -0.0005, 0.2, include_neighbours: false)).to eq(Set.new)
    end

    it "rejects invalid precision at creation" do
      [0, -2].each do |bad_precision|
        expect { described_class.new(bad_precision) }.to raise_error(ArgumentError)
      end
    end

    it "matches brute force for randomized queries within the cell limit" do
      rng = Random.new(16)
      index = described_class.new(5)
      points = []
      2500.times do |n|
        lat = 40.70 + rng.rand(-0.15..0.15)
        lon = -74.00 + rng.rand(-0.15..0.15)
        points << [n.to_s, lat, lon]
        index.add(n.to_s, lat, lon)
      end
      # Precision 5 cells around 40.7N are about 4.89 km tall and 3.70 km wide.
      40.times do
        lat = 40.70 + rng.rand(-0.12..0.12)
        lon = -74.00 + rng.rand(-0.12..0.12)
        lat_min, lat_max, lon_min, lon_max = Geohashing.bounds(Geohashing.encode(lat, lon, 5))
        cell_h = Geohashing.haversine_km(lat_min, lon, lat_max, lon)
        cell_w = Geohashing.haversine_km(lat_max, lon_min, lat_max, lon_max)
        radius = rng.rand(0.2..[cell_h, cell_w].min)
        exact = Set.new(
          points.select { |_n, p_lat, p_lon| Geohashing.haversine_km(lat, lon, p_lat, p_lon) <= radius }
                .map(&:first)
        )
        expect(index.nearby(lat, lon, radius)).to eq(exact)
      end
    end

    it "can miss points when radius exceeds cell limit" do
      index = described_class.new(6) # cells about 0.61 km tall
      origin_lat = 48.85
      origin_lon = 2.35
      far_lat = origin_lat + 0.015 # about 1.67 km north, more than two cells away
      expect(Geohashing.haversine_km(origin_lat, origin_lon, far_lat, origin_lon)).to be < 2.0
      index.add("two-cells-away", far_lat, origin_lon)
      expect(index.nearby(origin_lat, origin_lon, 2.0)).to eq(Set.new)
    end

    it "handles the date line and poles" do
      # Across the 180-degree meridian at precision 4 (cells about 20 km x 39 km).
      dl_index = described_class.new(4)
      dl_index.add("west-side", 0.0, -179.99)
      dl_index.add("east-side", 0.0, 179.99)
      expect(dl_index.nearby(0.0, 179.99, 5.0)).to eq(Set["west-side", "east-side"])
      expect(dl_index.nearby(0.0, -179.99, 5.0)).to eq(Set["west-side", "east-side"])

      # Near the North and South poles where neighbours() must skip latitudes past +/-90.
      pole_index = described_class.new(4)
      pole_index.add("north", 89.95, 10.0)
      pole_index.add("south", -89.95, -20.0)
      expect(pole_index.nearby(89.96, 10.0, 2.0)).to eq(Set["north"])
      expect(pole_index.nearby(-89.96, -20.0, 2.0)).to eq(Set["south"])
    end
  end
end
