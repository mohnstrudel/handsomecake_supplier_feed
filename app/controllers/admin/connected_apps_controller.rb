module Admin
  # OAuth clients that may ask for access to the MCP endpoint (for example
  # ChatGPT), and the access administrators have granted them.
  #
  # Registering a client here grants nothing by itself: an administrator still
  # has to confirm the consent page once the app starts the OAuth flow.
  class ConnectedAppsController < BaseController
    SCOPES = [ FeedMcp::SCOPE, FeedMcp::OFFLINE_SCOPE ].join(" ").freeze

    before_action :set_app, only: %i[edit update revoke destroy]

    def index
      @apps = Doorkeeper::Application.order(:created_at, :id).to_a
      tokens = Doorkeeper::AccessToken.where(application_id: @apps.map(&:id)).order(:created_at).to_a
      admins = AdminUser.where(id: tokens.map(&:resource_owner_id).uniq).index_by(&:id)
      @connections = tokens.group_by(&:application_id).transform_values do |records|
        active = records.reject(&:revoked?)
        {
          active: active.any?,
          authorised_by: active.map { |token| admins[token.resource_owner_id]&.email }.compact.uniq,
          last_used_at: records.filter_map(&:last_used_at).max
        }
      end
    end

    def new
      @app = Doorkeeper::Application.new(name: "ChatGPT", confidential: true)
    end

    def create
      @app = Doorkeeper::Application.new(app_params.merge(scopes: SCOPES, confidential: text_param(:client_type) != "public"))
      if @app.save
        EventLog.info("oauth.client_created", admin: current_admin.id, client: @app.uid, confidential: @app.confidential)
        # The secret is stored as a digest, so this response is the only place it is ever shown.
        @client_secret = @app.plaintext_secret if @app.confidential
        render :created, status: :created
      else
        render :new, status: :unprocessable_content
      end
    end

    def edit
    end

    def update
      if @app.update(app_params)
        EventLog.info("oauth.client_updated", admin: current_admin.id, client: @app.uid)
        redirect_to admin_connected_apps_path, notice: "#{@app.name} was updated."
      else
        render :edit, status: :unprocessable_content
      end
    end

    # Ends the access the app has now. The client stays registered, so it can
    # ask an administrator for access again.
    def revoke
      revoke_access(@app)
      EventLog.info("oauth.access_revoked", admin: current_admin.id, client: @app.uid)
      redirect_to admin_connected_apps_path, notice: "Access of #{@app.name} was revoked. It has to be authorised again before it can read the feed."
    end

    def destroy
      @app.destroy!
      EventLog.info("oauth.client_deleted", admin: current_admin.id, client: @app.uid)
      redirect_to admin_connected_apps_path, notice: "#{@app.name} was removed together with its access."
    end

    private

    def set_app
      @app = Doorkeeper::Application.find(params[:id])
    end

    def app_params
      { name: text_param(:name), redirect_uri: text_param(:redirect_uri).to_s.split(/\s+/).join("\n") }
    end

    def revoke_access(app)
      now = Time.current
      Doorkeeper::AccessGrant.where(application_id: app.id, revoked_at: nil).update_all(revoked_at: now)
      Doorkeeper::AccessToken.where(application_id: app.id, revoked_at: nil).update_all(revoked_at: now)
    end
  end
end
