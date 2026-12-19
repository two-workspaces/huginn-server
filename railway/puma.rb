# frozen_string_literal: true

# Huginn's own Puma settings, plus the background worker. The app is loaded once and both the
# web processes and the worker are forked from it, so they share most of their memory.
$LOAD_PATH.unshift File.expand_path("../lib", __dir__) # for the plugin
_load_from File.expand_path("../config/puma.rb", __dir__)
if ENV["WEB_CONCURRENCY"].to_i > 1
  preload_app!
  before_fork { Process.warmup }
else
  workers 0 # Puma's single mode; Puma itself would read WEB_CONCURRENCY=1 as a cluster of one
end
plugin :huginn_worker
