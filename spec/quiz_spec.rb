# frozen_string_literal: true

# Specs for quiz.rb and its question bank.

require "stringio"
require_relative "../quiz"

RSpec.describe SystemDesignQuiz do
  let(:root) { File.expand_path("..", __dir__) }
  let(:chapters) do
    Dir.glob(File.join(root, "[0-9][0-9]-*"))
       .select { |p| File.directory?(p) }
       .map { |p| File.basename(p)[0, 2] }
       .sort
  end

  describe "question bank" do
    it "has 4 questions for every chapter folder" do
      counts = SystemDesignQuiz::QUESTIONS.map(&:chapter).tally
      expect(counts.keys.sort).to eq(chapters)
      expect(counts.values).to all(eq(4))
    end

    it "has well-formed options, answer indices, and explanations" do
      SystemDesignQuiz::QUESTIONS.each do |q|
        expect(q.options.length).to eq(4)
        expect(q.options.uniq.length).to eq(4)
        expect(0...4).to cover(q.answer)
        expect(q.prompt.strip).not_to be_empty
        expect(q.explanation.strip).not_to be_empty
      end
    end

    it "has no duplicate prompts" do
      prompts = SystemDesignQuiz::QUESTIONS.map(&:prompt)
      expect(prompts.uniq.length).to eq(prompts.length)
    end
  end

  describe ".run" do
    def play(selection, right:)
      pending = []
      say = lambda do |text|
        if text.start_with?("\n[")
          prompt = text.split("] ", 2)[1]
          question = SystemDesignQuiz::QUESTIONS.find { |q| q.prompt == prompt }
          answer = right ? question.answer : (question.answer + 1) % 4
          pending << SystemDesignQuiz::LETTERS[answer]
        end
      end

      described_class.run(
        selection,
        Random.new(1),
        ask_input: ->(_) { pending.shift },
        say: say
      )
    end

    it "scores full marks when all answers are right" do
      expect(play("03", right: true)).to eq([4, 4])
    end

    it "scores zero when all answers are wrong" do
      expect(play("all", right: false)).to eq([0, SystemDesignQuiz::QUESTIONS.length])
    end

    it "asks 10 questions in random mode" do
      expect(play("random", right: true)).to eq([10, 10])
    end

    it "raises ArgumentError for an unknown chapter" do
      expect { described_class.run("99", Random.new(1)) }.to raise_error(ArgumentError)
    end
  end

  describe ".main" do
    it "prints usage and returns 0 for -h and --help" do
      ["-h", "--help"].each do |flag|
        buf = StringIO.new
        original_stdout = $stdout
        $stdout = buf
        code = described_class.main([flag])
        expect(code).to eq(0)
        expect(buf.string).to include("ruby quiz.rb")
      ensure
        $stdout = original_stdout
      end
    end

    it "mentions --help for an unknown argument" do
      buf = StringIO.new
      original_stdout = $stdout
      $stdout = buf
      code = described_class.main(["--unknown"])
      expect(code).to eq(1)
      expect(buf.string).to include("--help")
    ensure
      $stdout = original_stdout
    end
  end
end
