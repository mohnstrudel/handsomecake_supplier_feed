require "rails_helper"

# The controller that submits a list's form as one types or chooses, read as
# text (spec/javascript/frame_controllers_source_spec.rb says why). The form
# stands outside the frame it loads (#77, PR 3), so the controller also keeps
# the number beside "More filters" as the server writes it.
RSpec.describe "The controller that submits a filter form" do
  let(:source) { Rails.root.join("app/javascript/controllers/autosubmit_controller.js").read }
  let(:code) { source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "") }

  def view(name) = Rails.root.join("app/views/admin/#{name}/_filters.html.erb").read

  it "imports Stimulus and nothing else" do
    expect(code.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
  end

  it "writes the number as text only: no markup, no style, no address, no request" do
    forbidden = /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|\.style\b|cssText|className|classList|
                 \bfetch\(|XMLHttpRequest|sendBeacon|location|history|localStorage|sessionStorage|\.cookie/x

    expect(code.scan(forbidden)).to be_empty
    expect(code.scan(/\.(\w+) = /).flatten).to eq(%w[timeout textContent])
    expect(code).to include(%(static targets = ["field", "count"]))
  end

  it "counts the fields that hold a value before each submit, in the server's words" do
    expect(code).to include(%(const set = this.fieldTargets.filter((field) => field.value.trim() !== "").length))
    expect(code).to include(%(this.countTarget.textContent = set > 0 ? ` (${set} set)` : ""))
    expect(code.scan("this.recount()").size).to eq(2)
    expect(code.index("this.recount()")).to be < code.index("this.element.requestSubmit()")
    # A form without a count (another page's) submits as before.
    expect(code).to include("if (!this.hasCountTarget) return")
  end

  it "is given the fields of More filters on both lists, and the count in the summary" do
    { "products" => 7, "imports" => 3 }.each do |list, fields|
      more = view(list).split('<details class="disclosure">').last

      expect(more.scan(/autosubmit_target: "field"/).size).to eq(fields), list
      expect(view(list).scan(/autosubmit_target: "field"/).size).to eq(fields), list
      expect(more).to include(%(More filters<span data-autosubmit-target="count"><%= " (\#{more} set)" if more.positive? %></span>))
    end
  end
end
