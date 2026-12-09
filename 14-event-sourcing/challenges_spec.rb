# frozen_string_literal: true

# Challenges for chapter 14. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit event_sourcing.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - A projection across accounts.
#   Add EventSourcing::TotalBalances: catch_up(store, streams) reads new events from each
#   stream and keeps balances[stream] up to date. It must remember how far it has read in each
#   stream, so calling catch_up twice never counts an event twice.
#
# Challenge 2 - Upcasting an old event name.
#   Years ago, withdrawals were stored as kind "Debit". Stored events never change, so teach
#   EventSourcing::Account#apply to treat "Debit" exactly like "Withdrew". Old and new streams
#   must give the same balance.

require_relative "event_sourcing"

RSpec.describe "Chapter 14 Challenges" do
  def opened(store, stream, *deposits)
    store.append(stream, "Opened", 0, expected_version: 0)
    deposits.each { |amount| store.append(stream, "Deposited", amount, expected_version: nil) }
  end

  describe "Challenge 1: Projection across accounts" do
    it "tracks every stream" do
      store = EventSourcing::EventStore.new
      opened(store, "a", 100)
      opened(store, "b", 30, 20)
      view = EventSourcing::TotalBalances.new
      view.catch_up(store, %w[a b])
      expect(view.balances).to eq({ "a" => 100, "b" => 50 })
    end

    it "never double-counts when catching up twice" do
      store = EventSourcing::EventStore.new
      opened(store, "a", 100)
      view = EventSourcing::TotalBalances.new
      view.catch_up(store, ["a"])
      view.catch_up(store, ["a"])
      store.append("a", "Withdrew", 40, expected_version: nil)
      view.catch_up(store, ["a"])
      expect(view.balances["a"]).to eq(60)
    end
  end

  describe "Challenge 2: Upcasting" do
    it "counts legacy Debit events as withdrawals" do
      # Written years ago by the old code, whose store accepted "Debit". New code never
      # writes it, so it stays out of ACCOUNT_KINDS: only apply has to understand it.
      store = EventSourcing::EventStore.new(kinds: EventSourcing::ACCOUNT_KINDS + ["Debit"])
      opened(store, "old", 100)
      store.append("old", "Debit", 30, expected_version: nil)
      expect(EventSourcing::Account.load(store, "old").balance).to eq(70)
    end
  end
end
