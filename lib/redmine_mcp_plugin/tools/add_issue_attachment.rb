# frozen_string_literal: true

require 'base64'
require 'tempfile'

module RedmineMcpPlugin
  module Tools
    # Adds one file to an existing issue. The file bytes travel as base64 in the
    # tool arguments because MCP tool input is JSON; the response carries only
    # metadata and a resource_link, never the bytes back. Core's attachable
    # workflow creates the Attachment, attaches it to the issue, and records the
    # addition in the issue's journal.
    class AddIssueAttachment < Base
      tool_name 'add_issue_attachment'
      title 'Add issue attachment'
      description 'Attach a file to an existing issue. Pass the file bytes as base64 in ' \
                  'content_base64; content_type is optional and inferred from the filename when omitted.'
      permission :edit_issues
      write true
      destructive false
      input_schema(
        'type' => 'object',
        'properties' => {
          'issue_id' => { 'type' => 'integer', 'description' => 'Issue id.' },
          'filename' => { 'type' => 'string', 'description' => 'Name of the file to attach.' },
          'content_base64' => {
            'type' => 'string',
            'description' => 'Base64-encoded file bytes. Whitespace is ignored. The decoded size must ' \
                             'not exceed Redmine\'s maximum attachment size.'
          },
          'content_type' => {
            'type' => 'string',
            'description' => 'MIME type. Inferred from the filename when omitted.'
          },
          'description' => {
            'type' => 'string',
            'description' => 'Optional description stored with the attachment (maximum 255 characters).'
          }
        },
        'required' => %w[issue_id filename content_base64],
        'additionalProperties' => false
      )

      private

      def perform(arguments)
        issue = visible_issue!(arguments['issue_id'])
        authorize!(:edit_issues, issue.project)
        unless issue.attachments_addable?(user)
          raise ToolError, 'You do not have permission to do that'
        end

        filename = arguments['filename'].to_s
        raise ToolError, 'filename must not be empty' if filename.strip.empty?

        bytes = decode_content(arguments['content_base64'])
        description = arguments['description'].to_s

        with_uploaded_file(filename, arguments['content_type'].to_s, bytes) do |upload|
          Issue.transaction do
            issue.init_journal(user)
            result = issue.save_attachments([{ 'file' => upload, 'description' => description }], user)

            if result[:unsaved].any?
              raise ToolError, "Could not add attachment: #{attachment_errors(result[:unsaved])}"
            end

            saved = result[:files].first
            raise ToolError, 'Could not add attachment' if saved.nil?

            unless issue.save
              raise ToolError, "Could not add attachment: #{issue_error_text(issue)}"
            end

            {
              issue_id: issue.id,
              attachment: attachment_ref(issue, saved),
              journal_id: issue.current_journal&.id
            }
          end
        end
      end

      # A resource_link block lets a client with a resource-selection UI fetch
      # the new file through resources/read without the model restating the URI.
      def content_blocks(payload)
        attachment = payload[:attachment]
        attachment ? [attachment_link_block(attachment)] : []
      end

      # Decodes standard base64 and rejects oversized input before allocating
      # the decoded string. The Attachment model still validates the exact size,
      # extension, and length rules; this is the early guard for request memory.
      def decode_content(encoded)
        normalized = encoded.to_s.gsub(/\s+/, '')
        max_bytes = Setting.attachment_max_size.to_i.kilobytes
        # Base64 uses four characters for every three raw bytes, rounded up.
        if normalized.bytesize > 4 * ((max_bytes + 2) / 3)
          raise ToolError, "Attachment is larger than the maximum allowed size of #{max_bytes} bytes"
        end

        Base64.strict_decode64(normalized)
      rescue ArgumentError
        raise ToolError, 'content_base64 must be valid base64'
      end

      # Builds an uploaded-file object with the same interface core's attachment
      # handling expects from an HTTP multipart upload. The Attachment copies the
      # bytes to its final location during save, so the temp file can be removed
      # as soon as the transaction finishes.
      def with_uploaded_file(filename, content_type, bytes)
        tempfile = Tempfile.new('redmine_mcp_attachment')
        tempfile.binmode
        tempfile.write(bytes)
        tempfile.rewind
        upload = ActionDispatch::Http::UploadedFile.new(
          tempfile: tempfile,
          filename: filename,
          type: content_type.presence
        )
        yield upload
      ensure
        tempfile&.close!
      end

      def attachment_errors(attachments)
        messages = attachments.flat_map { |attachment| attachment.errors.full_messages }
        messages.presence&.join('; ') || 'invalid attachment'
      end

      def issue_error_text(issue)
        issue.errors.full_messages.presence&.join('; ') || 'unknown error'
      end
    end
  end
end
