# frozen_string_literal: true

# Turn every chapter's "Interview angle" questions into one Anki flashcard deck.
#
# Usage (from the repo root):
#   ruby scripts/make_flashcards.rb           # write flashcards/system-design-mastery.tsv
#   ruby scripts/make_flashcards.rb --check   # fail if the committed deck is out of date
#
# The chapter READMEs are the single source of truth: each numbered item in "## Interview
# angle" starts with the question in quotes, then the answer hint, then sometimes a
# "*Likely follow-up:*". This script splits each item into the front and back of a card, so
# editing a README and re-running it keeps the deck in step. A spec runs --check's logic.
#
# The file is tab-separated text with Anki's file headers (Anki 2.1.54 or later reads them,
# see https://docs.ankiweb.net/importing/text-files.html#file-headers), so File > Import
# picks the separator, the deck name and the tags column by itself.

require "cgi"
require "fileutils"

module MakeFlashcards
  ROOT = File.expand_path("..", __dir__)
  OUT = File.join(ROOT, "flashcards", "system-design-mastery.tsv")
  HEADERS = [
    "#separator:Tab",
    "#html:true",
    "#deck:System Design Mastery",
    "#columns:Front\tBack\tTags",
    "#tags column:3"
  ].freeze

  # '1. "Question?" Answer...' The question ends at the first quote followed by a space,
  # which every README writes as ?" or ." (checked by the spec, which expects 8 cards per chapter).
  ITEM = /^\d+\. "(?<question>.+?[?.!])" (?<answer>.+)$/
  FOLLOW_UP = /\*(?:Likely )?[Ff]ollow-up:\*/

  module_function

  # Escaping first matters twice: a stray < must not become a tag, and a raw " would make
  # Anki's reader treat the field as quoted text.
  def to_html(markdown)
    text = markdown.gsub(/\[([^\]]+)\]\([^)]+\)/, '\1') # links: keep only the words
    text = CGI.escapeHTML(text)
    text = text.gsub(/`([^`]+)`/, '<code>\1</code>')
    text = text.gsub(/\*\*([^*]+)\*\*/, '<b>\1</b>')
    text.gsub(/\*([^*]+)\*/, '<i>\1</i>')
  end

  # Each '1. ...' item as one line. An indented line continues the item above it, so an
  # answer wrapped in the README keeps its second line (and its follow-up) on the card.
  def numbered_items(section)
    items = []
    in_item = false
    section.each_line(chomp: true) do |line|
      if line.match?(/^\d+\. /)
        items << line.strip
        in_item = true
      elsif in_item && line[0] =~ /\s/ && !line.strip.empty?
        items[-1] = "#{items[-1]} #{line.strip}"
      else
        in_item = false # a blank or unindented line ends the item
      end
    end
    items
  end

  def chapter_cards(readme)
    folder = File.basename(File.dirname(readme)) # for example "03-consistent-hashing"
    number, slug = folder.split("-", 2)
    content = File.read(readme, encoding: "UTF-8")
    title = content.lines.first.to_s.sub(/\A#+\s*/, "").strip
    section = content.split("## Interview angle", 2)[1] || ""
    section = section.split("\n## ", 2)[0] || ""

    numbered_items(section).map do |item|
      match = ITEM.match(item)
      unless match
        raise ArgumentError, "#{readme}: can't read interview item #{item[0, 60].inspect}; " \
                             'expected: N. "Question?" Answer...'
      end

      answer_part, follow_up = match[:answer].split(FOLLOW_UP, 2)
      front = "<small>#{to_html(title)}</small><br>#{to_html(match[:question])}"
      back = to_html(answer_part.strip)
      back += "<br><br><b>Likely follow-up:</b> #{to_html(follow_up.strip)}" if follow_up
      [front, back, "ch#{number} #{slug}"]
    end
  end

  def build(root = ROOT)
    rows = HEADERS.dup
    Dir.glob(File.join(root, "[0-9][0-9]-*", "README.md")).sort.each do |readme|
      chapter_cards(readme).each { |card| rows << card.join("\t") }
    end
    "#{rows.join("\n")}\n"
  end

  def card_count(deck)
    deck.each_line(chomp: true).count { |line| !line.empty? && !line.start_with?("#") }
  end

  def main(argv = ARGV)
    deck = build
    if argv.include?("--check")
      current = File.exist?(OUT) ? File.read(OUT, encoding: "UTF-8") : ""
      if current != deck
        warn "flashcards/system-design-mastery.tsv is out of date: run ruby scripts/make_flashcards.rb"
        return 1
      end
      puts "flashcards/system-design-mastery.tsv is up to date (#{card_count(deck)} cards)"
      return 0
    end

    FileUtils.mkdir_p(File.dirname(OUT))
    File.write(OUT, deck, encoding: "UTF-8", newline: :universal)
    puts "wrote flashcards/system-design-mastery.tsv (#{card_count(deck)} cards)"
    0
  end
end

exit(MakeFlashcards.main(ARGV)) if __FILE__ == $PROGRAM_NAME
