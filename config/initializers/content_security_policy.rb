# Content Security Policy for the administration interface.
# Product images are hot-linked from supplier CDNs, hence `img-src https:`.
Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self
    policy.font_src    :self, :data
    policy.img_src     :self, :https, :data
    policy.object_src  :none
    policy.script_src  :self
    policy.style_src   :self
    policy.connect_src :self
    policy.base_uri    :self
    policy.form_action :self
    policy.frame_ancestors :none
  end

  # Nonces let the importmap's inline script and Turbo's progress-bar style through.
  # The session's ID, not a value per request: on a Turbo visit the browser
  # keeps the policy of the document it loaded first, so a script of a later
  # page runs only with the same nonce. ApplicationController begins the
  # session before a page is rendered (#93); an answer without a page (the
  # API, /up) needs no nonce and gets no session.
  config.content_security_policy_nonce_generator = ->(request) { request.session.id.to_s }
  config.content_security_policy_nonce_directives = %w[script-src style-src]
end
