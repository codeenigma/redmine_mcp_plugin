# frozen_string_literal: true

# Load the Redmine test helper. The plugin may be tested from a symlink under
# redmine/plugins, so check both the symlinked and source checkout layouts.
redmine_test_helper = [
  File.expand_path('../../../test/test_helper.rb', __dir__),
  File.expand_path('../../../redmine/test/test_helper.rb', __dir__)
].find { |path| File.file?(path) }

raise 'Unable to locate Redmine test_helper.rb' unless redmine_test_helper

require redmine_test_helper
