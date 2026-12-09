# frozen_string_literal: true

# The plugin is normally installed at <redmine>/plugins/redmine_mcp_plugin, in
# which case the relative path below reaches the host test helper. Development
# checkouts are often symlinked into Redmine from elsewhere, so resolve the
# helper from the current Redmine root as a fallback. Both layouts must work
# without assuming the plugin directory's real location.
redmine_test_helper = [
  File.expand_path('../../../test/test_helper.rb', __dir__),
  File.expand_path('test/test_helper.rb', Dir.pwd)
].find { |path| File.file?(path) }

raise LoadError, 'Cannot find Redmine test/test_helper.rb' if redmine_test_helper.nil?

require redmine_test_helper
