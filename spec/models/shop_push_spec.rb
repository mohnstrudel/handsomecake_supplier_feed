require "rails_helper"

# A push to the shop or a dry run of it, as the admin interface reads it back.
RSpec.describe ShopPush do
  let(:now) { Time.utc(2026, 12, 10, 12, 0) }

  def push(prepared, at: now, status: nil, dry_run: true, id: 7001)
    prepared.shop_pushes.create!(dry_run: dry_run, status: dry_run ? "planned" : "done", action: ("maintain" unless dry_run), started_by: "owner@example.com",
                                 shopify_product_id: "gid://shopify/Product/#{id}", product_status: status, finished_at: at)
  end

  it "finds the latest push that read the shop's product for many prepared products at once, as for one" do
    read_twice = create(:prepared_product)
    push(read_twice, status: "DRAFT", at: now - 2.hours)
    written = push(read_twice, status: "ACTIVE", at: now - 1.hour, dry_run: false)
    push(read_twice, at: now)
    never_read = create(:prepared_product).tap { |prepared| push(prepared) }
    no_push = create(:prepared_product)
    push(create(:prepared_product), status: "ARCHIVED")

    states = described_class.latest_states([ read_twice.id, never_read.id, no_push.id ])

    expect(states.keys).to eq([ read_twice.id ])
    expect(states.fetch(read_twice.id)).to have_attributes(id: written.id, product_status: "ACTIVE", read_at: now - 1.hour)
    expect(states.fetch(read_twice.id).status_of("gid://shopify/Product/7001")).to eq("ACTIVE")
    [ read_twice, never_read, no_push ].each { |prepared| expect(states[prepared.id]).to eq(described_class.latest_state(prepared)) }
    expect(count_queries { expect(described_class.latest_states([])).to eq({}) }).to eq(0)
  end

  it "takes of each prepared product the latest push, dry runs included, as the section Shop does" do
    written_then_read = create(:prepared_product)
    push(written_then_read, dry_run: false, at: now - 1.hour)
    blocked = written_then_read.shop_pushes.create!(dry_run: true, status: "blocked", started_by: "owner@example.com", finished_at: now)
    only_written = create(:prepared_product)
    written = push(only_written, dry_run: false)
    push(create(:prepared_product))

    latest = described_class.latest_of(described_class.where(prepared_product_id: [ written_then_read.id, only_written.id ]))

    expect(latest.pluck(:prepared_product_id, :id)).to contain_exactly([ written_then_read.id, blocked.id ], [ only_written.id, written.id ])
    [ written_then_read, only_written ].each { |prepared| expect(latest.find_by(prepared_product_id: prepared.id)).to eq(Shopify::Overview.new(prepared).latest) }
    expect(latest.where(status: "blocked").pluck(:prepared_product_id)).to eq([ written_then_read.id ])
  end

  it "knows the status only of the product it read, and when it read it" do
    read = push(create(:prepared_product), status: "DRAFT", at: now)
    unfinished = push(create(:prepared_product), status: "ACTIVE", at: nil)

    expect(read.status_of("gid://shopify/Product/7001")).to eq("DRAFT")
    expect(read.status_of("gid://shopify/Product/7002")).to be_nil
    expect(read.read_at).to eq(now)
    expect(unfinished.read_at).to eq(unfinished.created_at)
  end
end
