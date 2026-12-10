# frozen_string_literal: true

require File.expand_path('../test_helper', __dir__)

# Covers issue status discovery and transition through the mounted MCP server.
# Status changes are validated against Redmine's workflow rules, not by writing
# status_id directly.
class RedmineMcpPluginIssueStatusTest < ActiveSupport::TestCase
  fixtures :projects, :users, :email_addresses, :roles, :members, :member_roles,
           :issues, :issue_statuses, :issue_categories, :trackers, :enumerations,
           :enabled_modules, :journals, :journal_details

  def setup
    Setting.plugin_redmine_mcp_plugin = RedmineMcpPlugin::Settings::DEFAULTS.merge('read_only' => '0')
    Setting.clear_cache
    @manager = User.find(2)
    @developer = User.find(3)
  end

  def teardown
    Setting.clear_cache
    User.current = nil
  end

  def test_lists_the_current_status_and_workflow_targets
    result = call_as(@manager, 'get_issue_statuses', 'issue_id' => 1)[:result]

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    payload = result[:structuredContent]
    assert_equal 'New', payload[:current_status][:name]
    assert_equal false, payload[:current_status][:is_closed]
    assert_equal %w[New Assigned Resolved Feedback Closed Rejected],
                 payload[:available_statuses].map { |status| status[:name] }
    assert payload[:can_change_status]
  end

  def test_discovery_follows_the_users_workflow
    WorkflowTransition.where(tracker_id: 1, role_id: 2, old_status_id: 1, new_status_id: 5).delete_all

    result = call_as(@developer, 'get_issue_statuses', 'issue_id' => 1)[:result]

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    names = result[:structuredContent][:available_statuses].map { |status| status[:name] }
    assert_includes names, 'Resolved'
    assert_not_includes names, 'Closed'
  end

  def test_discovery_reports_when_the_user_cannot_change_status
    Role.find(2).remove_permission!(:edit_issues)

    result = call_as(User.find(3), 'get_issue_statuses', 'issue_id' => 1)[:result]

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    assert_not result[:structuredContent][:can_change_status]
  end

  def test_discovery_is_available_while_read_only_mode_is_on
    with_mcp_settings('read_only' => '1') do
      result = call_as(@manager, 'get_issue_statuses', 'issue_id' => 1)[:result]
      names = tools_list(build_server(@manager)).map { |tool| tool[:name] }

      assert_not result[:isError], result[:content]&.first&.dig(:text)
      assert_includes names, 'get_issue_statuses'
      assert_not_includes names, 'update_issue_status'
    end
  end

  def test_updates_status_by_name_and_records_a_journal
    issue = Issue.find(1)
    journals_before = Journal.where(journalized: issue).count

    result = update_status_as(@manager, issue, 'Closed')

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    payload = result[:structuredContent]
    assert payload[:changed]
    assert_equal 'New', payload[:previous_status][:name]
    assert_equal 'Closed', payload[:current_status][:name]
    assert_equal 5, payload[:current_status][:id]
    assert_equal journals_before + 1, Journal.where(journalized: issue).count
    assert_equal payload[:journal_id], issue.journals.order(:id).last.id
    assert issue.reload.status.is_closed?
  end

  def test_updates_status_by_id
    resolved = IssueStatus.find_by(name: 'Resolved')

    result = update_status_as(@manager, Issue.find(1), resolved.id)

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    assert_equal 'Resolved', result[:structuredContent][:current_status][:name]
    assert_equal resolved.id, Issue.find(1).status_id
  end

  def test_required_fields_block_a_status_change_with_actionable_error
    issue = Issue.find(4)
    require_workflow_field('category_id', status_id: 2, role_id: 2)
    require_workflow_field('estimated_hours', status_id: 2, role_id: 2)

    result = update_status_as(@manager, issue, 'Assigned')

    assert result[:isError]
    text = result[:content].first[:text]
    assert_match(/required fields are blank:/, text)
    assert_match(/category/, text)
    assert_match(/estimated_hours/, text)
    assert_match(/pass them to update_issue/, text)
    assert_equal 'New', issue.reload.status.name
  end

  def test_status_change_succeeds_after_update_issue_sets_required_fields
    issue = Issue.find(4)
    require_workflow_field('category_id', status_id: 2, role_id: 2)
    require_workflow_field('estimated_hours', status_id: 2, role_id: 2)

    update_result = update_issue_as(@manager, issue,
                                    'category' => 'Stock management', 'estimated_hours' => 2)

    assert_not update_result[:isError], update_result[:content]&.first&.dig(:text)
    result = update_status_as(@manager, issue.reload, 'Assigned')

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    assert_equal 'Assigned', issue.reload.status.name
  end

  def test_setting_the_current_status_is_a_no_op
    issue = Issue.find(1)
    journals_before = Journal.where(journalized: issue).count

    result = update_status_as(@manager, issue, 'New')

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    payload = result[:structuredContent]
    assert_not payload[:changed]
    assert_nil payload[:journal_id]
    assert_equal journals_before, Journal.where(journalized: issue).count
    assert_equal 'New', issue.reload.status.name
  end

  def test_setting_a_status_with_no_outgoing_transitions_again_is_a_no_op
    issue = Issue.find(1)
    update_status_as(@manager, issue, 'Closed')
    issue.reload
    journals_before = Journal.where(journalized: issue).count

    result = update_status_as(@manager, issue, 'Closed')

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    payload = result[:structuredContent]
    assert_not payload[:changed]
    assert_nil payload[:journal_id]
    assert_equal journals_before, Journal.where(journalized: issue).count
    assert_equal 'Closed', issue.reload.status.name
  end

  def test_rejects_a_status_outside_the_users_workflow
    parked = IssueStatus.create!(name: 'Parked', position: 7)
    issue = Issue.find(1)
    journals_before = Journal.where(journalized: issue).count

    result = update_status_as(@manager, issue, parked.name)

    assert result[:isError]
    text = result[:content].first[:text]
    assert_match(/not available/, text)
    assert_match(/Available statuses:/, text)
    assert_equal 'New', issue.reload.status.name
    assert_equal journals_before, Journal.where(journalized: issue).count
  end

  def test_refuses_without_edit_issues_on_the_project
    Role.find(2).remove_permission!(:edit_issues)
    issue = Issue.find(4)

    result = update_status_as(@manager, issue, 'Assigned')

    assert result[:isError]
    assert_match(/permission/i, result[:content].first[:text])
    assert_equal 'New', issue.reload.status.name
  end

  def test_refuses_an_invisible_issue
    result = update_status_as(@developer, Issue.find(4), 'Assigned')

    assert result[:isError]
    assert_match(/No visible issue/, result[:content].first[:text])
    assert_equal 'New', Issue.find(4).status.name
  end

  private

  def require_workflow_field(field_name, status_id:, role_id: 1)
    WorkflowPermission.create!(tracker_id: 1, old_status_id: status_id, role_id: role_id,
                               field_name: field_name, rule: 'required')
  end

  def update_issue_as(user, issue, attributes)
    User.current = user
    with_settings(notified_events: []) do
      call_as(user, 'update_issue', { 'issue_id' => issue.id }.merge(attributes))[:result]
    end
  ensure
    User.current = nil
  end

  def update_status_as(user, issue, status)
    User.current = user
    with_settings(notified_events: []) do
      call_as(user, 'update_issue_status',
              { 'issue_id' => issue.id, 'status' => status })[:result]
    end
  ensure
    User.current = nil
  end

  def with_mcp_settings(overrides)
    Setting.plugin_redmine_mcp_plugin = RedmineMcpPlugin::Settings::DEFAULTS.merge(overrides)
    Setting.clear_cache
    yield
  ensure
    Setting.plugin_redmine_mcp_plugin = RedmineMcpPlugin::Settings::DEFAULTS.merge('read_only' => '0')
    Setting.clear_cache
  end

  def build_server(user)
    RedmineMcpPlugin::McpServer.build(
      tools: RedmineMcpPlugin::Registry.all.select { |tool| tool.available_to?(user, oauth_scopes: nil) },
      server_context: { user: user, auth: { mode: :api_key } }
    )
  end

  def call_as(user, name, arguments = {})
    build_server(user).handle(
      { jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: name, arguments: arguments } }
    )
  end

  def tools_list(server)
    server.handle({ jsonrpc: '2.0', id: 1, method: 'tools/list', params: {} })[:result][:tools]
  end
end
