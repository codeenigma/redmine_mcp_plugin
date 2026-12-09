# frozen_string_literal: true

module RedmineMcpPlugin
  module Tools
    # Changes only the status field. Availability and assignment come from
    # Issue#new_statuses_allowed_to, and safe_attributes= still applies the
    # user's per-field role and workflow rules before save.
    class UpdateIssueStatus < Base
      tool_name 'update_issue_status'
      title 'Update issue status'
      description 'Change an issue to one of its available statuses. Use get_issue_statuses to ' \
                  'see the current status and the statuses this user may choose.'
      permission :edit_issues
      write true
      destructive false
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: true)
      input_schema(
        'type' => 'object',
        'properties' => {
          'issue_id' => { 'type' => 'integer', 'description' => 'Issue id.' },
          'status' => { 'type' => %w[string integer],
                        'description' => 'Status name or id from get_issue_statuses.' }
        },
        'required' => %w[issue_id status],
        'additionalProperties' => false
      )

      private

      def perform(arguments)
        issue = Issue.visible(user).find_by(id: arguments['issue_id'].to_i)
        # Issue.visible applies role visibility only. Issue#visible? also applies
        # the token's view_issues scope. A write-tier challenge must not carry a
        # read scope, so view_issues cannot join required_permissions and is
        # enforced here instead.
        raise ToolError, "No visible issue with id #{arguments['issue_id'].inspect}" unless issue&.visible?(user)

        authorize!(:edit_issues, issue.project)
        raise ToolError, "Issue ##{issue.id} is not editable" unless issue.attributes_editable?(user)

        previous = issue.status
        available = IssueStatusTransitions.available_for(issue, user)
        if IssueStatusTransitions.find(arguments['status'], [previous])
          return status_payload(issue, previous, available, changed: false, journal_id: nil)
        end

        target = IssueStatusTransitions.resolve(arguments['status'], available)
        issue.init_journal(user)
        issue.safe_attributes = { 'status_id' => target.id }
        unless issue.status_id == target.id
          raise ToolError, "Status #{target.name.inspect} is not available for issue ##{issue.id}"
        end
        raise ToolError, "Could not update issue: #{issue.errors.full_messages.join('; ')}" unless issue.save

        journal_id = issue.current_journal&.id
        issue.reload
        status_payload(issue, previous, IssueStatusTransitions.available_for(issue, user),
                       changed: true, journal_id: journal_id)
      end

      def status_payload(issue, previous, available, changed:, journal_id:)
        {
          issue_id: issue.id,
          subject: issue.subject,
          previous_status: IssueStatusTransitions.status_ref(previous),
          current_status: IssueStatusTransitions.status_ref(issue.status),
          available_statuses: available.map { |status| IssueStatusTransitions.status_ref(status) },
          changed: changed,
          journal_id: journal_id,
          updated_on: iso(issue.updated_on),
          closed_on: iso(issue.closed_on)
        }
      end
    end
  end
end
