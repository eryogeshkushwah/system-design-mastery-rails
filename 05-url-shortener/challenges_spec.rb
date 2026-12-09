# frozen_string_literal: true

# Challenges for chapter 05. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit url_shortener.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Custom aliases.
#   Give URLShortener#shorten an optional `alias:` keyword argument. If given, use it as the
#   code. Reject aliases that aren't 3 to 30 base62 characters, and aliases already taken, with
#   ArgumentError. Generated codes must never collide with an alias.
#
# Challenge 2 - Scrambled sequential codes.
#   Add ScrambledCodes.new(length): a code strategy that still uses a counter (so it never
#   collides) but doesn't LOOK sequential. Map counter n to (n * MULTIPLIER) % 62**length,
#   with MULTIPLIER coprime to 62**length, then base62-encode and pad to `length` with "0".
#   Add #unscramble(code) -> Integer to reverse it. Neighbouring codes must look unrelated.
#   (This hides order from casual guessing; it is not encryption.)

require_relative "url_shortener"

RSpec.describe "Chapter 05 Challenges" do
  describe "Challenge 1: Custom aliases" do
    let(:shortener) { URLShortener.new(SequentialCodes.new) }

    it "uses the alias as the code" do
      expect(shortener.shorten("https://e.com/x", alias: "launch")).to eq("launch")
      expect(shortener.resolve("launch")).to eq("https://e.com/x")
    end

    it "raises ArgumentError for taken and invalid aliases" do
      shortener.shorten("https://e.com/x", alias: "launch")
      ["launch", "ab", "has space", "x" * 31, "emoji-no"].each do |bad|
        expect { shortener.shorten("https://e.com/y", alias: bad) }.to raise_error(ArgumentError)
      end
    end

    it "skips taken aliases when generating sequential codes" do
      shortener.shorten("https://e.com/a", alias: "abc")
      codes = Array.new(100) { |n| shortener.shorten("https://e.com/#{n}") }
      expect(codes).not_to include("abc")
    end
  end

  describe "Challenge 2: Scrambled sequential codes" do
    let(:codes) { ScrambledCodes.new(7) }
    let(:made) { Array.new(1000) { codes.next_code({}) } }

    it "generates unique fixed-length codes" do
      expect(made.uniq.length).to eq(1000)
      expect(made).to all(satisfy { |c| c.length == 7 })
    end

    it "reverses codes with unscramble" do
      expect(made.first(50).map { |c| codes.unscramble(c) }).to eq((1..50).to_a)
    end

    it "makes neighbouring codes look unrelated" do
      shared = made.each_cons(2).count { |a, b| a[0, 4] == b[0, 4] }
      expect(shared).to be < 50 # sequential codes would share their prefix almost always
    end
  end
end
