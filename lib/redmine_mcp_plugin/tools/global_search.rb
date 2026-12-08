# frozen_string_literal: true

module RedmineMcpPlugin
  module Tools
    # Searches Redmine's searchable content with the caller's project and type
    # permissions, returning a paginated, typed result envelope.
    class GlobalSearch < Base
      tool_name 'global_search'
      title 'Search Redmine'
      description 'Search Redmine content visible to the authenticated user across issues, news, ' \
                  'documents, changesets, wiki pages, messages and projects. Omit project to search ' \
                  'all visible projects. Results are returned newest first.'
      permission :search_project
      input_schema(
        'type' => 'object',
        'properties' => {
          'query' => { 'type' => 'string', 'minLength' => 1,
                       'description' => 'Search terms. Supports quoted phrases; terms shorter than ' \
                                        'two characters are ignored unless they are Han characters.' },
          'project' => { 'type' => %w[string integer],
                         'description' => 'Restrict to one project (identifier or numeric id).' },
          'include_subprojects' => { 'type' => 'boolean', 'default' => false,
                                     'description' => 'When project is given, include entries in ' \
                                                      'descendant projects. Defaults to false. Has no ' \
                                                      'effect without project.' },
          'types' => { 'type' => 'array', 'items' => { 'type' => 'string' },
                       'description' => 'Restrict to search types such as issues, news, documents, ' \
                                        'changesets, wiki_pages, messages or projects. Defaults to all ' \
                                        'available types.' },
          'all_words' => { 'type' => 'boolean', 'default' => true,
                           'description' => 'Require every search term to match. Defaults to true.' },
          'titles_only' => { 'type' => 'boolean', 'default' => false,
                             'description' => 'Search titles only. Defaults to false.' },
          'attachments' => { 'type' => 'string', 'enum' => %w[0 1 only], 'default' => '0',
                             'description' => 'Search attachments: 0 excludes them, 1 includes them, ' \
                                              'only searches attachments. Defaults to 0.' },
          'open_issues' => { 'type' => 'boolean', 'default' => false,
                             'description' => 'Restrict issue results to open issues. Defaults to false.' },
          'offset' => { 'type' => 'integer', 'minimum' => 0,
                        'description' => 'Rows to skip, for paging past the server cap. Defaults to 0.' },
          'limit' => { 'type' => 'integer', 'minimum' => 1,
                       'description' => 'Maximum results to return.' }
        },
        'required' => %w[query],
        'additionalProperties' => false
      )

      # Redmine's result-ID cache key does not include OAuth scopes. A token
      # narrowed to a different set of view permissions must not read another
      # token's cached ids, so MCP searches bypass that cache entirely.
      class UncachedFetcher < Redmine::Search::Fetcher
        private

        def load_result_ids_from_cache
          load_result_ids
        end
      end

      private

      def perform(arguments)
        project = fetch_project(arguments['project']) if arguments['project'].present?
        authorize!(:view_project, project) if project

        offset = offset_for(arguments)
        fetcher = UncachedFetcher.new(
          arguments['query'].to_s.strip,
          user,
          search_types(arguments['types'], project),
          search_projects(project, arguments['include_subprojects'] == true),
          all_words: arguments.fetch('all_words', true) == true,
          titles_only: arguments.fetch('titles_only', false) == true,
          attachments: arguments['attachments'].presence || '0',
          open_issues: arguments.fetch('open_issues', false) == true
        )

        # An empty token list would build an unconstrained query in core.
        return empty_page(offset) if fetcher.tokens.blank?

        with_current_user do
          rows = fetcher.results(offset, limit_for(arguments)).map { |result| summarise(result) }
          paged(total: fetcher.result_count, offset: offset, key: :results, rows: rows)
            .merge(counts_by_type: fetcher.result_count_by_type.to_h,
                   base_url: redmine_base_url)
        end
      end

      def search_projects(project, include_subprojects)
        return nil if project.nil?

        include_subprojects ? project.self_and_descendants.to_a : project
      end

      def search_types(requested, project)
        available = Redmine::Search.available_search_types.map(&:to_s)
        requested = Array(requested).map(&:to_s).reject(&:blank?)
        unknown = requested - available
        raise ToolError, "Unknown search type(s): #{unknown.join(', ')}" if unknown.any?

        types = requested.presence || available
        return types unless project

        if requested.present? && types == ['projects']
          raise ToolError, 'projects cannot be searched when project is specified'
        end

        types - ['projects']
      end

      def empty_page(offset)
        paged(total: 0, offset: offset, key: :results, rows: [])
          .merge(counts_by_type: {}, base_url: redmine_base_url)
      end

      def summarise(result)
        project = project_for(result)
        {
          id: result.id,
          type: result.event_type.to_s,
          scope: result.class.name.underscore.pluralize,
          title: result.event_title,
          project: project&.name,
          project_identifier: project&.identifier,
          description: result.event_description,
          datetime: iso(result.event_datetime),
          url: absolute_url(path_for(result))
        }
      end

      def project_for(result)
        return result if result.is_a?(Project)

        result.project if result.respond_to?(:project)
      end

      def path_for(result)
        event_url = result.event_url
        return event_url.to_s unless event_url.is_a?(Hash)

        Rails.application.routes.url_helpers.url_for(event_url.merge(only_path: true))
      rescue ActionController::UrlGenerationError
        nil
      end

      # Redmine's Fetcher reads User.current in its private query path rather
      # than using the user passed to its constructor.
      def with_current_user
        previous = User.current
        User.current = user
        yield
      ensure
        User.current = previous
      end
    end
  end
end
