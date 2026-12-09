# frozen_string_literal: true

# Design a news feed, end to end: fan-out on write, fan-out on read, and the hybrid.
#
# SIMULATION: the servers are one object, the network is method calls, and time is a number the
# caller moves forward. What's real is the logic, and two chapters are required unchanged:
#
#   post:   append to the author's post list, the source of truth. Then, unless the author has
#           more than `pull_above` followers, one fan-out job per chunk of followers goes on a
#           queue (chapter 06).
#   fanout: workers take jobs, oldest first, and copy the post into each follower's timeline.
#   read:   the user's cached timeline (chapter 02's LRU: only recently active users keep one;
#           anyone else's is rebuilt), merged with the newest posts of every followed author
#           who is pulled.
#
# Terms used below:
#   timeline                  - the newest posts from the people a user follows: what the app shows.
#   fan-out on write ("push") - copy each post into every follower's timeline as it's posted.
#   fan-out on read ("pull")  - build the timeline when it's read, from each author's posts.
#   pull_above                - authors with more followers than this are pulled, everyone else is
#                               pushed. Float::INFINITY is pure push, -1 is pure pull, and anything
#                               between is a hybrid.
#   lag                       - seconds from posting until the post is in every follower's timeline.

# Require the chapters, never copy them.
require_relative "../../02-lru-cache/lru_cache"
require_relative "../../06-message-queue/message_queue"

module Designs
  module NewsFeed
    # id is set in ONE place, in posting order, so a bigger id is always a newer post.
    Post = Data.define(:id, :author, :posted_at)

    class FeedService
      attr_reader :following, :followers, :pull_above, :timeline_length, :chunk,
                  :timeline_writes, :lists_read, :skipped, :lags

      def initialize(follows, pull_above:, cached_timelines:, clock:, timeline_length: 50, chunk: 100)
        if timeline_length < 1 || chunk < 1
          raise ArgumentError, "timeline_length and chunk must be >= 1"
        end

        @following = follows.transform_values { |authors| authors.to_a.sort }
        @followers = follows.keys.each_with_object({}) { |user, map| map[user] = [] }
        @following.each do |user, authors|
          authors.each { |author| @followers.fetch(author) << user } # KeyError means an unknown author
        end
        @pull_above = pull_above
        @timeline_length = timeline_length
        @chunk = chunk
        @clock = clock
        @posts = follows.keys.each_with_object({}) { |user, map| map[user] = [] } # the truth
        @by_id = {}
        @next_id = 0
        @cache = LRUCache.new(capacity: cached_timelines)
        # The same Array objects as the cache holds, so fan-out can write into a timeline
        # without calling cache.get, which would count a delivery as the user visiting.
        @lists = {}
        @jobs = MessageQueue::Queue.new("fanout", 30.0, clock: clock)
        @chunks_left = {}
        @timeline_writes = 0 # post ids copied into timelines: the write cost
        @lists_read = 0 # authors' post lists read while building timelines: the read cost
        @skipped = 0 # deliveries skipped because the follower has no cached timeline
        @lags = {} # post id -> lag, for pushed posts once delivered
      end

      def pulled?(author)
        @followers[author].length > @pull_above
      end

      def post(author)
        post = Post.new(@next_id += 1, author, @clock.call)
        @posts[author] << post
        @by_id[post.id] = post
        return post if pulled?(author) || @followers[author].empty? # readers fetch it themselves on read

        starts = (0...@followers[author].length).step(@chunk).to_a
        @chunks_left[post.id] = starts.length
        starts.each { |start| @jobs.send("#{post.id} #{start}") } # chunks, so workers share big fan-outs
        post
      end

      # Workers handle up to `jobs` chunks, oldest first. Returns how many they handled.
      def run_fanout(jobs)
        done = 0
        while done < jobs && (job = @jobs.receive)
          post_id_str, start_str = job.body.split
          post_id = post_id_str.to_i
          start = start_str.to_i
          post = @by_id[post_id]
          @followers[post.author][start, @chunk].each do |follower|
            timeline = @lists[follower]
            if timeline.nil?
              # Not active lately, so no cached timeline: skip the write. If they come
              # back, their timeline is rebuilt from the post lists, which have this post.
              @skipped += 1
            elsif !timeline.include?(post_id) # a rebuild or a retried job may have added it
              idx = timeline.bsearch_index { |id| id >= post_id } || timeline.length
              timeline.insert(idx, post_id)
              timeline.shift(timeline.length - @timeline_length) if timeline.length > @timeline_length
              @timeline_writes += 1
            end
          end
          @jobs.delete(job.receipt) # only after the writes: a crash means a retry
          @chunks_left[post_id] -= 1
          @lags[post_id] = @clock.call - post.posted_at if @chunks_left[post_id].zero?
          done += 1
        end
        done
      end

      def pending_jobs
        @jobs.length
      end

      # The user's timeline, newest first.
      def read(user)
        timeline = @cache.get(user)
        if timeline.nil? # not active lately: rebuild what fan-out would have written
          pushed_authors = @following[user].reject { |a| pulled?(a) }
          timeline = newest_for(pushed_authors)
          evicted = @cache.put(user, timeline)
          @lists[user] = timeline
          @lists.delete(evicted[0]) unless evicted.nil? # stop fanning out to the least recent reader
        end
        pulled_authors = @following[user].select { |a| pulled?(a) }
        pulled = newest_for(pulled_authors)
        merged = (timeline | pulled).sort.last(@timeline_length)
        merged.reverse_each.map { |post_id| @by_id[post_id] }
      end

      def cache_hit_rate
        @cache.hit_rate
      end

      def cached_timeline(user)
        @lists[user]&.dup
      end

      private

      def newest_for(authors)
        newest = []
        authors.each do |author|
          @lists_read += 1 # one query per author: pulling many authors is slow
          @posts[author].last(@timeline_length).each { |post| newest << post.id }
        end
        newest.sort.last(@timeline_length)
      end
    end
  end
end
