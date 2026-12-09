# frozen_string_literal: true

# Specs for scripts/make_flashcards.rb and the committed Anki deck.

require "tmpdir"
require_relative "../scripts/make_flashcards"

RSpec.describe MakeFlashcards do
  let(:root) { File.expand_path("..", __dir__) }
  let(:chapters) do
    Dir.glob(File.join(root, "[0-9][0-9]-*"))
       .select { |p| File.directory?(p) }
       .map { |p| File.basename(p)[0, 2] }
       .sort
  end
  let(:deck) { described_class.build }
  let(:cards) do
    deck.each_line(chomp: true)
        .reject { |line| line.start_with?("#") }
        .map { |line| line.split("\t", -1) }
  end

  it "matches the committed Anki deck" do
    committed = File.read(MakeFlashcards::OUT, encoding: "UTF-8")
    expect(committed).to eq(deck)
  end

  it "creates 8 cards for every chapter" do
    per_chapter = cards.map { |card| card[2][2, 2] }.tally
    expect(per_chapter.keys.sort).to eq(chapters)
    expect(per_chapter.values).to all(eq(8))
  end

  it "produces three clean fields per card with no leftover markdown or raw quotes" do
    cards.each do |fields|
      expect(fields.length).to eq(3)
      front, back = fields[0], fields[1]
      expect(front).not_to be_empty
      expect(back).not_to be_empty
      ['"', "`", "**"].each do |leftover|
        expect(front + back).not_to include(leftover)
      end
    end
  end

  def with_temp_readme(interview_angle)
    Dir.mktmpdir do |dir|
      folder = File.join(dir, "99-example")
      Dir.mkdir(folder)
      readme = File.join(folder, "README.md")
      File.write(readme, "# 99 · Example\n\n## Interview angle\n\n#{interview_angle}\n## Red flags\n")
      yield readme
    end
  end

  it "keeps wrapped second lines and follow-ups" do
    with_temp_readme("1. \"Why?\" First line\n   second line. *Likely follow-up:* what then?\n") do |readme|
      card = described_class.chapter_cards(readme).fetch(0)
      expect(card[1]).to eq("First line second line.<br><br><b>Likely follow-up:</b> what then?")
    end
  end

  it "raises ArgumentError on unreadable interview items" do
    with_temp_readme("1. Why is there no quote around this question?\n") do |readme|
      expect { described_class.chapter_cards(readme) }.to raise_error(ArgumentError)
    end
  end

  it "moves follow-ups onto their own line" do
    back = described_class.chapter_cards(File.join(root, "01-rate-limiter", "README.md"))[0][1]
    expect(back).to include("<br><br><b>Likely follow-up:</b> where does the limiter live")
  end
end
