# frozen_string_literal: true

require "set"
require_relative "../feed_service"

RSpec.describe Designs::NewsFeed do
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

  # One celebrity followed by `fans` users, plus "pal", whom only fan0 follows.
  def star(fans)
    graph = { "celeb" => Set.new, "pal" => Set.new }
    fans.times { |n| graph["fan#{n}"] = Set["celeb"] }
    graph["fan0"].add("pal")
    graph
  end

  def drain(feed)
    while feed.run_fanout(1_000) > 0
      # drain all fanout chunks
    end
  end

  describe "strategies" do
    it "pushes a post into each active follower's timeline" do
      feed = Designs::NewsFeed::FeedService.new(
        star(5),
        pull_above: Float::INFINITY,
        cached_timelines: 10,
        clock: fake_clock_class.new
      )
      5.times { |n| feed.read("fan#{n}") } # active: each now has a cached timeline
      reads_before = feed.lists_read
      post = feed.post("celeb")
      drain(feed)
      expect(feed.pending_jobs).to eq(0) # every job was acked
      expect(feed.timeline_writes).to eq(5)
      expect(feed.read("fan3")).to eq([post])
      expect(feed.lists_read).to eq(reads_before) # served from the cache: no queries
    end

    it "pulls every followed author and writes nothing" do
      feed = Designs::NewsFeed::FeedService.new(
        star(5),
        pull_above: -1,
        cached_timelines: 10,
        clock: fake_clock_class.new
      )
      post = feed.post("celeb")
      expect(feed.pending_jobs).to eq(0)
      expect(feed.read("fan0")).to eq([post])
      expect(feed.lists_read).to eq(2) # celeb and pal
      expect(feed.timeline_writes).to eq(0)
    end

    it "pulls only authors above the threshold in hybrid mode" do
      feed = Designs::NewsFeed::FeedService.new(
        star(5),
        pull_above: 3,
        cached_timelines: 10,
        clock: fake_clock_class.new
      )
      feed.post("celeb") # 5 followers: pulled
      expect(feed.pending_jobs).to eq(0)
      feed.post("pal") # 1 follower: pushed
      expect(feed.pending_jobs).to eq(1)

      at_threshold = Designs::NewsFeed::FeedService.new(
        star(5),
        pull_above: 5,
        cached_timelines: 10,
        clock: fake_clock_class.new
      )
      at_threshold.post("celeb") # exactly 5 followers is not MORE than 5: pushed
      expect(at_threshold.pending_jobs).to eq(1)
    end

    it "keeps timelines newest first and bounded" do
      feed = Designs::NewsFeed::FeedService.new(
        star(2),
        pull_above: Float::INFINITY,
        cached_timelines: 10,
        clock: fake_clock_class.new,
        timeline_length: 3
      )
      feed.read("fan1")
      posts = Array.new(5) { feed.post("celeb") }
      drain(feed)
      expect(feed.read("fan1")).to eq(posts.last(3).reverse)
      # Memory is the point of the bound, so check the stored timeline, not just the answer.
      expect(feed.cached_timeline("fan1").length).to eq(3)
    end
  end

  describe "strategy agreement" do
    it "shows every user the same timeline under every strategy" do
      # The property the design rests on: push, pull and hybrids are different ways to
      # build the SAME timeline. A small cache forces evictions and rebuilds along the way.
      rng = Random.new(1)
      users = Array.new(60) { |n| "u#{n}" }
      cumulative = []
      total = 0
      (60.downto(1)).each do |w|
        total += w
        cumulative << total
      end
      follows = users.each_with_object({}) do |u, graph|
        picked = Set.new(
          Array.new(8) do
            target = rng.rand(total)
            idx = cumulative.bsearch_index { |c| c > target } || (users.length - 1)
            users[idx]
          end
        )
        picked.delete(u)
        graph[u] = picked
      end
      script = Array.new(1_500) { [rng.rand < 0.3, users.sample(random: rng)] }
      timelines = [Float::INFINITY, -1, 5, 20].map do |pull_above|
        feed = Designs::NewsFeed::FeedService.new(
          follows,
          pull_above: pull_above,
          cached_timelines: 10,
          clock: fake_clock_class.new,
          timeline_length: 8,
          chunk: 4
        )
        script.each do |is_post, user|
          is_post ? feed.post(user) : feed.read(user)
          feed.run_fanout(2) # workers fall behind, then catch up below
        end
        drain(feed)
        users.each_with_object({}) { |u, map| map[u] = feed.read(u).map(&:id) }
      end
      timelines[1..].each do |other|
        expect(other).to eq(timelines[0])
      end
      expect(timelines[0].values).to include(satisfy { |list| !list.empty? }) # and they aren't all empty
    end
  end

  describe "cache behaviour" do
    it "skips inactive users and rebuilds on read without losing a post" do
      feed = Designs::NewsFeed::FeedService.new(
        star(3),
        pull_above: Float::INFINITY,
        cached_timelines: 1,
        clock: fake_clock_class.new
      )
      feed.read("fan1")
      feed.read("fan2") # evicts fan1: only one timeline fits
      post = feed.post("celeb")
      drain(feed)
      expect([feed.timeline_writes, feed.skipped]).to eq([1, 2]) # fan2 only
      expect(feed.read("fan1")).to eq([post]) # rebuilt from the post lists
    end

    it "does not count a delivery as a visit" do
      # Fan-out must not touch the LRU order or its hit counts: a celebrity's followers
      # would otherwise look active forever, and the least recent reader would be wrong.
      feed = Designs::NewsFeed::FeedService.new(
        star(2),
        pull_above: Float::INFINITY,
        cached_timelines: 10,
        clock: fake_clock_class.new
      )
      feed.read("fan0")
      feed.read("fan1") # two misses: both timelines are new
      feed.post("celeb")
      drain(feed)
      expect(feed.cache_hit_rate).to eq(0.0)
    end

    it "does not duplicate a post rebuilt before delivery" do
      feed = Designs::NewsFeed::FeedService.new(
        star(2),
        pull_above: Float::INFINITY,
        cached_timelines: 10,
        clock: fake_clock_class.new
      )
      post = feed.post("celeb")
      expect(feed.read("fan1")).to eq([post]) # rebuilt while the job still waits
      drain(feed)
      expect(feed.read("fan1")).to eq([post])
      expect(feed.timeline_writes).to eq(0)
    end
  end

  describe "fan-out lag" do
    it "takes one job per chunk for a big fan-out" do
      clock = fake_clock_class.new
      feed = Designs::NewsFeed::FeedService.new(
        star(25),
        pull_above: Float::INFINITY,
        cached_timelines: 30,
        clock: clock,
        chunk: 10
      )
      post = feed.post("celeb")
      expect(feed.pending_jobs).to eq(3) # 25 followers in chunks of 10
      3.times do
        expect(feed.lags).not_to have_key(post.id) # not every follower has it yet
        feed.run_fanout(1) # one job a second
        clock.now += 1
      end
      expect(feed.lags[post.id]).to eq(2)
    end

    it "makes an ordinary post wait behind a celebrity fan-out" do
      clock = fake_clock_class.new
      feed = Designs::NewsFeed::FeedService.new(
        star(25),
        pull_above: Float::INFINITY,
        cached_timelines: 30,
        clock: clock,
        chunk: 10
      )
      feed.post("celeb")
      ordinary = feed.post("pal") # one follower, but queued behind 3 celebrity jobs
      while feed.run_fanout(1) > 0
        clock.now += 1
      end
      expect(feed.lags[ordinary.id]).to eq(3)
    end
  end

  describe "settings validation" do
    it "rejects invalid settings" do
      [{ timeline_length: 0 }, { chunk: 0 }].each do |settings|
        expect do
          Designs::NewsFeed::FeedService.new(
            star(1),
            pull_above: Float::INFINITY,
            cached_timelines: 10,
            clock: fake_clock_class.new,
            **settings
          )
        end.to raise_error(ArgumentError)
      end
      expect do
        Designs::NewsFeed::FeedService.new(
          star(1),
          pull_above: Float::INFINITY,
          cached_timelines: 0,
          clock: fake_clock_class.new
        )
      end.to raise_error(ArgumentError)
    end

    it "raises KeyError when following an unknown user" do
      expect do
        Designs::NewsFeed::FeedService.new(
          { "a" => Set["ghost"] },
          pull_above: Float::INFINITY,
          cached_timelines: 10,
          clock: fake_clock_class.new
        )
      end.to raise_error(KeyError)
    end
  end
end
