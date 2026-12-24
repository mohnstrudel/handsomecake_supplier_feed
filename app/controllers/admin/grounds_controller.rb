module Admin
  # The ground of the admin interface, Cream, Sage or Mist: the signed-in
  # person's own choice, on their row of admin_users and nowhere else
  # (docs/design/README.md, "The ground"). No notice follows a choice: the
  # page shows it.
  class GroundsController < BaseController
    UNKNOWN = "This ground does not exist.".freeze

    def update
      known = AdminUser::GROUNDS.include?(params[:ground])
      current_admin.update!(ground: params[:ground]) if known
      redirect_back_or_to admin_root_path, allow_other_host: false, status: :see_other, alert: (UNKNOWN unless known)
    end
  end
end
