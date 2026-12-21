# frozen_string_literal: true
# SPDX-License-Identifier: Apache-2.0

module Kitchen
  # Human-readable rendering for the CLI and TUI.
  module ReleaseReport
    SEVERITIES = %w{critical high medium low informational}.freeze

    def self.lines(report, empty_message: "No findings reported.")
      artifact = report.fetch(:artifact)
      scan = report.fetch(:scan)
      [
        [artifact[:type], artifact.fetch(:id), artifact[:location], artifact[:status]].compact.join(" · "),
        "Sharing: #{sharing(artifact)}",
        "Scan: #{scan_summary(scan)}",
        *finding_summary(scan, report.fetch(:findings), empty_message),
      ]
    end

    def self.sharing(artifact)
      visibility = artifact[:visibility] || "unknown"
      return "#{visibility}; launch permissions unavailable (#{artifact[:sharing_error]})" if artifact[:sharing_error]
      return "#{visibility} (owner only)" if artifact[:sharing_targets] == []
      return "#{visibility}, shared with #{artifact[:sharing_targets].join(", ")}" if artifact[:sharing_targets]

      visibility
    end

    def self.scan_summary(scan)
      case scan.fetch(:status)
      when "completed"
        summary = ["completed", scan[:completed_at] || scan[:findings_at]].compact.join(" ")
        summary += " (on-demand history unavailable)" if scan[:history_error]
        summary
      when "in_progress" then "in progress"
      when "failed" then "failed (#{scan[:reason] || "reason unavailable"})"
      when "not_scanned" then "no completed or on-demand scan recorded"
      else scan[:history_error] ? "status unavailable (#{scan[:history_error]})" : "status unavailable"
      end
    end

    def self.finding_summary(scan, findings, empty_message)
      case scan[:findings_status]
      when "pending" then return ["Findings are still pending."]
      when "unavailable" then return ["Findings unavailable (#{scan[:findings_error]})."]
      end
      return [] if findings.nil?
      return [empty_message] if findings.empty?

      groups = findings.group_by { |finding| finding[:package_group] || "Package unspecified" }
      sorted = groups.sort_by { |name, entries| [entries.map { |finding| severity_rank(finding) }.min, name] }
      finding_label = findings.size == 1 ? "finding" : "findings"
      group_label = groups.size == 1 ? "group" : "groups"
      ["#{findings.size} #{finding_label} across #{groups.size} package #{group_label}",
       *sorted.flat_map { |name, entries| package_lines(name, entries) }]
    end

    def self.package_lines(name, entries)
      lines = ["", name]
      entries.group_by { |finding| remediation(finding) }.sort_by { |message, _| message }.reverse_each do |message, findings|
        lines << "  #{message}"
        findings.sort_by { |finding| [severity_rank(finding), finding[:id].to_s] }.each do |finding|
          label = "#{finding.fetch(:severity).upcase} #{finding[:id] || finding[:title]}"
          label += " (#{finding[:score]})" unless finding[:score].nil?
          lines << "    #{[label, finding[:advisory_url]].compact.join(" · ")}"
        end
      end
      lines
    end

    def self.remediation(finding)
      case finding[:fix_available]
      when true
        packages = finding.fetch(:affected_packages, []).join(", ")
        packages = "the affected packages" if packages.empty?
        packages += " (partial list)" if finding[:package_list_truncated]
        return "Upgrade #{packages} to #{finding[:fixed_version]}." if finding[:fixed_version]

        "Upgrade #{packages}. Check the linked advisories for fixed versions."
      when false then "Review mitigations. The scanner reports no available fix."
      else "Review the linked advisories for remediation options."
      end
    end

    def self.severity_rank(finding)
      SEVERITIES.index(finding[:severity]) || SEVERITIES.length
    end
  end
end
