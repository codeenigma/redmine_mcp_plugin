# frozen_string_literal: true

module RedmineMcpPlugin
  # Shared status-transition rules for the issue status tools. Availability is
  # delegated to Issue#new_statuses_allowed_to so it follows the host's tracker,
  # role, author/assignee, and closable/reopenable rules instead of duplicating
  # workflow queries.
  module IssueStatusTransitions
    class << self
      def available_for(issue, user)
        issue.new_statuses_allowed_to(user)
      end

      def status_ref(status)
        return nil if status.nil?

        { id: status.id, name: status.name, is_closed: status.is_closed? }
      end

      # Matches a status id or a case-insensitive name.
      def find(value, statuses)
        raw = value.to_s.strip
        if raw.match?(/\A\d+\z/)
          statuses.find { |candidate| candidate.id == raw.to_i }
        else
          statuses.find { |candidate| candidate.name.casecmp?(raw) }
        end
      end

      # Resolves a status from the available list. The error names only
      # statuses this caller may choose, so it cannot confirm one that the
      # workflow hides.
      def resolve(value, statuses)
        status = find(value, statuses)
        return status if status

        names = statuses.map(&:name).join(', ')
        raise ToolError, "Status #{value.inspect} is not available for this issue. " \
                         "Available statuses: #{names}"
      end
    end
  end
end
