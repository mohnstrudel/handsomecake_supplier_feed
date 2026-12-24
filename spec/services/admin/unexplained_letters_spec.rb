require "rails_helper"

# "Letters not explained in the shop" (#117; docs/IMPORT.md, "Products the
# shop has"): from what the app sent last and what its readings found.
RSpec.describe Admin::UnexplainedLetters do
  let(:block) { "<p>Words</p><h4>Versions</h4><ul><li>A: Tokomaki</li><li>B: Sufolaki</li></ul>" }

  def product(editions, shop: true, **attributes)
    create(:prepared_product, supplier_product: create(:product, :published), state: "ready", **attributes).tap do |prepared|
      editions.each { |edition| create(:prepared_variant, prepared_product: prepared, edition: edition) }
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", title: "x", linked_by: "a@example.com") if shop
    end
  end

  def push(prepared, html, status: "ok", key: "input", dry_run: false, product_id: prepared.shop_product.shopify_product_id, problems: [], more: [])
    prepared.shop_pushes.create!(
      dry_run: dry_run, status: dry_run ? "planned" : "done", started_by: "a@example.com", shopify_product_id: product_id, problems: problems, finished_at: Time.current,
      steps: [ { name: "x", status: status, variables: { key => { "descriptionHtml" => html } } }, *more ]
    )
  end

  it "lists products of the shop with a letter whose last text there names not each of them" do
    unsent = product([ "Regular A", "B" ])
    partly = product(%w[A B C]).tap { |prepared| push(prepared, block) }
    refused = product(%w[A B]).tap { |prepared| push(prepared, block, status: "refused") }
    planned = product(%w[A B]).tap { |prepared| push(prepared, block, status: "planned", dry_run: true) }
    other = product(%w[A B]).tap { |prepared| push(prepared, block, product_id: "gid://shopify/Product/1") }
    product(%w[A B]).tap { |prepared| push(prepared, block) }
    product(%w[A B]).tap { |prepared| push(prepared, "<p>Words</p>"); push(prepared, block, key: "product") }
    # That the shop's text names a letter somehow does not explain it.
    named = product(%w[A B]).tap { |prepared| push(prepared, nil, dry_run: true, problems: [ { "code" => "version_lines_in_shop", "detail" => "x", "blocks" => false } ]) }
    not_shown = product(%w[A B]).tap { |prepared| push(prepared, block, problems: [ { "code" => "still_missing", "detail" => "product.descriptionHtml: 90 characters is still missing after the write.", "blocks" => false } ]) }
    lost = product(%w[A B]).tap { |prepared| push(prepared, block, status: "failed", more: [ { name: "shop", status: "failed" } ]) }
    # An answer that was lost, and the shop read afterwards.
    product(%w[A B]).tap { |prepared| push(prepared, block, status: "failed") }
    product(%w[Regular Deluxe])
    product(%w[A B], shop: false)
    product(%w[A B], hold: "stock_only")

    expect(described_class.ids).to contain_exactly(*[ unsent, partly, refused, planned, other, named, not_shown, lost ].map(&:id))
  end

  it "takes what the last reading said of released lines before what was sent" do
    id = nil
    [ { "explained" => false }, { "explained" => true } ].each do |found|
      prepared = product(%w[A B]).tap { |one| push(one, block) }
      prepared.update_columns(version_lines_release: { "at" => "x", "shop_product" => prepared.shop_product.shopify_product_id, "found" => found })
      id ||= prepared.id
    end

    expect(described_class.ids).to eq([ id ])
  end

  it "keeps a product whose translations never got the lines, also after the release was taken back" do
    prepared = product(%w[A B])
    step = { name: "version_lines", status: "ok", variables: { product: { descriptionHtml: block } }, about: { before: { en: "1", de: "2" } } }
    prepared.shop_pushes.create!(dry_run: false, status: "failed", started_by: "a@example.com", shopify_product_id: prepared.shop_product.shopify_product_id, finished_at: Time.current, steps: [ step ])
    expect(described_class.ids).to eq([ prepared.id ])

    done = { name: "version_lines_translations", status: "ok", variables: { translations: [ { locale: "de", key: "body_html", value: block } ] } }
    prepared.shop_pushes.create!(dry_run: false, status: "done", started_by: "a@example.com", shopify_product_id: prepared.shop_product.shopify_product_id, finished_at: Time.current, steps: [ done ])
    expect(described_class.ids).to be_empty
  end

  it "is what the list shows and its tabs count, from one reading" do
    found = product(%w[A B])
    product(%w[A B]).tap { |prepared| push(prepared, block) }
    allow(described_class).to receive(:new).and_call_original
    list = Admin::ImportList.new("letters" => "unexplained")

    expect(list.scope.map(&:id)).to eq([ found.id ])
    expect(list.state_counts).to eq("ready" => 1)
    expect(list.active).to eq("letters" => "unexplained")
    expect(described_class).to have_received(:new).once
    expect(Admin::ImportList.new("letters" => "other").active).to eq({})
  end
end
