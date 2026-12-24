require "rails_helper"

# The ground of the admin interface, Cream, Sage or Mist (#111;
# docs/design/README.md, "The ground"): a person's own taste, kept on their
# row of admin_users, written into <body> of every page of the frame and
# nowhere else. The sign-in page and the OAuth pages stay on Cream
# (spec/requests/admin/frame_spec.rb).
RSpec.describe "The ground of the admin interface", type: :request do
  let(:admin) { create(:admin_user, email: "anna.schmidt@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml" } }

  def page = Nokogiri::HTML5(response.body)
  def ground = page.at_css("body")["data-ground"]
  def choice = page.css("aside#sidebar button[name='ground']").to_h { |button| [ button["value"], button["aria-pressed"] ] }

  it "is Cream until a person chooses" do
    sign_in_admin(admin)
    get admin_root_path

    expect(admin.reload.ground).to eq("cream")
    expect(ground).to eq("cream")
    expect(choice).to eq("cream" => "true", "sage" => "false", "mist" => "false")
  end

  it "is chosen in the profile: one form with a button for each ground, its name in words" do
    sign_in_admin(admin)
    get admin_root_path
    form = page.at_css("aside#sidebar details form[action='#{admin_ground_path}']")

    expect(form.at_css("input[name='_method']")["value"]).to eq("patch")
    expect(form.at_css("fieldset > legend").text).to eq("Ground")
    expect(form.css("button").map { |button| [ button["type"], button.text.strip ] }).to eq([ %w[submit Cream], %w[submit Sage], %w[submit Mist] ])
    expect(form.css("button > span").map { |sample| sample["aria-hidden"] }).to eq(%w[true] * 3)
  end

  # As Turbo sends it: a redirect with 303, which it follows, taking the new page's <body> with its data-ground.
  it "is saved, and the page a person was on comes back on the new ground, as does every page after it" do
    sign_in_admin(admin)
    follow_redirect!

    AdminUser::GROUNDS.reverse_each do |chosen|
      patch admin_ground_path, params: { ground: chosen }, headers: turbo.merge("Referer" => admin_imports_url)

      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(admin_imports_url)
      follow_redirect!(headers: turbo)
      expect(ground).to eq(chosen)
      expect(choice.key("true")).to eq(chosen)
      expect(page.css(".flash")).to be_empty
      get admin_settings_path
      expect(ground).to eq(chosen)
    end
    expect(admin.reload.ground).to eq("cream")
  end

  it "belongs to the person signed in: another administrator's stays, also where the request names them" do
    other = create(:admin_user, email: "someone.else@example.com", ground: "mist")
    sign_in_admin(admin)

    patch admin_ground_path, params: { ground: "sage", id: other.id, admin_user_id: other.id, admin_user: { id: other.id, owner: true, email: "x@example.com" } }

    expect(admin.reload).to have_attributes(ground: "sage", owner: false, email: "anna.schmidt@example.com")
    expect(other.reload.ground).to eq("mist")
  end

  it "stays with the person over a sign-out, in every browser they sign in with" do
    admin.update!(ground: "sage")
    sign_in_admin(admin)
    delete admin_logout_path
    get admin_login_path
    expect(page.at_css("body")["data-ground"]).to be_nil

    sign_in_admin(admin)
    get admin_root_path
    expect(ground).to eq("sage")
  end

  it "refuses a ground that does not exist, and says so" do
    admin.update!(ground: "sage")
    sign_in_admin(admin)

    [ { ground: "midnight" }, { ground: "Cream" }, { ground: "" }, { ground: [ "mist" ] }, { ground: { a: "mist" } }, {} ].each do |params|
      patch admin_ground_path, params: params

      expect(response).to redirect_to(admin_root_path)
      follow_redirect!
      expect(page.at_css(".flash [role='alert']").text).to eq("This ground does not exist.")
      expect(admin.reload.ground).to eq("sage")
      expect(ground).to eq("sage")
    end
  end

  it "needs a session" do
    admin
    patch admin_ground_path, params: { ground: "mist" }

    expect(response).to redirect_to(admin_login_path)
    expect(AdminUser.pluck(:ground)).to eq(%w[cream])
  end

  it "leads back to this app only" do
    sign_in_admin(admin)
    patch admin_ground_path, params: { ground: "mist" }, headers: { "Referer" => "https://elsewhere.example/admin" }

    expect(response).to redirect_to(admin_root_path)
  end

  # The choice leads back to the page's address by GET. A page that answers a form has none, or another page there:
  # a confirmation would be a 404, and the one-time secret of an app would be gone.
  it "is offered on pages that were asked for, not on one that answers a form" do
    sign_in_admin(admin)
    post admin_connected_apps_path, params: { connected_app: { name: "" } }

    expect(response).to have_http_status(:unprocessable_content)
    expect(ground).to eq("cream")
    expect(page.css("aside#sidebar details form[action='#{admin_ground_path}']")).to be_empty
    expect(page.css("aside#sidebar details form[action='#{admin_logout_path}']").size).to eq(1)

    get admin_connected_apps_path
    expect(page.css("aside#sidebar details form[action='#{admin_ground_path}']").size).to eq(1)
  end

  it "is written into no page as a style: a word on <body>, which the stylesheet reads" do
    sign_in_admin(admin)
    get admin_root_path

    expect(page.css("[style], style")).to be_empty
    expect(page.at_css("html").to_h.keys).not_to include("data-ground")
  end

  it "is one of three in the database as well" do
    expect { admin.update_column(:ground, "midnight") }.to raise_error(ActiveRecord::StatementInvalid, /admin_users_ground_known/)
  end
end
