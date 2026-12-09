# frozen_string_literal: true

# Test yourself: a terminal quiz over every chapter.
#
#   ruby quiz.rb          10 random questions from all chapters
#   ruby quiz.rb 03       every question for chapter 03
#   ruby quiz.rb all      every question, shuffled
#
# Type the letter of your answer. After each question you see whether you were right, why,
# and which chapter to reread. Standard library only.

require_relative "quiz/questions"

module SystemDesignQuiz
  USAGE = <<~TEXT.chomp
    Test yourself: a terminal quiz over every chapter.

        ruby quiz.rb          10 random questions from all chapters
        ruby quiz.rb 03       every question for chapter 03
        ruby quiz.rb all      every question, shuffled

    Type the letter of your answer. After each question you see whether you were right, why,
    and which chapter to reread. Standard library only.
  TEXT

  LETTERS = %w[a b c d].freeze
  ROOT_DIR = File.expand_path(__dir__)

  module_function

  def chapter_folder(chapter)
    matches = Dir.glob(File.join(ROOT_DIR, "#{chapter}-*")).select { |p| File.directory?(p) }.sort
    matches.empty? ? chapter : File.basename(matches.first)
  end

  def ask(question, ask_input:, say:)
    say.call("\n[#{question.chapter}] #{question.prompt}")
    question.options.each_with_index do |option, idx|
      say.call("   #{LETTERS[idx]}) #{option}")
    end
    valid = LETTERS.first(question.options.length)
    choice = ""
    until valid.include?(choice)
      raw = ask_input.call("   your answer: ")
      raise Interrupt if raw.nil?

      choice = raw.strip.downcase[0].to_s
    end
    correct = LETTERS.index(choice) == question.answer
    verdict = correct ? "correct" : "not quite: the answer is #{LETTERS[question.answer]}"
    say.call("   #{verdict}. #{question.explanation}")
    say.call("   reread: #{chapter_folder(question.chapter)}/README.md") unless correct
    correct
  end

  def run(selection, rng, ask_input: ->(prompt) { $stdout.print(prompt); $stdin.gets }, say: ->(text) { puts text })
    chosen =
      if selection == "random"
        QUESTIONS.sample(10, random: rng)
      else
        filtered = QUESTIONS.select { |q| selection == "all" || q.chapter == selection }
        raise ArgumentError, "no questions for chapter #{selection.inspect}" if filtered.empty?

        filtered.shuffle(random: rng)
      end

    score = chosen.count { |question| ask(question, ask_input: ask_input, say: say) }
    say.call("\nScore: #{score} / #{chosen.length}")
    [score, chosen.length]
  end

  def main(argv = ARGV)
    if argv.first == "-h" || argv.first == "--help"
      puts USAGE
      return 0
    end

    selection =
      if argv.empty?
        "random"
      elsif argv.first == "all"
        "all"
      else
        argv.first.rjust(2, "0")
      end

    run(selection, Random.new)
    0
  rescue Interrupt
    puts "\nbye"
    0
  rescue ArgumentError => e
    puts "#{e.message} (run with --help for usage)"
    1
  end
end

exit(SystemDesignQuiz.main(ARGV)) if __FILE__ == $PROGRAM_NAME
