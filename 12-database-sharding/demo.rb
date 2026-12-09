# frozen_string_literal: true

# Demo: one orders table, four shards, three choices of shard key, measured.
#
# SIMULATION: each "database" is a Ruby Hash, and we count which shards each insert and query
# touches instead of measuring real latency. Customer activity is generated with a fixed seed,
# so the output is the same on every run.

require_relative "sharding"

SHARDS = 4
EXISTING = 10_000
NEW_ORDERS = 10_000
BIG_SHARE = 0.25 # share of orders placed by the one very large customer

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def order_id(n)
  format("order:%08d", n) # zero-padded so string order matches numeric order
end

def build_orders(start, count, rng)
  # One very large customer places BIG_SHARE of all orders; 999 others share the rest.
  (start...(start + count)).map do |n|
    customer = rng.rand < BIG_SHARE ? "big-corp" : "cust-#{rng.rand(999)}"
    { "order_id" => order_id(n), "customer" => customer }
  end
end

def spread(counts)
  total = counts.sum.to_f
  counts.map { |c| format("%8.0f%%", c / total * 100) }.join
end

def main
  rng = Random.new(42)
  old_rows = build_orders(0, EXISTING, rng)
  new_rows = build_orders(EXISTING, NEW_ORDERS, rng)

  # Range boundaries chosen when the table held orders 0-9,999: four equal ranges.
  boundaries = (1...SHARDS).map { |i| order_id(EXISTING * i / SHARDS) }
  tables = {
    "range on order_id" => DatabaseSharding::ShardedTable.new(
      DatabaseSharding::RangePartitioner.new(boundaries), "order_id"
    ),
    "hash on order_id" => DatabaseSharding::ShardedTable.new(
      DatabaseSharding::HashPartitioner.new(SHARDS), "order_id"
    ),
    "hash on customer" => DatabaseSharding::ShardedTable.new(
      DatabaseSharding::HashPartitioner.new(SHARDS), "customer"
    )
  }

  puts "SIMULATION: an orders table split over #{SHARDS} in-memory shards; we count shards touched"
  puts

  puts "[1/3] #{format_commas(NEW_ORDERS)} new orders arrive (order ids keep increasing). Share of writes:"
  header = (0...SHARDS).map { |i| format("%9s", "shard #{i}") }.join
  puts format("      %-20s%s", "shard key", header)
  tables.each do |name, table|
    old_rows.each { |row| table.insert(row["order_id"], row) }
    table.writes_per_shard = Array.new(SHARDS, 0) # count only the new traffic
    new_rows.each { |row| table.insert(row["order_id"], row) }
    puts format("      %-20s%s", name, spread(table.writes_per_shard))
  end
  puts

  puts "[2/3] Three queries. How many of the #{SHARDS} shards must each one ask?"
  low = order_id(4000)
  high = order_id(4099)
  puts format("      %-20s%11s%21s%14s", "shard key", "one order", "100 orders in a row", "one customer")
  tables.each do |name, table|
    if table.shard_key == "order_id"
      one = table.find_by_shard_key(order_id(1234))[1]
      span = table.find_shard_key_range(low, high)[1]
      customer = table.find_by_other_column("customer", "cust-7")[1]
    else
      one = table.find_by_other_column("order_id", order_id(1234))[1]
      span = table.find_by_other_column("order_id", low)[1] # no range help at all
      customer = table.find_by_shard_key("cust-7")[1]
    end
    puts format("      %-20s%11d%21d%14d", name, one, span, customer)
  end
  puts

  by_customer = tables["hash on customer"]
  sizes = by_customer.shards.map(&:length)
  big_share = (old_rows + new_rows).count { |r| r["customer"] == "big-corp" }.to_f / (EXISTING + NEW_ORDERS)
  puts format("[3/3] Sharding by customer: one customer (big-corp) places %.0f%% of orders", big_share * 100)
  skew = sizes.max.to_f / (sizes.sum.to_f / SHARDS) # 1.00x would be perfectly even
  puts format("      rows per shard: %s (biggest is %.2fx the average)",
              sizes.map { |s| format_commas(s) }.join(", "), skew)
  puts

  range_hot = tables["range on order_id"].writes_per_shard.max.to_f / NEW_ORDERS
  puts format("RESULT: range sharding on an increasing id sent %.0f%% of new writes to one shard; hashing",
              range_hot * 100)
  puts "        spread them evenly but made every range query ask all #{SHARDS} shards. Sharding by"
  if skew >= 1.25 # well past the few percent that hashing alone leaves
    puts "        customer made customer queries cheap, until one customer made its shard hot."
  else
    puts "        customer made customer queries cheap, and no customer was big enough to"
    puts format("        make a shard hot: the biggest held %.2fx the average.", skew)
  end
end

main if __FILE__ == $PROGRAM_NAME
