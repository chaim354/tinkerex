# CLAUDE.md §15's rule as code: the three backend legs of bin/ci (`test` = share, `test-s3`,
# `test-chunk-remote`) must report identical run counts. config/ci.rb tees each leg's output to
# tmp/ci/<gate>.log and, once every selected gate has run, asks `verdict` about the legs that ran.
#
# Plain Ruby on purpose: bin/ci loads it with `require_relative` and no Rails, while the test process
# autoloads it as Ci::LegRuns, the name Zeitwerk derives from the path and CI's eager load checks. A
# top-level `LegRuns` would be a Zeitwerk::NameError.
#
# Runs only. Assertions and skips differ between legs by structure (capability-gated tests), and
# assertions flap between runs of the same leg; the run count depends on the code revision alone.
#
# A missing summary is a disagreement, never a zero: read as 0, two crashed legs would agree.
# config/ci.rb removes the previous run's logs first for the same reason, so a stale log cannot
# pass for this run's.
module Ci
  module LegRuns
    # Minitest's summary line, anchored at a line start. A log can hold two (the chunk_remote gate
    # runs the journey file, then the full suite), and the last is the one compared, so `parse`
    # never takes the first match.
    SUMMARY = /^(\d+) runs, \d+ assertions, \d+ failures, \d+ errors, \d+ skips\b/

    class Missing < StandardError; end

    Verdict = Struct.new(:agree, :table) do
      alias_method :agree?, :agree
    end

    # The run count on the last summary line of `text`; raises Missing when there is none. Scans
    # bytes, not characters: the log holds UTF-8, and under a US-ASCII locale String#scan would
    # raise `invalid byte sequence` instead of answering. The unit test runs a child under LC_ALL=C.
    def self.parse(text)
      runs = text.b.scan(SUMMARY).flatten
      raise Missing, "no `N runs, M assertions, …` summary line" if runs.empty?

      Integer(runs.last)
    end

    # `parse` over a leg's log, naming the path in either failure: never written, or no summary.
    def self.read(path)
      raise Missing, "#{path} does not exist (the leg died before its output was captured)" unless File.file?(path)

      begin
        parse(File.binread(path))
      rescue Missing => e
        raise Missing, "#{path}: #{e.message}"
      end
    end

    # The verdict on the legs that ran. `logs` is { gate => log path }. Agreement needs every leg to
    # have a summary and every count to be equal; the table has one line per leg either way, so a
    # failure prints the numbers.
    def self.verdict(logs)
      counts = logs.to_h do |gate, path|
        count = begin
          read(path)
        rescue Missing => e
          e
        end
        [ gate, count ]
      end
      width = counts.keys.map(&:length).max.to_i
      table = counts.map do |gate, count|
        detail = count.is_a?(Missing) ? "no summary — #{count.message}" : "#{count} runs"
        "#{gate.ljust(width)}  #{detail}"
      end.join("\n")
      numbers = counts.values.reject { |count| count.is_a?(Missing) }

      Verdict.new(numbers.size == counts.size && numbers.uniq.size == 1, table)
    end
  end
end
