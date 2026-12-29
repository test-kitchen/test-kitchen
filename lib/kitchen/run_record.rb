# frozen_string_literal: true

require "fileutils" unless defined?(FileUtils)
require "json" unless defined?(JSON)
require "tempfile" unless defined?(Tempfile)
require "time" unless Time.respond_to?(:iso8601)

require_relative "redaction"

module Kitchen
  # Identifies one invocation and optionally retains its structured events.
  class RunRecord
    DIRECTORY = "runs"
    ID_PATTERN = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/
    EVENTS = "events.ndjson"
    MANIFEST = "run.json"

    def self.archive_paths(log_root, run_id = nil)
      return [] if run_id && !ID_PATTERN.match?(run_id)

      paths = Dir.glob(File.join(log_root, DIRECTORY, "*", EVENTS)).sort
      paths.select do |path|
        directory = File.dirname(path)
        name = File.basename(directory)
        ID_PATTERN.match?(name) && (!run_id || name == run_id) && !File.symlink?(directory) && !File.symlink?(path)
      end
    end

    def self.metadata(path)
      data = JSON.parse(File.read(path, encoding: Encoding::UTF_8))
      data if data.is_a?(Hash)
    rescue JSON::ParserError, Errno::ENOENT
      nil
    end

    def initialize(command:, selector:, id_file:, retained_at:)
      @metadata = {
        "run_id" => Kitchen.run_id,
        "started_at" => Time.now.utc.iso8601(6),
        "command" => command.to_s,
        "selector" => selector.empty? ? "all" : selector.join("|"),
      }
      write_json(id_file, diagnostic_metadata) if id_file
      retain_at(retained_at) if retained_at
    rescue SystemCallError => e
      raise Kitchen::UserError, "Could not initialise the Kitchen run record: #{e.message}"
    end

    def retaining?
      !@events.nil?
    end

    def record(payload)
      @mutex.synchronize do
        @events.write(payload, "\n") unless @events.closed? || @archive_error
      end
    rescue SystemCallError, IOError => e
      @archive_error ||= e
    end

    def finish(result, exception: nil)
      return unless retaining?

      @mutex.synchronize { @events.close }
      raise @archive_error if @archive_error

      File.open(File.join(@archive_root, ".lock"), File::WRONLY | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        summary = diagnostic_metadata.merge("result" => result)
        summary["error"] = Redaction.current.text(exception.message).lines.first.to_s.strip if exception.is_a?(Kitchen::Error)
        write_json(File.join(@directory, MANIFEST), summary)
        prune
      end
    rescue SystemCallError, IOError => e
      warn Redaction.current.text("Could not retain the Kitchen run: #{e.message}")
    end

    private

    def diagnostic_metadata
      @metadata.merge("selector" => Redaction.current.text(@metadata.fetch("selector")))
    end

    def write_json(path, data)
      absolute_path = File.expand_path(path)
      Tempfile.create("kitchen-run-", File.dirname(absolute_path)) do |file|
        file.write(JSON.pretty_generate(data), "\n")
        file.close
        File.rename(file.path, absolute_path)
      end
    end

    def retain_at(log_root)
      @archive_root = File.join(log_root, DIRECTORY)
      FileUtils.mkdir_p(@archive_root, mode: 0o700)
      run_id = @metadata.fetch("run_id")
      raise Kitchen::UserError, "Cannot retain a Kitchen run without a UUID" unless ID_PATTERN.match?(run_id)

      @directory = File.join(@archive_root, run_id)
      Dir.mkdir(@directory, 0o700)
      @events = File.open(File.join(@directory, EVENTS), File::WRONLY | File::CREAT | File::EXCL, 0o600)
      @events.sync = true
      @mutex = Mutex.new
    end

    def prune
      completed = self.class.archive_paths(File.dirname(@archive_root)).filter_map do |path|
        directory = File.dirname(path)
        data = self.class.metadata(File.join(directory, MANIFEST))
        next unless data && data["run_id"] == File.basename(directory) && data["started_at"].is_a?(String)
        next unless %w{passed failed}.include?(data["result"])

        [directory, data]
      end.sort_by { |_, data| [data.fetch("started_at"), data.fetch("run_id")] }

      keep = [completed.last, completed.reverse.find { |_, data| data["result"] == "failed" }].compact
      (completed - keep).each { |directory, _| FileUtils.remove_entry(directory) }
    end
  end
end
