# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "active_support/parameter_filter"
require "philiprehberger/log_filter"

module Kitchen
  # Shared policy for diagnostics produced during a Kitchen run.
  class Redaction
    MASK = "******".freeze
    OMITTED = "[diagnostic content omitted]".freeze

    SENSITIVE_KEY = /\A(?:password|passwd|db_password|database_password|ssh_http_proxy_password|sudo_password|api[ _-]?(?:key|token)|access_token|refresh_token|auth_token|bearer_token|github_token|client_secret|secret_access_key|aws_secret_access_key|private_key|token|authorization)\z/i

    # Punctuation is allowed inside tokens. For unquoted values, whitespace
    # ends the value. Quoted forms can include whitespace and escaped quotes.
    VALUE = /"\K(?:\\[^\r\n]|[^"\\\r\n])*(?=")|'\K(?:\\[^\r\n]|[^'\\\r\n])*(?=')|[^ \t\r\n]+(?<!["'])/
    ASSIGNMENT = /(?<![\w-])(?:[\w-]*[_-])?(?:password|passwd|api[ _-]?(?:key|token)|access_token|refresh_token|auth_token|bearer_token|github_token|client_secret|secret_access_key|private_key|token)["']?[ \t]*(?:=>|=|:)[ \t]*\K(?:#{VALUE})/i
    BEARER = /\bbearer[ \t]+\K(?:#{VALUE})/i
    URL_PASSWORD = %r{\b[a-z][a-z\d+.-]*://[^:/@\s]*:\K[^/@\s]+(?=@)}i
    PRIVATE_KEY = /-----BEGIN (?<key_type>(?:[A-Z0-9]+ )*PRIVATE KEY)-----\r?\n(?:(?!-----BEGIN )[^\r\n]*\r?\n)*?-----END \k<key_type>-----/
    REGEXP_OPTIONS = Regexp.respond_to?(:timeout) ? { timeout: 0.05 }.freeze : {}.freeze
    TEXT_PATTERNS = [PRIVATE_KEY, URL_PASSWORD, BEARER, ASSIGNMENT].map do |pattern|
      Regexp.new(pattern.source, pattern.options, **REGEXP_OPTIONS)
    end.freeze

    BASE_FILTER = ActiveSupport::ParameterFilter.new([SENSITIVE_KEY], mask: MASK)

    class << self
      def current
        @current
      end

      def reset
        @current = new
      end
    end

    def initialize
      @text_rules = TEXT_PATTERNS.to_h { |pattern| [pattern, replacement_filter(pattern)] }
      @literal_rules = nil
      @binary_rules = nil
      @registry_failed = false
      @literal_values = {}
      @mutex = Mutex.new
    end

    # Register already-known strings, including values learned mid-run.
    def register(*values)
      @mutex.synchronize do
        entries = values.grep(String).reject(&:empty?).map { |value| value.encode(Encoding::UTF_8) }
        entries = entries.reject { |value| @literal_values.key?(value) }
        return if entries.empty?

        entries.each { |value| @literal_values[value] = true }
        sorted = @literal_values.keys.sort_by { |value| -value.length }
        @literal_rules = literal_rules(sorted)
        @binary_rules = literal_rules(sorted.map(&:b))
      rescue ::StandardError
        @registry_failed = true
      end
      nil
    end

    def text(value, allow_binary: false)
      message = value.to_s
      binary = allow_binary && message.encoding == Encoding::BINARY
      message = message.encode(Encoding::UTF_8) unless binary
      return OMITTED unless message.valid_encoding?

      failed, rules = @mutex.synchronize { [@registry_failed, binary ? @binary_rules : @literal_rules] }
      return OMITTED if failed

      pattern, filter = rules
      literals = pattern ? match_ranges(message, pattern, 1) : []
      formatted = @text_rules.keys.select { |rule| rule.match?(message) }

      return message if formatted.empty? && literals.empty?
      return @text_rules.fetch(formatted.first).apply(message) || OMITTED if formatted.one? && literals.empty?

      if formatted.empty? && literals.each_cons(2).none? { |left, right| left.last > right.first }
        return filter.apply(message) || OMITTED
      end

      redact_ranges(message, literals + formatted.flat_map { |rule| match_ranges(message, rule, 0) })
    rescue ::StandardError
      OMITTED
    end

    # Produce an independently filtered copy of a diagnostic hash. Relative
    # paths supplied by plugins are exact and arrays don't add path segments.
    def structure(hash, paths: [], stringify_keys: false)
      filtered = if paths.empty?
                   BASE_FILTER.filter(hash)
                 else
                   rules = paths.map { |path| /\Aconfig\.#{Regexp.escape(path)}\z/ }
                   filter = ActiveSupport::ParameterFilter.new([SENSITIVE_KEY, *rules], mask: MASK)
                   filter.filter("config" => hash).fetch("config")
                 end
      filter_values(filtered, stringify_keys:)
    rescue ::StandardError, SystemStackError
      hash.to_h { |key, _| [stringify_keys ? key.to_s : key, OMITTED] }
    end

    private

    def replacement_filter(pattern)
      Philiprehberger::LogFilter::Filter.new.replace(pattern, MASK)
    end

    def literal_rules(values)
      alternatives = Regexp.union(values)
      overlapping = Regexp.new("(?=(#{alternatives}))", **REGEXP_OPTIONS)
      literal_pattern = Regexp.new(alternatives.source, **REGEXP_OPTIONS)
      [overlapping, replacement_filter(literal_pattern)]
    end

    def match_ranges(message, pattern, group)
      ranges = []
      message.scan(pattern) do
        ranges << Regexp.last_match.offset(group)
      end
      ranges
    end

    # Discover spans against the original text. Masking a short value first can
    # break a password label or hide part of a longer, overlapping secret.
    def redact_ranges(message, ranges)
      merged = []
      ranges.sort.each do |start, finish|
        previous = merged.last
        if previous && start < previous.last
          previous[1] = [previous.last, finish].max
        else
          merged << [start, finish]
        end
      end

      offset = 0
      result = +""
      merged.each do |start, finish|
        result << message[offset...start] << MASK
        offset = finish
      end
      result << message[offset..]
    end

    def filter_values(value, stringify_keys:)
      case value
      when Hash
        value.to_h do |key, entry|
          [stringify_keys ? key.to_s : key, filter_values(entry, stringify_keys:)]
        end
      when Array then value.map { |entry| filter_values(entry, stringify_keys:) }
      when String then value == MASK || value == OMITTED ? value : text(value)
      when Symbol then (filtered = text(value.to_s)) == value.to_s ? value : filtered
      when Numeric, NilClass, TrueClass, FalseClass then value
      else text(value.inspect)
      end
    end

    reset
  end

  # Register a discovered credential before sending it to anything that might
  # echo it. Registration applies to subsequent diagnostics in this run.
  def self.register_secret(value)
    Redaction.current.register(value)
  end
end
