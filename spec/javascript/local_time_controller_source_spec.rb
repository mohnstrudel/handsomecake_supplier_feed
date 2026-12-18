require "rails_helper"

# The controller that turns a UTC <time> into the viewer's zone, read as text
# (spec/javascript/frame_controllers_source_spec.rb says why): every page of
# the admin interface that shows a time uses it (Admin::UiHelper#timestamp).
# The zone is the viewer's; the wording is fixed, so that a time reads as the
# English page around it and as a day the server writes: "03 Dec 2026, 19:47"
# beside "03 Dec 2026". With the browser's own locale a German browser wrote
# "03. Dez. 2026, 19:47" beside the server's English days (#77, PR 2).
RSpec.describe "The controller of the local time" do
  let(:source) { Rails.root.join("app/javascript/controllers/local_time_controller.js").read }
  let(:code) { source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "") }

  it "imports Stimulus and nothing else, writes text only and has the one method" do
    expect(code.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
    expect(code.scan(/^  (?:get |set |static )?\w+\([^)]*\) \{$/).map(&:strip)).to eq([ "connect() {" ])
    expect(code.scan(/\.(\w+) = /).flatten).to eq([ "textContent" ])
    expect(code.scan(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|\.style\b|cssText|\bfetch\(|localStorage|sessionStorage|\.cookie/)).to be_empty
  end

  it "writes the time in one fixed wording, en-GB, never in the browser's own" do
    expect(code.scan(/new Intl\.DateTimeFormat\(([^,]*),/).flatten).to eq([ '"en-GB"' ])
    expect(code).not_to match(/DateTimeFormat\(\s*(undefined|\[\]|navigator|document)/)
    expect(code).not_to match(/toLocale\w*String|navigator\.languages?/)
    expect(code.squish).to include(
      'this.element.textContent = new Intl.DateTimeFormat("en-GB", { ' \
      'year: "numeric", month: "short", day: "2-digit", hour: "2-digit", minute: "2-digit" }).format(date)'
    )
  end

  it "names no time zone: the browser's own is used" do
    expect(code).not_to match(/timeZone|hour12|hourCycle/)
  end

  # en-GB with these options gives "03 Dec 2026, 19:47": the day first with two digits, the month's short name, the
  # year. The server's format for a day is the same three parts in the same order.
  it "writes the day as the server writes one, and the page is in English" do
    expect(Admin::UiHelper::DAY).to eq("%d %b %Y")
    expect(Date.new(2026, 12, 3).strftime(Admin::UiHelper::DAY)).to eq("03 Dec 2026")
    expect(Rails.root.join("app/views/layouts/admin.html.erb").read).to match(/<html[^>]*\blang="en"/)
  end

  it "keeps the UTC text where the datetime cannot be read" do
    expect(code.squish).to include('const date = new Date(this.element.getAttribute("datetime")) if (Number.isNaN(date.getTime())) return')
  end
end
