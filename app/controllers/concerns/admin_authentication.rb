# Session authentication for the administration interface.
#
# Sessions are rows in PostgreSQL (revocable, survive dyno restarts) referenced
# by a signed, HttpOnly, SameSite=Lax cookie that is Secure in production.
module AdminAuthentication
  extend ActiveSupport::Concern

  COOKIE = :admin_session_id

  included do
    helper_method :current_admin if respond_to?(:helper_method)
  end

  private

  def current_admin_session
    return @current_admin_session if defined?(@current_admin_session)

    @current_admin_session = AdminSession.active.includes(:admin_user).find_by(id: cookies.signed[COOKIE])
  end

  def current_admin
    current_admin_session&.admin_user
  end

  def require_admin
    if current_admin_session
      current_admin_session.touch_activity!
    else
      session[:admin_return_to] = request.fullpath if request.get? && !request.xhr?
      redirect_to admin_login_path, alert: "Please sign in."
    end
  end

  def start_admin_session(user)
    return_to = session[:admin_return_to]
    reset_session
    record = user.sessions.create!(ip_address: request.remote_ip, user_agent: request.user_agent.to_s.truncate(250), last_active_at: Time.current)
    user.update_column(:last_sign_in_at, Time.current)
    cookies.signed[COOKIE] = {
      value: record.id, httponly: true, same_site: :lax, secure: Rails.application.config.force_ssl,
      expires: FeedSettings.admin_session_ttl_days.days
    }
    return_to
  end

  def end_admin_session
    current_admin_session&.destroy
    cookies.delete(COOKIE)
    reset_session
  end
end
