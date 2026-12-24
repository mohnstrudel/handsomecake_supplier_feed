# Keep secrets out of the logs. API tokens are only ever sent in the
# Authorization header (which Rails does not log); these filters cover
# parameters and anything that might be put into a URL by mistake.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :authorization, :api_key, :access_token, /\Akey\z/i,
  # OAuth: authorization codes, PKCE values and the client's state. Rails applies
  # these filters to the query string of logged redirect targets as well, which
  # is where an authorization code travels.
  /\Acode\z/i, :code_verifier, :code_challenge, /\Astate\z/i,
  # The wording of the description instructions a person saves (docs/AI.md,
  # "The description prompt"): no prompt text in the log, neither in the
  # form's parameters nor in the SQL that stores it (Active Record filters its
  # bind values with this list as well). The rules are prompt text too.
  /\A(audience|heading_guidance|paragraph_guidance|features_guidance|rules)\z/,
  # A value saved on the settings page (#76): the form's value, also in the
  # query string of a confirmation page, and the SQL that stores it and its
  # change. A personal value (REPORT_TO, MAIL_FROM, SCRAPER_CONTACT) is in
  # the table `settings` and on the settings page, nowhere else. The
  # password a confirmation asks for is covered by :passw.
  /\A(value|old_value|new_value)\z/,
  # StoreMate's exports as a person uploads them (#107): the files, whose
  # names Rails would log with the parameters, and the names of StoreMate's
  # warehouses.
  /\A(purchases_file|sales_file|warehouses)\z/,
  # The line a person pastes on the page "Stock file" (#51): meant is a
  # header, but a row of data could be pasted by mistake. The line is no
  # secret once it was taken; the names of its columns are then in the table.
  /\Aheader_line\z/
]
