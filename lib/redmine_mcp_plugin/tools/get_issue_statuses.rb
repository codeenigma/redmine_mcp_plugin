# frozen_string_literal: true

module RedmineMcpPlugin
  module Tools
    # Read-only discovery for the status write tool. It stays available in
    # read-only mode so a caller can inspect transitions before writes are
    # enabled; update_issue_status remains gated separately.
    class GetIssueStatuses < Base
      tool_name 'get_issue_statuses'
      title 'Get issue statuses'
      description 'List the current status and the statuses this issue can move to for the ' \
                  'authenticated user. Use update_issue_status to change it.'
      permission :view_issues
      input_schema(
        'type' => 'object',
        'properties' => {
          'issue_id' => { 'type' => 'integer', 'description' => 'Issue id.' }
        },
        'required' => %w[issue_id],
        'additionalProperties' => false
      )

      private

      def perform(arguments)
        issue = Issue.visible(user).find_by(id: arguments['issue_id'].to_i)
        raise ToolError, "No visible issue with id #{arguments['issue_id'].inspect}" if issue.nil?

        authorize!(:view_issues, issue.project)

        available = IssueStatusTransitions.available_for(issue, user)
        can_change = user.allowed_to?(:edit_issues, issue.project) &&
                     issue.attributes_editable?(user) &&
                     available.any? { |status| status.id != issue.status_id }

        {
          issue_id: issue.id,
          subject: issue.subject,
          current_status: IssueStatusTransitions.status_ref(issue.status),
          available_statuses: available.map { |status| IssueStatusTransitions.status_ref(status) },
          can_change_status: can_change
        }
      end
    end
  end
end
