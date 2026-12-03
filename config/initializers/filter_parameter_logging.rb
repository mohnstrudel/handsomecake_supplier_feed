# Keep secrets out of the logs. API tokens are only ever sent in the
# Authorization header (which Rails does not log); these filters cover
# parameters and anything that might be put into a URL by mistake.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :authorization, :api_key, :access_token, /\Akey\z/i,
  # OAuth: authorization codes, PKCE values and the client's state. Rails applies
  # these filters to the query string of logged redirect targets as well, which
  # is where an authorization code travels.
  /\Acode\z/i, :code_verifier, :code_challenge, /\Astate\z/i
]
