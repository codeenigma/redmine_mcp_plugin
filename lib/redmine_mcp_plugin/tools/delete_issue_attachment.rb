# frozen_string_literal: true

module RedmineMcpPlugin
  module Tools
    # Deletes one attachment from an issue and records the removal in the
    # issue's journal. The attachment must belong to the named issue, so an id
    # from another record cannot be deleted through this tool.
    class DeleteIssueAttachment < Base
      tool_name 'delete_issue_attachment'
      title 'Delete issue attachment'
      description 'Delete an attachment from an existing issue. The attachment is removed from ' \
                  'storage and the deletion is recorded in the issue history.'
      permission :edit_issues
      write true
      destructive true
      input_schema(
        'type' => 'object',
        'properties' => {
          'issue_id' => { 'type' => 'integer', 'description' => 'Issue id.' },
          'attachment_id' => { 'type' => 'integer', 'description' => 'Attachment id on that issue.' }
        },
        'required' => %w[issue_id attachment_id],
        'additionalProperties' => false
      )

      private

      def perform(arguments)
        issue = visible_issue!(arguments['issue_id'])
        authorize!(:edit_issues, issue.project)

        attachment = issue.attachments.find_by(id: arguments['attachment_id'].to_i)
        if attachment.nil?
          raise ToolError, "No attachment with id #{arguments['attachment_id'].inspect} on issue #{issue.id}"
        end
        raise ToolError, 'You do not have permission to do that' unless attachment.deletable?(user)

        # Capture the metadata while the association and author are still
        # available; the response describes what was deleted.
        deleted = attachment_ref(issue, attachment)

        Issue.transaction do
          issue.init_journal(user)
          issue.attachments.delete(attachment)
          {
            issue_id: issue.id,
            deleted: true,
            attachment: deleted,
            journal_id: issue.current_journal&.id
          }
        end
      end
    end
  end
end
