# frozen_string_literal: true

require File.expand_path('../test_helper', __dir__)

# Covers the read-only global search surface. Everything runs through a
# mounted MCP::Server so the public tool boundary and result envelope are
# exercised, never the tool body directly.
class RedmineMcpPluginGlobalSearchTest < ActiveSupport::TestCase
  fixtures :projects, :users, :email_addresses, :roles, :members, :member_roles,
           :issues, :issue_statuses, :trackers, :enumerations, :enabled_modules,
           :journals, :journal_details, :wikis, :wiki_pages, :wiki_contents

  def setup
    Setting.plugin_redmine_mcp_plugin = RedmineMcpPlugin::Settings::DEFAULTS.merge('read_only' => '1')
    Setting.clear_cache
    User.current = nil
  end

  def teardown
    User.current = nil
    Setting.clear_cache
  end

  def test_searches_issues_and_returns_a_typed_result_envelope
    issue = Issue.generate!(project_id: 1, tracker_id: 1, status_id: 1,
                            priority_id: 2, author_id: 2,
                            subject: 'mcpglobalsearchneedle')

    payload = search(User.find(1), 'query' => 'mcpglobalsearchneedle')

    assert_equal 1, payload[:total_count]
    assert_equal 1, payload[:returned]
    assert_equal 0, payload[:offset]
    assert_equal false, payload[:has_more]
    assert_equal 1, payload[:counts_by_type].values.sum
    assert_equal 'https://redmine.example.test', payload[:base_url]

    row = payload[:results].first
    assert_equal issue.id, row[:id]
    assert_equal 'issue', row[:type]
    assert_equal 'issues', row[:scope]
    assert_match(/mcpglobalsearchneedle/, row[:title])
    assert_equal 'eCookbook', row[:project]
    assert_equal 'ecookbook', row[:project_identifier]
    assert_equal "https://redmine.example.test/issues/#{issue.id}", row[:url]
  end

  def test_filters_by_type_and_includes_projects_and_wiki_pages
    project_payload = search(User.find(1), 'query' => 'eCookbook', 'types' => ['projects'])

    project_row = project_payload[:results].find { |row| row[:id] == 1 }
    assert_not_nil project_row
    assert_equal 'projects', project_row[:scope]
    assert_equal 'ecookbook', project_row[:project_identifier]
    assert project_row[:url].start_with?('https://redmine.example.test/'), project_row[:url]

    wiki_payload = search(User.find(1), 'query' => 'CookBook', 'types' => ['wiki_pages'])

    wiki_row = wiki_payload[:results].find { |row| row[:scope] == 'wiki_pages' }
    assert_not_nil wiki_row
    assert_equal 'ecookbook', wiki_row[:project_identifier]
    assert wiki_row[:url].start_with?('https://redmine.example.test/'), wiki_row[:url]
  end

  def test_defaults_to_the_exact_project_but_can_include_subprojects
    issue = Issue.generate!(project_id: 3, tracker_id: 1, status_id: 1,
                            priority_id: 2, author_id: 2,
                            subject: 'mcpglobalsubprojectneedle')

    exact = search(User.find(1), 'query' => 'mcpglobalsubprojectneedle',
                                      'project' => 'ecookbook', 'types' => ['issues'])
    assert_equal 0, exact[:total_count]

    with_children = search(User.find(1), 'query' => 'mcpglobalsubprojectneedle',
                                        'project' => 'ecookbook',
                                        'include_subprojects' => true,
                                        'types' => ['issues'])
    assert_equal 1, with_children[:total_count]
    assert_equal issue.id, with_children[:results].first[:id]
    assert_equal 'subproject1', with_children[:results].first[:project_identifier]
  end

  def test_paginates_without_the_core_search_servers_global_cap
    3.times do |index|
      Issue.generate!(project_id: 1, tracker_id: 1, status_id: 1,
                      priority_id: 2, author_id: 2,
                      subject: "mcpglobalsearchpage#{index}")
    end

    first_page = search(User.find(1), 'query' => 'mcpglobalsearchpage',
                                     'types' => ['issues'], 'limit' => 2)
    assert_equal 3, first_page[:total_count]
    assert_equal 2, first_page[:returned]
    assert_equal true, first_page[:has_more]

    second_page = search(User.find(1), 'query' => 'mcpglobalsearchpage',
                                      'types' => ['issues'], 'limit' => 2, 'offset' => 2)
    assert_equal 1, second_page[:returned]
    assert_equal false, second_page[:has_more]
    first_page_ids = first_page[:results].map { |row| row[:id] }
    second_page_ids = second_page[:results].map { |row| row[:id] }
    assert_not_equal first_page_ids, second_page_ids
  end

  def test_an_empty_token_list_returns_an_empty_page
    payload = search(User.find(1), 'query' => 'a')

    assert_equal 0, payload[:total_count]
    assert_equal 0, payload[:returned]
    assert_equal [], payload[:results]
    assert_equal({}, payload[:counts_by_type])
    assert_equal 'https://redmine.example.test', payload[:base_url]
  end

  def test_rejects_unknown_types
    result = call_as(User.find(1), 'global_search', 'query' => 'anything', 'types' => ['bogus'])[:result]

    assert result[:isError]
    assert_match(/Unknown search type/, result[:content].first[:text])
  end

  def test_projects_cannot_be_searched_inside_a_project_scope
    result = call_as(User.find(1), 'global_search', 'query' => 'eCookbook',
                     'project' => 'ecookbook', 'types' => ['projects'])[:result]

    assert result[:isError]
    assert_match(/projects cannot be searched when project is specified/, result[:content].first[:text])
  end

  private

  def search(user, arguments)
    result = call_as(user, 'global_search', arguments)[:result]

    assert_not result[:isError], result[:content]&.first&.dig(:text)
    result[:structuredContent]
  end

  def build_server(user)
    RedmineMcpPlugin::McpServer.build(
      tools: RedmineMcpPlugin::Registry.all.select { |tool| tool.available_to?(user, oauth_scopes: nil) },
      server_context: { user: user, auth: { mode: :api_key },
                        base_url: 'https://redmine.example.test' }
    )
  end

  def call_as(user, name, arguments = {})
    build_server(user).handle(
      { jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: name, arguments: arguments } }
    )
  end
end
