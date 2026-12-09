# frozen_string_literal: true

# Demo: find 3 differences between two 100,000-key replicas, prove membership, and see
# why leaves and nodes must be hashed differently.
#
# SIMULATION: two in-memory replicas of a key-value store; keys and values are generated.
# Output is the same on every run.

require "digest"
require_relative "merkle_tree"

KEYS = 100_000
BUCKETS = 1024 # each leaf covers one range of keys, the way Cassandra and Dynamo split data

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def bucket_of(key)
  Digest::SHA256.digest(key.encode("UTF-8"))[0, 4].unpack1("N") % BUCKETS
end

# One leaf per bucket: the bucket's keys and values, sorted, as binary strings.
def leaves_for(replica)
  buckets = Array.new(BUCKETS) { [] }
  replica.each_key { |key| buckets[bucket_of(key)] << key }
  leaves = buckets.map { |b| b.sort.map { |k| "#{k}=#{replica[k]}" }.join("\n").b }
  [leaves, buckets]
end

def main
  puts "SIMULATION: two in-memory replicas of a key-value store with generated data"
  puts

  replica_a = (0...KEYS).each_with_object({}) { |n, h| h["user:#{n}"] = "v#{n}" }
  replica_b = replica_a.dup
  replica_b["user:4242"] = "stale" # a write B missed
  replica_b["user:77"] = "stale"
  replica_b.delete("user:90001") # a key B never received
  leaves_a, buckets_a = leaves_for(replica_a)
  leaves_b, = leaves_for(replica_b)
  tree_a = MerkleTrees::MerkleTree.new(leaves_a)
  tree_b = MerkleTrees::MerkleTree.new(leaves_b)

  puts "[1/3] Replicas A and B hold #{format_commas(KEYS)} keys in #{format_commas(BUCKETS)} key ranges. Do they match?"
  puts "      roots: A #{tree_a.root.unpack1('H*')[0, 16]}...  B #{tree_b.root.unpack1('H*')[0, 16]}... " \
       "equal: #{tree_a.root == tree_b.root}"
  ranges = tree_a.diff(tree_b)
  keys_checked = ranges.sum { |r| buckets_a[r].length }
  wrong = ranges.flat_map { |r| buckets_a[r].select { |k| replica_a[k] != replica_b[k] } }.sort
  puts "      walking down only where hashes differ: #{tree_a.comparisons} hash comparisons " \
       "found #{ranges.length} bad ranges"
  puts "      then comparing just those ranges' #{format_commas(keys_checked)} keys found: #{wrong.join(', ')}"
  puts "      (comparing every key directly would mean sending #{format_commas(KEYS)} key hashes)"
  puts

  index = [500, BUCKETS - 1].min # any leaf works; 500 when there are that many
  proof = tree_a.proof(index)
  puts "[2/3] Prove range #{index} is part of A, to someone who knows only A's root"
  puts "      proof: #{proof.length} hashes (#{format_commas(proof.length * 32)} bytes) for #{format_commas(BUCKETS)} leaves"
  genuine = MerkleTrees.verify(leaves_a[index], index, BUCKETS, proof, tree_a.root)
  tampered = MerkleTrees.verify(leaves_a[index] + "!".b, index, BUCKETS, proof, tree_a.root)
  puts "      genuine leaf verifies: #{genuine}"
  puts "      tampered leaf verifies: #{tampered}"
  puts

  first = "alice=10".b
  second = "bob=20".b
  honest = [first, second]
  forged = [Digest::SHA256.digest(first) + Digest::SHA256.digest(second)]
  puts "[3/3] Two different datasets: ['alice=10', 'bob=20'] and one 64-byte leaf made of"
  puts "      their two hashes glued together. Do their roots collide?"
  same_rule = MerkleTrees.root_without_domain_separation(honest) ==
              MerkleTrees.root_without_domain_separation(forged)
  rfc_rule = MerkleTrees::MerkleTree.new(honest).root ==
             MerkleTrees::MerkleTree.new(forged).root
  puts "      same hash rule for leaves and nodes: #{same_rule}"
  puts "      0x00 / 0x01 prefixes (RFC 6962):     #{rfc_rule}"
  puts

  puts "RESULT: #{tree_a.comparisons} hash comparisons located all #{wrong.length} differences " \
       "among #{format_commas(KEYS)} keys; a #{proof.length}-hash proof"
  puts "        verified membership; and without separate leaf and node hashing, a forged"
  puts "        dataset produced the same root as the real one."
end

main if __FILE__ == $PROGRAM_NAME
