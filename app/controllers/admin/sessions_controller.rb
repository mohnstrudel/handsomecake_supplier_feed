module Admin
  class SessionsController < ApplicationController
    layout "admin_login"

    rate_limit to: 10, within: 3.minutes, only: :create,
               with: -> { redirect_to admin_login_path, alert: "Too many attempts. Try again in a few minutes." }

    def new
      redirect_to admin_root_path if current_admin_session
      @no_admins = AdminUser.none?
    end

    def create
      user = AdminUser.authenticate_by(email: params[:email].to_s.strip.downcase, password: params[:password].to_s)
      if user
        return_to = start_admin_session(user)
        EventLog.info("admin.sign_in", admin: user.id, ip: request.remote_ip)
        redirect_to safe_return_path(return_to), notice: "Signed in."
      else
        EventLog.warn("admin.sign_in_failed", ip: request.remote_ip)
        redirect_to admin_login_path, alert: "Invalid email or password."
      end
    end

    def destroy
      end_admin_session
      redirect_to admin_login_path, notice: "Signed out."
    end

    private

    # Only ever redirect back into the admin area, or to the OAuth consent page
    # that sent the administrator here.
    def safe_return_path(path)
      path.to_s.start_with?("/admin", "#{oauth_authorization_path}?") ? path : admin_root_path
    end
  end
end
