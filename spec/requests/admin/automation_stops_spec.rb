require "rails_helper"

# The button that stops the scheduled run's drafts (#28), and its release.
# It writes the stop's row and nothing else: no run, no setting, no job.
RSpec.describe "Admin stop of the scheduled run's drafts", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:logged) { [] }
  let!(:admin) { sign_in_admin }

  before do
    allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
      logged << [ level, event, context ]
      original.call(level, event, context)
    end
  end

  def page = Nokogiri::HTML(response.body)

  it "stops the drafts until an administrator releases the stop, and keeps who did it in the row only" do
    expect { post admin_automation_stop_path }.to change(AutomationStop, :count).by(1)

    stop = AutomationStop.active
    expect(stop).to have_attributes(stopped_by: admin.email, released_at: nil)
    expect(response).to redirect_to(admin_import_runs_path)
    # A second press keeps the stop in force; there is one.
    expect { post admin_automation_stop_path }.not_to change(AutomationStop, :count)

    with_env("IMPORT_AUTOMATION" => "drafts") { get admin_import_runs_path }
    expect(page.at_css("#automation-stop").text.squish).to include("the scheduled run's writes are stopped", "No run creates or activates a draft or writes the stock or a price until it is released.")
    expect(page.at_css("#automation-stop").text).not_to include(admin.email)

    delete admin_automation_stop_path
    expect(stop.reload).to have_attributes(released_by: admin.email)
    expect(stop.released_at).to be_present
    expect(AutomationStop.active).to be_nil
    expect(flash[:notice]).to include("does what the stage allows (IMPORT_AUTOMATION=")

    delete admin_automation_stop_path
    expect(flash[:alert]).to eq("No stop is in force.")

    events = logged.select { |_level, event, _context| event.start_with?("import.automation_stop") }
    expect(events).to eq([ [ :info, "import.automation_stop", { stop: stop.id } ], [ :info, "import.automation_stop", { stop: stop.id } ],
                           [ :info, "import.automation_stop_released", { stop: stop.id } ] ])
    expect(logged.to_s).not_to include(admin.email)
    expect(ImportRun.count + ScheduledDraft.count + ShopPush.count).to eq(0)
    expect(enqueued_jobs).to be_empty
  end

  it "is a row that is released, never deleted, and of which one is in force" do
    stop = AutomationStop.stop!(by: admin.email, note: "  Looking at the first   draft  ")
    expect(stop.note).to eq("Looking at the first draft")
    expect { stop.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { AutomationStop.transaction(requires_new: true) { AutomationStop.create!(stopped_by: "someone@example.com") } }.to raise_error(ActiveRecord::RecordNotUnique)

    stop.release!(by: admin.email)
    expect { stop.update!(released_at: nil) }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { AutomationStop.transaction(requires_new: true) { AutomationStop.where(id: stop.id).update_all(released_by: nil) } }.to raise_error(ActiveRecord::StatementInvalid, /automation_stops_released_by_someone/)
    expect(AutomationStop.stop!(by: admin.email)).not_to eq(stop)
  end
end
