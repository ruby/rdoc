# frozen_string_literal: true

# If this file is exist, RDoc generates and removes documents by rubygems plugins.
#
# In follwing cases,
# RubyGems directly exectute RDoc::RubygemsHook.generation_hook and RDoc::RubygemsHook#remove to generate and remove documents.
#
# - RDoc is used as a default gem.
# - RDoc is a old version that doesn't have rubygems_plugin.rb.

# Another RDoc's plugin may already be loaded: Bundler loads the plugins of
# installed gems and then those of gems from a path, such as an rdoc checkout.
# Loading this one too would redefine RDoc's constants and add the hooks twice.
return if defined?(RDoc::RubyGemsHook) &&
  !$LOADED_FEATURES.include?(File.realpath('rdoc/rubygems_hook.rb', __dir__))

require_relative 'rdoc/rubygems_hook'

Gem.done_installing(&RDoc::RubyGemsHook.method(:generate))
Gem.pre_uninstall(&RDoc::RubyGemsHook.method(:remove))
