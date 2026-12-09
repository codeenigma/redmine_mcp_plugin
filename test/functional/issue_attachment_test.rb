# frozen_string_literal: true

require 'base64'
require File.expand_path('../test_helper', __dir__)

# Covers the attachment write surface through a mounted MCP::Server: creating
# and deleting files on an existing issue, journaling, size/extension refusals,
# and the permission and visibility gates. Reads remain owned by get_issue and
# resources/read; these tests only exercise the write tools.
class RedmineMcpPluginIssueAttachmentTest < ActiveSupport::TestCase
  fixtures :projects, :users, :email_addresses, :roles, :members, :member_roles,
           :issues, :issue_statuses, :trackers, :enumerations, :enabled_modules,
           :attachments, :journals, :journal_details

  def setup
    set_tmp_attachments_directory
    Setting.plugin_redmine_mcp_plugin = RedmineMcpPlugin::Settings::DEFAULTS.merge('read_only' => '0')
    Setting.clear_cache
    User.current = nil
  end

  def teardown
    Setting.clear_cache
    User.current = nil
  end

  # --- add ------------------------------------------------------------------

  def test_add_attachment_creates_file_and_journal
    issue = Issue.find(1)
    user = User.find(2)
    body = "MCP attachment content\n"

    result = with_notifications_off do
      call_as(user, 'add_issue_attachment',
              'issue_id' => issue.id,
              'filename' => 'mcp-note.txt',
              'content_base64' => Base64.strict_encode64(body),
              'content_type' => 'text/plain',
              'description' => 'From MCP')[:result]
    end

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    payload = result[:structuredContent]
    assert_equal issue.id, payload[:issue_id]

    metadata = payload[:attachment]
    assert_equal 'mcp-note.txt', metadata[:filename]
    assert_equal body.bytesize, metadata[:filesize]
    assert_equal 'text/plain', metadata[:content_type]
    assert_equal 'From MCP', metadata[:description]
    assert_equal user.id, metadata[:author][:id]
    assert_equal "redmine://issues/#{issue.id}/attachments/#{metadata[:id]}", metadata[:resource_uri]
    assert metadata[:human_download_url].to_s.start_with?('http')

    attachment = Attachment.find(metadata[:id])
    assert_equal issue, attachment.container
    assert_equal 'text/plain', attachment.content_type
    assert_equal body, File.binread(attachment.diskfile)

    journal = Journal.find(payload[:journal_id])
    assert_equal issue, journal.journalized
    assert_equal user.id, journal.user_id
    detail = journal.details.find { |d| d.property == 'attachment' }
    assert detail, 'the issue journal records the attachment addition'
    assert_equal attachment.id.to_s, detail.prop_key.to_s
    assert_equal 'mcp-note.txt', detail.value
    assert_nil detail.old_value

    link = result[:content].find { |block| block[:type] == 'resource_link' }
    assert link, 'the create response emits a resource_link for the new file'
    assert_equal metadata[:resource_uri], link[:uri]
    assert_equal 'text/plain', link[:mimeType]

    read = RedmineMcpPlugin::Resources.read({ 'uri' => metadata[:resource_uri] }, user: user)
    assert_equal body, read[:contents].first[:text]
  end

  def test_add_attachment_infers_content_type_and_accepts_wrapped_base64
    issue = Issue.find(1)
    body = 'line one' * 8
    encoded = Base64.strict_encode64(body).scan(/.{1,8}/).join("\n")

    result = with_notifications_off do
      call_as(User.find(2), 'add_issue_attachment',
              'issue_id' => issue.id,
              'filename' => 'notes.txt',
              'content_base64' => encoded)[:result]
    end

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    attachment = Attachment.find(result[:structuredContent][:attachment][:id])
    assert_equal 'text/plain', attachment.content_type
    assert_equal body, File.binread(attachment.diskfile)
  end

  def test_add_attachment_rejects_invalid_base64
    assert_no_difference 'Attachment.count' do
      result = call_as(User.find(2), 'add_issue_attachment',
                       'issue_id' => 1,
                       'filename' => 'bad.txt',
                       'content_base64' => 'not-base64!!!')[:result]

      assert result[:isError]
      assert_match(/valid base64/i, result[:content].first[:text])
    end
  end

  def test_add_attachment_rejects_a_file_over_the_configured_size
    assert_no_difference 'Attachment.count' do
      with_settings(attachment_max_size: 1) do
        result = call_as(User.find(2), 'add_issue_attachment',
                         'issue_id' => 1,
                         'filename' => 'too-big.txt',
                         'content_base64' => Base64.strict_encode64('x' * 1_100))[:result]

        assert result[:isError]
        assert_match(/maximum allowed size/i, result[:content].first[:text])
      end
    end
  end

  def test_add_attachment_rejects_a_denied_extension
    assert_no_difference 'Attachment.count' do
      with_settings(attachment_extensions_denied: 'exe') do
        result = call_as(User.find(2), 'add_issue_attachment',
                         'issue_id' => 1,
                         'filename' => 'untrusted.exe',
                         'content_base64' => Base64.strict_encode64('MZ'))[:result]

        assert result[:isError]
        assert_match(/extension/i, result[:content].first[:text])
      end
    end
  end

  def test_add_attachment_refuses_an_invisible_issue
    result = call_as(User.find(3), 'add_issue_attachment',
                     'issue_id' => Issue.find(4).id,
                     'filename' => 'hidden.txt',
                     'content_base64' => Base64.strict_encode64('hidden'))[:result]

    assert result[:isError]
    assert_match(/No visible issue/, result[:content].first[:text])
  end

  # --- delete ---------------------------------------------------------------

  def test_delete_attachment_removes_the_record_and_records_the_removal
    issue = Issue.find(3)
    attachment = Attachment.find(6)
    user = User.find(2)

    result = with_notifications_off do
      call_as(user, 'delete_issue_attachment',
              'issue_id' => issue.id, 'attachment_id' => attachment.id)[:result]
    end

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    payload = result[:structuredContent]
    assert payload[:deleted]
    assert_equal issue.id, payload[:issue_id]
    assert_equal attachment.id, payload[:attachment][:id]
    assert_nil Attachment.find_by(id: attachment.id)

    journal = Journal.find(payload[:journal_id])
    assert_equal issue, journal.journalized
    assert_equal user.id, journal.user_id
    detail = journal.details.find { |d| d.property == 'attachment' }
    assert detail, 'the issue journal records the attachment removal'
    assert_equal attachment.id.to_s, detail.prop_key.to_s
    assert_equal attachment.filename, detail.old_value
    assert_nil detail.value
  end

  def test_delete_attachment_refuses_an_attachment_on_another_issue
    result = call_as(User.find(2), 'delete_issue_attachment',
                     'issue_id' => 1, 'attachment_id' => 6)[:result]

    assert result[:isError]
    assert_match(/No attachment/, result[:content].first[:text])
    assert Attachment.exists?(6)
  end

  def test_delete_attachment_refuses_an_invisible_issue
    result = call_as(User.find(3), 'delete_issue_attachment',
                     'issue_id' => Issue.find(4).id, 'attachment_id' => 7)[:result]

    assert result[:isError]
    assert_match(/No visible issue/, result[:content].first[:text])
  end

  # --- permission and discovery ---------------------------------------------

  def test_attachment_tools_are_hidden_without_edit_issues
    Role.find(2).remove_permission!(:edit_issues)
    Role.non_member.remove_permission!(:edit_issues)

    names = tools_list(build_server(User.find(3))).pluck(:name)
    assert_not_includes names, 'add_issue_attachment'
    assert_not_includes names, 'delete_issue_attachment'
  end

  private

  def with_notifications_off(&)
    with_settings(notified_events: [], &)
  end

  def build_server(user)
    RedmineMcpPlugin::McpServer.build(
      tools: RedmineMcpPlugin::Registry.all.select { |tool| tool.available_to?(user, oauth_scopes: nil) },
      server_context: { user: user, auth: { mode: :api_key } }
    )
  end

  def call_as(user, name, arguments = {})
    User.current = user
    build_server(user).handle(
      { jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: name, arguments: arguments } }
    )
  end

  def tools_list(server)
    server.handle({ jsonrpc: '2.0', id: 1, method: 'tools/list', params: {} })[:result][:tools]
  end
end
