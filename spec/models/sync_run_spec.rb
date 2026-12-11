require "rails_helper"

RSpec.describe SyncRun do
  let(:supplier) { create(:supplier) }

  def run(status, *errors) = supplier.sync_runs.create!(mode: "refresh", trigger: "spec", status: status, started_at: Time.current, error_summary: errors)

  # A refusal is never worked around (AGENTS.md, rule 7): what the run
  # recorded says whether the supplier refused it.
  describe "#refusal" do
    it "is the refusal the run recorded: blocked, robots.txt or rate limiting" do
      blocked = { "scope" => "product", "type" => "Http::BlockedError", "status" => 403, "message" => "refused" }
      limited = { "scope" => "product", "type" => "Http::RateLimitedError", "status" => 429, "message" => "slow down" }

      expect(run("blocked", blocked).refusal).to eq(blocked)
      expect(run("partial", limited).refusal).to eq(limited)
      expect(run("blocked", { "scope" => "catalog", "type" => "Http::RobotsDisallowedError", "message" => "disallowed" }).refusal).to include("type" => "Http::RobotsDisallowedError")
    end

    it "is a blocked run even where the refusal was not recorded among its errors" do
      expect(run("blocked").refusal).to eq("scope" => "run")
    end

    it "is nil for a run that failed in another way, or went through" do
      expect(run("partial", { "scope" => "product", "type" => "Http::NotFoundError", "status" => 404, "message" => "gone" }).refusal).to be_nil
      expect(run("succeeded").refusal).to be_nil
    end
  end
end
