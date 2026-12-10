# frozen_string_literal: true

module RedmineMcpPlugin
  # Resolves the standard issue fields exposed by create_issue and update_issue,
  # and turns core's blank-field validations into an actionable list for MCP
  # callers. Core remains the authority for field availability and validation.
  module IssueFields
    # Core attributes that can be made required by a workflow, mapped to the
    # create_issue/update_issue argument that satisfies them. Anything not in
    # this map is treated as a custom field and reported by its human name.
    ARGUMENT_NAMES = {
      'assigned_to_id' => 'assigned_to',
      'category_id' => 'category',
      'description' => 'description',
      'done_ratio' => 'done_ratio',
      'due_date' => 'due_date',
      'estimated_hours' => 'estimated_hours',
      'fixed_version_id' => 'fixed_version',
      'priority_id' => 'priority',
      'start_date' => 'start_date',
      'subject' => 'subject',
      'tracker_id' => 'tracker'
    }.freeze

    # Core columns that may be reported by required-field validation even when
    # the current tool surface cannot set them yet. They must not be mistaken
    # for custom field names.
    OTHER_CORE_FIELDS = %w[project_id status_id].freeze

    class << self
      # Adds the standard fields this module owns to +attributes+. A field the
      # selected tracker or the caller's roles do not allow is reported through
      # +warnings+ and left unset, matching core's issue form behavior.
      def attributes_for(issue, user, arguments, warnings)
        attributes = {}
        apply_category(issue, user, arguments['category'], attributes, warnings)
        apply_estimated_hours(issue, user, arguments['estimated_hours'], attributes, warnings)
        attributes
      end

      # Returns the create_issue/update_issue arguments whose required fields
      # core rejected as blank. Custom fields keep their human name so the
      # caller can pass them back through custom_fields.
      def missing_required(issue)
        issue.errors.details.filter_map do |attribute, details|
          next unless Array(details).any? { |detail| blank_error?(detail) }

          key = attribute.to_s
          ARGUMENT_NAMES.fetch(key) do
            OTHER_CORE_FIELDS.include?(key) ? key : "custom field #{key.inspect}"
          end
        end.uniq
      end

      private

      # Core adds :blank for its own attributes but uses the localized message
      # string for required custom fields.
      def blank_error?(detail)
        error = detail[:error].to_s
        error == 'blank' || error == I18n.t('activerecord.errors.messages.blank').to_s
      end

      def apply_category(issue, user, value, attributes, warnings)
        return if value.nil?

        unless issue.safe_attribute?('category_id', user)
          warnings << 'category is not available for this issue'
          return
        end

        category = issue.project.issue_categories.find_by(id: value.to_s.to_i) ||
                   issue.project.issue_categories.named(value.to_s).first
        if category.nil?
          raise ToolError,
                "Project #{issue.project.identifier} has no issue category matching #{value.inspect}; " \
                'use get_project to list issue categories'
        end

        attributes['category_id'] = category.id
      end

      def apply_estimated_hours(issue, user, value, attributes, warnings)
        return if value.nil?

        unless issue.safe_attribute?('estimated_hours', user)
          warnings << 'estimated_hours is not available for this issue'
          return
        end

        attributes['estimated_hours'] = value
      end
    end
  end
end
