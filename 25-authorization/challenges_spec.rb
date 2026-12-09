# frozen_string_literal: true

# Challenges for chapter 25. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit authorization.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Spot the scan.
#   An IDOR attack looks like one user collecting many refusals. Give DocumentAPI a `denied`
#   array: every request that load_doc refuses (a missing ID or one the user may not touch)
#   appends [user.id, action, doc_id]. Successful requests append nothing. Then add
#   DocumentAPI#suspicious_users(threshold:) -> Array<String>: sorted IDs of users with at
#   least `threshold` refusals.
#
# Challenge 2 - Shares that expire.
#   Give DocumentAPI an optional `clock:` (default monotonic clock) and give share() an optional
#   `expires_at:` (a clock reading; nil means "never"). From expires_at on, the reader loses
#   access everywhere: read() refuses them AND list_readable() leaves the document out.
#   Keep the rule in one place, so the two can't disagree.

require_relative "authorization"

RSpec.describe "Chapter 25 Challenges" do
  let(:alice) { Authorization::User.new("alice", "acme") }
  let(:bob) { Authorization::User.new("bob", "acme") }
  let(:eve) { Authorization::User.new("eve", "globex") }

  let(:fake_clock_class) do
    Class.new do
      attr_accessor :now

      def initialize
        @now = 0.0
      end

      def call
        @now
      end
    end
  end

  describe "Challenge 1: Spot the scan" do
    it "records every refusal and ignores successes" do
      api = Authorization::DocumentAPI.new(SequentialCodes.new)
      doc_id = api.create(alice, "plan")
      api.read(alice, doc_id)

      [doc_id, "nothere"].each do |attempt|
        expect { api.read(eve, attempt) }.to raise_error(Authorization::NotFound)
      end

      expect(api.denied).to eq([["eve", "read", doc_id], ["eve", "read", "nothere"]])
    end

    it "flags users who accumulate many refusals" do
      api = Authorization::DocumentAPI.new(SequentialCodes.new)
      ids = Array.new(5) { |n| api.create(alice, "doc #{n}") }

      ids.each do |doc_id|
        expect { api.read(eve, doc_id) }.to raise_error(Authorization::NotFound)
      end
      expect { api.edit(bob, ids[0], "typo") }.to raise_error(Authorization::NotFound)

      expect(api.suspicious_users(threshold: 3)).to eq(["eve"])
      expect(api.suspicious_users(threshold: 1)).to eq(%w[bob eve])
    end
  end

  describe "Challenge 2: Shares that expire" do
    it "ends access at expires_at everywhere" do
      clock = fake_clock_class.new
      api = Authorization::DocumentAPI.new(SequentialCodes.new, clock: clock)
      doc_id = api.create(alice, "plan")
      api.share(alice, doc_id, bob, expires_at: 10.0)

      clock.now = 9.9
      expect(api.read(bob, doc_id)).to eq("plan")
      expect(api.list_readable(bob)).to eq([doc_id])

      clock.now = 10.0
      expect { api.read(bob, doc_id) }.to raise_error(Authorization::NotFound)
      expect(api.list_readable(bob)).to eq([])
      expect(api.read(alice, doc_id)).to eq("plan") # the owner is unaffected
    end

    it "keeps a share without expiry forever" do
      clock = fake_clock_class.new
      api = Authorization::DocumentAPI.new(SequentialCodes.new, clock: clock)
      doc_id = api.create(alice, "plan")
      api.share(alice, doc_id, bob)
      clock.now = 1e9
      expect(api.read(bob, doc_id)).to eq("plan")
    end
  end
end
