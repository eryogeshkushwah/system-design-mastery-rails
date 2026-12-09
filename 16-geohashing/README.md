# 16 · Geohashing

> Find what's near a point by turning locations into strings, and know why you must also search the cells next door.

## The problem

"Show restaurants within 500 m", "find the nearest available driver", "which friends are nearby?". You have millions of locations, and checking the distance to every single one for every request is far too slow.

Ordinary database indexes are good at one-dimensional things: numbers, strings, ranges, prefixes. A location has two dimensions, latitude and longitude, and "close in both" isn't something a normal index understands. You need a way to turn 2-D closeness into something 1-D.

## How it works

**Halve the map, over and over.** Start with the whole world. Is the point in the east or west half? That's 1 bit. Within that half, north or south? Another bit. Keep alternating longitude and latitude, halving each time. Every 5 bits become one character from a 32-symbol alphabet. That string is the **geohash**. Each extra character makes the **cell**, the rectangle the string stands for, about 32 times smaller.

**Shared prefix means same area.** All points inside cell `gcpvj` have hashes starting with `gcpvj`. So "everything in this cell" is a **prefix query**, which an ordinary database index answers fast (`WHERE geohash LIKE 'gcpvj0%'`).

**The edge problem.** The reverse isn't true. Two points 69 m apart can sit in different cells, and if the cell boundary is a big one, like the Greenwich meridian, their hashes share **no prefix at all**: `gcpuzg` and `u10hb5`. Search only your own cell and you miss everything just across the line.

**The fix: search 9 cells.** Pick a precision whose cells are at least as large as your search radius, then search your cell **plus its 8 neighbours**, and finally check the real distance to each candidate. Any point within the radius must be in one of those 9 cells.

## The code

All in [geohash.rb](geohash.rb):

- [`Geohashing.encode`](geohash.rb#L30-L61): the halving loop. Bits alternate longitude, latitude, longitude, ..., and every 5 bits become one base32 character. A spec checks the widely used reference value `u4pruydqqvj` for (57.64911, 10.40744).
- [`Geohashing.bounds`](geohash.rb#L64-L86): the reverse, from geohash to its rectangle.
- [`Geohashing.neighbours`](geohash.rb#L89-L107): steps one cell-width from the centre in all 8 directions and re-encodes. It wraps around the date line and skips steps past a pole.
- [`Geohashing.haversine_km`](geohash.rb#L110-L119): the real distance along the Earth's surface, used to filter candidates exactly.
- [`Geohashing::GeoIndex#nearby`](geohash.rb#L138-L148): cell plus neighbours, then the exact filter. `include_neighbours: false` exists to demonstrate the bug.

## Run it

```bash
ruby demo.rb
rspec
```

The demo is a simulation: random points around London stand in for shops, from a seeded generator. Distances are real. Real output:

```text
SIMULATION: random points around London stand in for shops; distances are real

[1/3] Cell size at London's latitude (51.5074, -0.1278):
        length   geohash     cell width x height
             4      gcpv     24.33 km x 19.55 km
             5     gcpvj       3.04 km x 4.89 km
             6    gcpvj0       0.76 km x 0.61 km
             7   gcpvj0d       0.10 km x 0.15 km

[2/3] The edge problem: two points either side of the Greenwich meridian
      gcpuzg and u10hb5: 69 m apart, shared prefix: 0 characters

[3/3] 50,000 shops. 20 searches for shops within 0.5 km (geohash length 6)
      method                          distance checks per search   results
      check every shop                                    50,000     exact
      geohash cell + 8 neighbours                            446     exact
      only the shops in my own cell, the shortcut, missed 875 of 1,646 real results

RESULT: searching 9 cells checked 446 shops instead of 50,000 and returned exactly the
        same results. Skipping the neighbours missed 53% of them, because nearby
        points can sit in different cells, even cells with no shared prefix.
```

What it shows:

- **Cells aren't square, and they shrink towards the poles.** At London's latitude a 5-character cell is 3.04 km wide and 4.89 km tall. Lines of longitude get closer together away from the equator: 4.89 × cos(51.5°) is about 3.04. Pick precision for the latitudes you serve.
- **The edge problem is huge, not rare.** Skipping the neighbours missed 53% of real results, because with a 0.5 km radius and cells about 0.7 km across, most search circles cross a cell edge.
- **The 9-cell search was exact,** identical to checking all 50,000 shops, while distance-checking only 446 per search.

## Predict, then run

Change one line in [demo.rb](demo.rb), write down what you expect, then run it.

1. **`PRECISION = 5`**: one character shorter, so each cell is about 3 km x 5 km. Still correct? How many shops does each search check?
   <details><summary>Answer</summary>

   ```text
   geohash cell + 8 neighbours                         12,248     exact
   ```
   Still exact, because a 3 km cell is far wider than the 0.5 km radius. But each search now checks 12,248 shops instead of 446: the 9 cells cover about 9 x 15 square km instead of 9 x 0.5. Too coarse is correct but slow.
   </details>

2. **`PRECISION = 7`**: one character longer, cells about 100 m across. Faster?
   <details><summary>Answer</summary>

   ```text
   geohash cell + 8 neighbours                             14  20 wrong
   RESULT: searching 9 cells checked 14 shops instead of 50,000, but 20 of 20 searches
   ```
   Much faster and completely wrong. A 0.5 km circle reaches far past a 100 m cell's 8 neighbours, so every search missed shops. Too fine is fast but wrong. The right length is the longest one whose cells are still at least the radius across; for 0.5 km at London's latitude, that's 6. Real systems pick the length per query from the radius.
   </details>

## Trade-offs

| | Geohash | Quadtree | Hexagonal grid (H3) |
|---|---|---|---|
| Storage | A string column with a normal index | A tree structure in memory | A 64-bit cell ID |
| Adapts to density | No: fixed cell size per precision | Yes: dense areas split further | No: fixed resolution per level |
| Neighbours | 8, with unequal distances to centres | Tree walk | 6, all the same distance away |
| Works in any database | Yes | Usually needs custom code | Needs the library |

- **Choose precision from the radius.** If cells are smaller than the radius, the 9 cells don't cover the circle and you miss results. If cells are much bigger, each search checks too many candidates. Systems that support many radii pick the precision per query.
- **Density varies wildly.** One cell in central London may hold 10,000 shops while a rural cell holds 2. Fixed-size cells make dense queries expensive; quadtrees split busy areas finer.
- **Moving objects.** Drivers move every few seconds. Updating a geohash is cheap, but at scale the index must take a high write rate, so it usually lives in memory.
- **What this chapter leaves out:** "k nearest" queries (expanding rings of cells until you have enough results), polygons, and anything near the poles, where cells become slivers.

## How it's done in production

- **Redis** has built-in geo commands. `GEOADD` stores locations in a sorted set: latitude and longitude bits "are interleaved to form a unique 52-bit integer", which a sorted set's double-precision score can represent without losing precision. Nearby searches are then range scans over that ordered score, the same "interleave, then use a 1-D index" idea as a geohash.
- **Elasticsearch**'s `geohash_grid` aggregation buckets points by geohash. Its documentation lists cell sizes per precision: about 39.1 km × 19.5 km at length 4, 4.9 km × 4.9 km at length 5, 1.2 km × 609.4 m at length 6, and 152.9 m × 152.4 m at length 7. Compare the demo's widths: smaller, because London is far from the equator.
- **H3**, developed at Uber, is "a geospatial indexing system that partitions the world into hexagonal cells" and is hierarchical. Hexagons have 6 neighbours, all at the same distance, which avoids the unequal corner neighbours of a rectangular grid.
- **In Ruby on Rails:** Rails apps store a `geohash` column with a standard B-tree index (using `text_pattern_ops` in PostgreSQL for prefix queries), use **PostGIS** (`rgeo` / `activerecord-postgis-adapter`) for exact spatial indexes, or call Redis `GEOADD` / `GEOSEARCH` via the `redis` gem for high-churn driver locations.

## Interview angle

1. "Design 'find restaurants within 1 km'." Store a geohash per restaurant with an index on it. At query time, compute the cell at a precision whose cells are at least 1 km, fetch the cell plus 8 neighbours with prefix queries, and filter by real distance. *Likely follow-up:* why the neighbours? Explain the edge problem.
2. "Two points share no geohash prefix. Are they far apart?" Not necessarily: the demo's pair is 69 m apart across the Greenwich meridian. Shared prefix implies closeness, but closeness doesn't imply a shared prefix. *Likely follow-up:* so how do you search correctly? Check the point's cell and its 8 neighbours, then filter by real distance. The demo shows that skipping the neighbours misses 53%.
3. "How do you pick the precision?" From the search radius and the latitude: cell width shrinks with cos(latitude). Too fine and you miss results; too coarse and you scan too many candidates. *Likely follow-up:* what goes wrong near the poles? Cells get narrow from east to west, so a precision that works at the equator covers far less ground there, and you need more cells for the same radius.
4. "Design 'nearest available driver' for a ride-hailing app." Drivers send locations every few seconds into an in-memory geo index (Redis GEO or a custom grid, sharded by region). Search expanding rings of cells until there are enough candidates, then rank by estimated travel time, not straight-line distance. *Likely follow-up:* how do you keep the index from going stale? Expire a driver's location if no update arrives for a few intervals, so drivers who went offline stop showing up.
5. "One cell in the city centre holds 50,000 points and queries there are slow. Fix it." Use a finer precision in dense areas, an adaptive structure like a quadtree, or pre-filter by another attribute (open now, category) before the distance check. *Likely follow-up:* what's a quadtree? A grid that splits a cell into four only when it holds too many points, so dense areas get small cells and empty areas stay large.
6. "Why does Redis store a 52-bit integer instead of a string?" A sorted set's score is a double, which holds integers up to 53 bits exactly, so an interleaved 52-bit code fits without rounding and gets ordered range scans for free. *Likely follow-up:* how does a radius search use that sorted set? Work out the score ranges for the centre cell and its neighbours, scan each range, and filter the results by real distance.
7. "Geohash vs. H3: when would you choose hexagons?" When equal-distance neighbours matter, such as smoothing demand heatmaps or computing travel-time rings, or when you need consistent cell areas for analytics. Geohash wins on simplicity and works in any database with a string index. *Likely follow-up:* why are hexagon neighbours equally far away? All six share an edge with the centre cell. A square has 4 edge neighbours and 4 corner neighbours that are farther away.
8. "How do you shard a geo service?" By region, often by geohash prefix (one shard per first few characters). Watch for hot regions like city centres, and for queries near shard boundaries, which need neighbour cells from another shard (chapter 12). *Likely follow-up:* why not shard by user ID instead? Nearby searches are by place, so user-ID shards would make every search ask every shard.

## Red flags

What makes an interviewer mark you down on this topic:

- Searching only the query's own cell.
- Scanning every point and computing distances.
- Choosing a precision without relating cell size to the search radius.
- Assuming a shared prefix is the only way two points can be close.

## Challenges

Build these yourself in [geohash.rb](geohash.rb), then run `rspec challenges_spec.rb`. Its specs fail until each challenge works, and pass when you've got it.

1. **Decode to a point:** turn a geohash back into a location and its error. *Hint:* `bounds` already gives the rectangle.
2. **The k nearest:** find the k closest points, exactly. *Hint:* search rings of cells at growing distance; stop when your k-th distance is no further than the edge of the area searched.

## Go further

- Redis, [GEOADD](https://redis.io/docs/latest/commands/geoadd/): interleaved 52-bit codes in a sorted set.
- Elasticsearch, [Geohash grid aggregation](https://www.elastic.co/guide/en/elasticsearch/reference/current/search-aggregations-bucket-geohashgrid-aggregation.html): the cell size table.
- [H3 documentation](https://h3geo.org/docs/): hexagonal hierarchical indexing.
