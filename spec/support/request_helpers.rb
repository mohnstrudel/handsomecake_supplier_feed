module ApiHelpers
  def api_token = ENV.fetch("API_TOKEN")

  def api_headers(token = api_token)
    { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }
  end

  def api_get(path, params: {}, headers: api_headers)
    get path, params: params, headers: headers
  end

  def json = JSON.parse(response.body)
end

module AdminHelpers
  ADMIN_PASSWORD = "correct-horse-battery-staple".freeze

  def sign_in_admin(admin = create(:admin_user, password: ADMIN_PASSWORD))
    post admin_login_path, params: { email: admin.email, password: ADMIN_PASSWORD }
    admin
  end
end
