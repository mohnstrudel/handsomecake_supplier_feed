#!/usr/bin/env ruby
# Removes session-specific and personal values from a saved supplier page so it
# can be committed as a test fixture. The page structure is left untouched.
#
#   ruby script/sanitize_fixture.rb saved_page.html > spec/fixtures/fnc/page.html
#
# Always review the output before committing it.

module FixtureSanitizer
  KEEP_EMAIL_DOMAINS = %w[fanaticanimestore.com example.com example.invalid].freeze

  RULES = [
    # JSON Web Tokens (BigCommerce storefront API token and similar)
    [ %r{eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}}, "REDACTED.JWT.TOKEN" ],
    # Cloudflare per-request parameters
    [ /(__CF\$cv\$params=\{)[^}]*(\})/, "\\1r:'REDACTED',t:'REDACTED'\\2" ],
    # Any "...token...": "value" pair in inline JSON, plain or escaped (\" or \u0022):
    # storefront API tokens, request tokens, third-party widget access tokens
    [ /([A-Za-z_-]*token[A-Za-z_-]*(?:\\u0022|\\?["'])\s*:\s*(?:\\u0022|\\?["']))[^"'\\]{6,}/i, "\\1REDACTED" ],
    [ /(data-(?:csrf|xsrf)[a-z-]*=")[^"]+/i, "\\1REDACTED" ]
  ].freeze
  EMAIL = /[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})/

  module_function

  def call(html)
    text = html.dup
    RULES.each { |pattern, replacement| text.gsub!(pattern, replacement) }
    text.gsub(EMAIL) { KEEP_EMAIL_DOMAINS.include?(Regexp.last_match(1).downcase) ? Regexp.last_match(0) : "redacted@example.invalid" }
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: ruby script/sanitize_fixture.rb FILE > OUTPUT" unless ARGV.size == 1
  $stdout.write FixtureSanitizer.call(File.read(ARGV.first, encoding: "UTF-8"))
end
