# frozen_string_literal: true

# An attacker with a normal login tries to read other people's documents, four ways.
#
# SIMULATION: an in-memory API with 3 companies, 300 users, and 3,000 documents.
# Output is the same on every run.

require_relative "authorization"

ORGS = %w[acme globex initech].freeze
USERS_PER_ORG = 100
DOCS_PER_USER = 10
GUESSES = 10_000
LEAKED = 25
PROBES = 2_000
CODE_LENGTH = 7 # characters in a random document ID

World = Data.define(:api, :attacker, :ids, :owner_of, :shared_with_attacker)

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

# 3 companies x 100 users x 10 documents. 10% are shared with a colleague, and 3 colleagues
# share one each with the attacker, so the demo can show sharing still works.
def build_world(api)
  rng = Random.new(42)
  users = ORGS.flat_map do |org|
    Array.new(USERS_PER_ORG) { |n| Authorization::User.new("#{org}-user#{n}", org, is_admin: n.zero?) }
  end

  owner_of = {}
  users.each do |user|
    DOCS_PER_USER.times do |n|
      owner_of[api.create(user, "#{user.id} note #{n}")] = user
    end
  end

  attacker = users[USERS_PER_ORG + 7] # globex-user7: an ordinary, logged-in employee
  shared = Set.new

  # Pick by creation order, not by ID, so every world below shares the same documents.
  owner_of.keys.sample(owner_of.size / 10, random: rng).each do |doc_id|
    owner = owner_of[doc_id]
    colleagues = users.select { |u| u.org == owner.org && u != owner }
    reader = colleagues.sample(random: rng)
    api.share(owner, doc_id, reader)
    shared.add(doc_id) if reader == attacker
  end

  users[(USERS_PER_ORG + 1)...(USERS_PER_ORG + 4)].each do |colleague| # 3 colleagues share with them
    doc_id, = owner_of.find { |_, owner| owner == colleague }
    api.share(colleague, doc_id, attacker)
    shared.add(doc_id)
  end

  World.new(
    api: api,
    attacker: attacker,
    ids: owner_of.keys,
    owner_of: owner_of,
    shared_with_attacker: shared
  )
end

# Try to read each ID. Returns [others' documents read, 403 answers, 404 answers].
def run_attack(world, doc_ids)
  stolen = []
  forbidden = 0
  missing = 0

  doc_ids.each do |doc_id|
    begin
      world.api.read(world.attacker, doc_id)
    rescue Authorization::Forbidden
      forbidden += 1
      next
    rescue Authorization::NotFound
      missing += 1
      next
    end

    owner = world.owner_of[doc_id]
    if owner != world.attacker && !world.shared_with_attacker.include?(doc_id)
      stolen << doc_id
    end
  end

  [stolen, forbidden, missing]
end

def main
  users = ORGS.length * USERS_PER_ORG
  docs = users * DOCS_PER_USER
  puts "SIMULATION: an in-memory document API, #{ORGS.length} companies, #{format_commas(users)} users, " \
       "#{format_commas(docs)} documents."
  puts "            The attacker is an ordinary employee with a valid login."
  puts

  rng = Random.new(7)
  alphabet = URLShortener::ALPHABET.chars
  guesses = Array.new(GUESSES) { Array.new(CODE_LENGTH) { alphabet[rng.rand(alphabet.length)] }.join }

  naive = build_world(Authorization::DocumentAPI.new(SequentialCodes.new, check: false))
  counting = (1..(docs + 1_000)).map { |n| URLShortener.encode_base62(n) } # their own IDs show the pattern
  by_counting, = run_attack(naive, counting) # missing IDs simply answer 404
  companies = by_counting.map { |doc_id| naive.owner_of[doc_id].org }.uniq
  puts "[1/4] Only the login is checked. IDs are sequential, so the attacker counts upward:"
  puts "      read #{format_commas(by_counting.length)} documents belonging to other people, " \
       "in #{companies.length} of #{ORGS.length} companies"
  puts

  hidden = build_world(Authorization::DocumentAPI.new(RandomCodes.new(CODE_LENGTH, Random.new(1)), check: false))
  # A leak only counts if the attacker had no right to the document: skip their own and
  # the ones shared with them, whatever the seed picks.
  others = hidden.ids.reject do |id|
    hidden.owner_of[id] == hidden.attacker || hidden.shared_with_attacker.include?(id)
  end
  leaked = others.sample(LEAKED, random: rng)
  guessed, = run_attack(hidden, guesses)
  via_leaks, = run_attack(hidden, leaked)
  puts "[2/4] Only the login is checked. IDs are random, #{CODE_LENGTH} characters:"
  puts "      #{format_commas(GUESSES)} guessed IDs: read #{guessed.length} documents"
  puts "      #{LEAKED} IDs seen in shared links, emails and logs: read #{via_leaks.length} of #{LEAKED}"
  puts

  secure = build_world(Authorization::DocumentAPI.new(RandomCodes.new(CODE_LENGTH, Random.new(1))))
  stolen, _, refused = run_attack(secure, secure.ids)
  allowed = secure.api.list_readable(secure.attacker).length
  puts "[3/4] Every request is checked against the policy, deny by default."
  puts "      The attacker tries all #{format_commas(secure.ids.length)} real IDs: read #{stolen.length} " \
       "documents that aren't theirs."
  puts "      Refused #{format_commas(refused)}; still readable: their #{DOCS_PER_USER} own and " \
       "#{allowed - DOCS_PER_USER} shared with them"
  puts

  loud = build_world(
    Authorization::DocumentAPI.new(RandomCodes.new(CODE_LENGTH, Random.new(1)), hide_existence: false)
  )
  probes = loud.ids.first(PROBES) + guesses.first(PROBES) # real IDs and made-up ones, mixed
  _, loud_403, loud_404 = run_attack(loud, probes)
  _, quiet_403, quiet_404 = run_attack(secure, secure.ids.first(PROBES) + guesses.first(PROBES))
  puts "[4/4] What does a refusal SAY? #{format_commas(2 * PROBES)} probes: " \
       "#{format_commas(PROBES)} real IDs, #{format_commas(PROBES)} made up"
  puts "      'not yours' answered as        403s      404s   real IDs it revealed"
  puts format("      %-23s%10s %9s %22s", "403 Forbidden", format_commas(loud_403),
              format_commas(loud_404), format_commas(loud_403))
  puts format("      %-23s%10s %9s %22s", "404 Not Found", format_commas(quiet_403),
              format_commas(quiet_404), format_commas(quiet_403))
  puts

  puts "RESULT: checking only the login let one employee read #{format_commas(by_counting.length)} " \
       "other people's documents."
  puts "        Random IDs hid them until IDs leaked (#{via_leaks.length} of #{LEAKED} read)."
  puts "        Checking every request: #{stolen.length}."
end

main if __FILE__ == $PROGRAM_NAME
