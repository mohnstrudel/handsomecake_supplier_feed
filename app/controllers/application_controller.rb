class ApplicationController < ActionController::Base
  include AdminAuthentication

  # Before anything else of a page: the nonce of its Content Security Policy
  # is the session's ID (config/initializers/content_security_policy.rb).
  prepend_before_action :begin_session

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  private

  # A browser without a session cookie (its first visit, or signed in and
  # started again) has no session ID until something is written to the
  # session: the nonce was empty then, and the browser blocked the page's own
  # scripts (#93). Writing nothing is enough to begin one. The API, the feeds,
  # the MCP endpoint and the public documents are no ApplicationController and
  # begin none.
  def begin_session = session.update({})
end
