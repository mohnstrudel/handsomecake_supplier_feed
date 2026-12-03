# Keep secrets out of the logs. API tokens are only ever sent in the
# Authorization header (which Rails does not log); these filters cover
# parameters and anything that might be put into a URL by mistake.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :authorization, :api_key, :access_token, /\Akey\z/i
]
