# frozen_string_literal: true

# Challenges for chapter 13. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit idempotency.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - A retry budget.
#   Retries multiply load during an outage. Add Idempotency::RetryBudget.new(ratio:):
#   record_request is called for every first attempt, and can_retry? -> Boolean allows a retry
#   only while retries_so_far < ratio * requests_so_far (each allowed retry counts). With
#   ratio: 0.1, 100 requests allow at most 10 retries.
#
# Challenge 2 - Replay failures too.
#   Give Idempotency::IdempotencyStore an optional cache_errors: keyword argument (default false).
#   When true, an operation that raises is stored like a result: a retry with the same key
#   raises the SAME exception again instead of re-running the operation (this is how Stripe
#   treats 500s).

require_relative "idempotency"

RSpec.describe "Chapter 13 Challenges" do
  describe "Challenge 1: Retry budget" do
    it "caps retries at the ratio" do
      budget = Idempotency::RetryBudget.new(ratio: 0.1)
      100.times { budget.record_request }
      allowed = (0...50).count { budget.can_retry? }
      expect(allowed).to eq(10)
    end

    it "earns more retries as more requests arrive" do
      budget = Idempotency::RetryBudget.new(ratio: 0.5)
      budget.record_request
      budget.record_request
      expect([budget.can_retry?, budget.can_retry?]).to eq([true, false])
      budget.record_request
      budget.record_request
      expect(budget.can_retry?).to be(true)
    end
  end

  describe "Challenge 2: Cache errors" do
    it "replays a stored failure without rerunning" do
      store = Idempotency::IdempotencyStore.new(ttl_seconds: 100, cache_errors: true, clock: -> { 0.0 })
      calls = []

      3.times do
        expect do
          store.handle("k", {}) do
            calls << 1
            raise ArgumentError, "card declined"
          end
        end.to raise_error(ArgumentError)
      end
      expect(calls.length).to eq(1)
    end

    it "still retries failures by default" do
      store = Idempotency::IdempotencyStore.new(ttl_seconds: 100, clock: -> { 0.0 })
      calls = []

      flaky = lambda do
        calls << 1
        raise IOError, "blip" if calls.length == 1

        "ok"
      end

      expect { store.handle("k", {}, &flaky) }.to raise_error(IOError)
      expect(store.handle("k", {}, &flaky)).to eq("ok")
    end
  end
end
