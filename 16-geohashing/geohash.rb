# frozen_string_literal: true

# Geohashing: turn a location into a short string so "nearby" becomes "similar prefix".
#
# Finding the restaurants within 1 km of you by measuring the distance to every restaurant on
# Earth is far too slow. A *geohash* repeatedly halves the map: is the point in the east or west
# half? North or south? Each answer is one bit, and the bits are written in a 32-letter
# alphabet. Points close together usually share a long prefix, so an ordinary database index on
# the string can find candidates fast.
#
# Reading order:
#   1. Geohashing.encode / bounds - point -> geohash, and geohash -> the rectangle it stands for.
#   2. Geohashing.neighbours      - the 8 cells around a cell. Needed because of the edge problem.
#   3. Geohashing.haversine_km    - real distance on a sphere, to filter candidates exactly.
#   4. Geohashing::GeoIndex       - points grouped by geohash prefix; search a cell and neighbours.
#
# Terms used below:
#   precision    - number of characters. More characters = smaller cells.
#   edge problem - two points can be metres apart but sit in different cells, even cells whose
#                  hashes share no prefix at all. Searching one cell misses them.

require "set"

module Geohashing
  BASE32 = "0123456789bcdefghjkmnpqrstuvwxyz" # no a, i, l, o: they're easy to misread
  EARTH_RADIUS_KM = 6371.0

  module_function

  def encode(lat, lon, precision)
    unless lat.between?(-90, 90) && lon.between?(-180, 180)
      raise ArgumentError, "invalid coordinates: #{lat}, #{lon}"
    end
    raise ArgumentError, "precision must be >= 1, got #{precision}" if precision < 1

    lat_range = [-90.0, 90.0]
    lon_range = [-180.0, 180.0]
    code = +""
    bits = 0
    value = 0
    use_lon = true # bits alternate: longitude first
    while code.length < precision
      span, coordinate = use_lon ? [lon_range, lon] : [lat_range, lat]
      middle = (span[0] + span[1]) / 2.0
      value <<= 1
      if coordinate >= middle
        value |= 1 # upper half
        span[0] = middle
      else
        span[1] = middle
      end
      use_lon = !use_lon
      bits += 1
      if bits == 5 # every 5 bits make one base32 character
        code << BASE32[value]
        bits = 0
        value = 0
      end
    end
    code
  end

  # [lat_min, lat_max, lon_min, lon_max] of the cell `geohash` stands for.
  def bounds(geohash)
    raise ArgumentError, "geohash must not be empty" if geohash.nil? || geohash.empty?

    lat_range = [-90.0, 90.0]
    lon_range = [-180.0, 180.0]
    use_lon = true
    geohash.each_char do |char|
      value = BASE32.index(char)
      raise ArgumentError, "invalid geohash character #{char.inspect}" if value.nil?

      4.downto(0) do |shift|
        span = use_lon ? lon_range : lat_range
        middle = (span[0] + span[1]) / 2.0
        if ((value >> shift) & 1) == 1
          span[0] = middle
        else
          span[1] = middle
        end
        use_lon = !use_lon
      end
    end
    [lat_range[0], lat_range[1], lon_range[0], lon_range[1]]
  end

  # The 8 surrounding cells, found by stepping one cell-width from the centre.
  def neighbours(geohash)
    lat_min, lat_max, lon_min, lon_max = bounds(geohash)
    height = lat_max - lat_min
    width = lon_max - lon_min
    centre_lat = (lat_min + lat_max) / 2.0
    centre_lon = (lon_min + lon_max) / 2.0
    result = []
    [-1, 0, 1].each do |d_lat|
      [-1, 0, 1].each do |d_lon|
        lat = centre_lat + d_lat * height
        # skip ourselves, and stepping past a pole
        next if (d_lat.zero? && d_lon.zero?) || !(lat > -90.0 && lat < 90.0)

        lon = ((centre_lon + d_lon * width + 180.0) % 360.0) - 180.0 # wrap at the date line
        result << encode(lat, lon, geohash.length)
      end
    end
    result
  end

  # Great-circle distance: the shortest path along the Earth's surface.
  def haversine_km(lat1, lon1, lat2, lon2)
    rad = Math::PI / 180.0
    phi1 = lat1 * rad
    phi2 = lat2 * rad
    d_phi = phi2 - phi1
    d_lambda = (lon2 - lon1) * rad
    a = (Math.sin(d_phi / 2.0)**2) +
        Math.cos(phi1) * Math.cos(phi2) * (Math.sin(d_lambda / 2.0)**2)
    2.0 * EARTH_RADIUS_KM * Math.asin(Math.sqrt(a))
  end

  # In-memory geospatial index grouping points by geohash prefix.
  class GeoIndex
    attr_reader :precision, :examined

    def initialize(precision)
      raise ArgumentError, "precision must be >= 1, got #{precision}" if precision < 1

      @precision = precision
      @cells = Hash.new { |h, k| h[k] = [] }
      @examined = 0 # candidates distance-checked by the last search
    end

    def add(name, lat, lon)
      @cells[Geohashing.encode(lat, lon, @precision)] << [name, lat, lon]
    end

    # Names within radius_km. Only correct if a cell is at least radius_km across.
    def nearby(lat, lon, radius_km, include_neighbours: true)
      cell = Geohashing.encode(lat, lon, @precision)
      cells = [cell] + (include_neighbours ? Geohashing.neighbours(cell) : [])
      candidates = cells.flat_map { |c| @cells.fetch(c, []) }
      @examined = candidates.length
      Set.new(
        candidates.select do |_name, p_lat, p_lon|
          Geohashing.haversine_km(lat, lon, p_lat, p_lon) <= radius_km
        end.map(&:first)
      )
    end
  end
end
