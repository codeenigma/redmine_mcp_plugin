# frozen_string_literal: true

# The plugin can be checked out directly at <host>/plugins/redmine_mcp_plugin or
# symlinked there from a source tree beside the host checkout. Try the direct
# layout first, then the source-checkout layout.
host_helper = File.expand_path('../../../test/test_helper', __dir__)
source_helper = File.expand_path('../../../redmine/test/test_helper', __dir__)
require(File.exist?(host_helper) ? host_helper : source_helper)
