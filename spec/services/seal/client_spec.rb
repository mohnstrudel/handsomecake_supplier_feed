require "rails_helper"
require "rake"

# Seal's Merchant API: the way a product gets into the shop's instalment plan.
RSpec.describe Seal::Client do
  let(:token) { "seal_test_token_000" }
  let(:base) { "https://app.sealsubscriptions.com/shopify/merchant/api" }
  let(:json) { { "Content-Type" => "application/json" } }
  let(:rule) do
    { "id" => 4711, "name" => "Partial Payments", "option" => "Select", "selling_plans" => [ { "selling_plan_id" => 1 } ],
      "product_variants" => [ { "product_id" => "9001", "variant_id" => nil }, { "product_id" => 9002, "variant_id" => "1" }, { "product_id" => "9001", "variant_id" => "2" } ] }
  end

  def answer(body, status: 200) = { status: status, body: JSON.generate(body), headers: json }
  def client(**options) = Seal::Client.new(token: token, **options)

  it "sends nothing without a token" do
    expect { described_class.new(token: nil).rules_page }.to raise_error(Seal::NotConfiguredError, /SEAL_API_TOKEN/)
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "reads the rules with the token in its header and nowhere else" do
    request = stub_request(:get, "#{base}/subscription-rules?page=2").with(headers: { "X-Seal-Token" => token }).to_return(answer({ "success" => true, "payload" => { "subscription_rules" => [ rule ] } }))

    expect(client.rules_page(2).dig("payload", "subscription_rules", 0, "name")).to eq("Partial Payments")
    expect(request).to have_been_made.once
    expect(WebMock).not_to have_requested(:get, /#{token}/)
  end

  it "refuses to add a product while it may only read, before anything is sent" do
    expect(client).to be_read_only
    expect { client.append_products(rule_id: 4711, product_ids: [ 9003 ]) }.to raise_error(Seal::ReadOnlyError, /Nothing was sent/)
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "appends products with all their variants when it was built to write, and never replaces the rule's products" do
    request = stub_request(:put, "#{base}/subscription-rule/append-product-variants").to_return(answer({ "success" => true }))

    client(allow_writes: true).append_products(rule_id: "4711", product_ids: [ 9003, "9004" ])

    expect(request.with(headers: { "X-Seal-Token" => token }) { |sent| JSON.parse(sent.body) == {
      "id" => 4711, "product_variants" => [ { "product_id" => "9003", "variant_id" => nil }, { "product_id" => "9004", "variant_id" => nil } ]
    } }).to have_been_made.once
    expect(described_class.instance_methods(false)).not_to include(:edit_rule, :update_rule)
  end

  # The append may have been carried out when the answer is a 5xx or never comes: it is not sent again.
  it "sends an append once, also after a 503 or a timeout, and still reads again after a 503" do
    put = stub_request(:put, "#{base}/subscription-rule/append-product-variants").to_return({ status: 503, body: "" })
    stub_request(:get, "#{base}/subscription-rule?id=4711").to_return(answer({ "success" => true }))
    writer = client(allow_writes: true)
    writer.rule(4711) # a reading first, as a push asks Seal before it appends

    expect { writer.append_products(rule_id: 4711, product_ids: [ 9003 ]) }.to raise_error(Seal::RequestError, /503/)
    expect(put).to have_been_made.once

    WebMock.reset!
    put = stub_request(:put, "#{base}/subscription-rule/append-product-variants").to_raise(Faraday::TimeoutError)
    expect { client(allow_writes: true).append_products(rule_id: 4711, product_ids: [ 9003 ]) }.to raise_error(Seal::RequestError)
    expect(put).to have_been_made.once

    get = stub_request(:get, "#{base}/subscription-rules?page=1").to_return({ status: 503, body: "" }, answer({ "success" => true }))
    expect(client(allow_writes: true).rules_page).to eq("success" => true)
    expect(get).to have_been_made.twice
  end

  it "takes only numbers for a rule and a product" do
    writer = client(allow_writes: true)

    expect { writer.append_products(rule_id: 4711, product_ids: [ "gid://shopify/Product/1" ]) }.to raise_error(ArgumentError)
    expect { writer.append_products(rule_id: 4711, product_ids: []) }.to raise_error(ArgumentError, /No product/)
    expect { client.rule("1 OR 1") }.to raise_error(ArgumentError)
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "says what went wrong: a rejected token, an error Seal reports, an answer that is not JSON" do
    stub_request(:get, "#{base}/subscription-rules?page=1").to_return({ status: 401, body: "" }, answer({ "success" => false, "error" => "Rule not found" }), { status: 200, body: "<html>" })

    expect { client.rules_page }.to raise_error(Seal::AuthenticationError, /HTTP 401/)
    expect { client.rules_page }.to raise_error(Seal::RequestError, "Seal reports an error: Rule not found")
    expect { client.rules_page }.to raise_error(Seal::RequestError, /not JSON/)
  end

  describe Seal::Rules do
    subject(:rules) { described_class.new(client: client) }

    let(:other) { { "id" => 4712, "name" => "Monthly box", "selling_plans" => [], "product_variants" => [] } }

    it "finds the rules wherever Seal puts them in its answer" do
      expect(described_class.extract({ "success" => true, "payload" => { "subscription_rules" => [ rule, other ] } }).map(&:name)).to eq([ "Partial Payments", "Monthly box" ])
      expect(described_class.extract([ rule ]).sole).to have_attributes(id: "4711", product_ids: %w[9001 9002])
      expect(described_class.extract({ "success" => true, "payload" => { "total" => 0 } })).to eq([])
    end

    it "reads every page until one brings nothing new" do
      stub_request(:get, "#{base}/subscription-rules?page=1").to_return(answer({ "payload" => { "subscription_rules" => [ rule ] } }))
      stub_request(:get, "#{base}/subscription-rules?page=2").to_return(answer({ "payload" => { "subscription_rules" => [ other ] } }))
      stub_request(:get, "#{base}/subscription-rules?page=3").to_return(answer({ "payload" => { "subscription_rules" => [ other ] } }))

      expect(rules.all.map(&:id)).to eq(%w[4711 4712])
    end

    it "gives the rule with a name, with its products, and knows whether a product is in it" do
      stub_request(:get, "#{base}/subscription-rules?page=1").to_return(answer({ "payload" => { "subscription_rules" => [ rule.except("product_variants"), other ] } }))
      stub_request(:get, "#{base}/subscription-rules?page=2").to_return(answer({ "payload" => { "subscription_rules" => [] } }))
      stub_request(:get, "#{base}/subscription-rule?id=4711").to_return(answer({ "payload" => rule }))

      found = rules.named("partial payments")

      expect(found).to have_attributes(id: "4711", name: "Partial Payments")
      expect(found.includes?("gid://shopify/Product/9002")).to be(true)
      expect(found.includes?(9001)).to be(true)
      expect(found.includes?("gid://shopify/Product/9003")).to be(false)
    end

    it "does not pick one of two rules with the same name, and has none for an unknown name" do
      stub_request(:get, "#{base}/subscription-rules?page=1").to_return(answer({ "payload" => { "subscription_rules" => [ rule, rule.merge("id" => 4799) ] } }))
      stub_request(:get, "#{base}/subscription-rules?page=2").to_return(answer({ "payload" => { "subscription_rules" => [] } }))

      expect(rules.named("Partial Payments")).to be_nil
      expect(rules.named("Deposit")).to be_nil
    end
  end

  describe "rake seal:rules" do
    before(:all) do
      Rake.application = Rake::Application.new
      Rails.application.load_tasks
    end

    before { Rake::Task["seal:rules"].reenable }

    it "sends nothing without a token" do
      expect { Rake::Task["seal:rules"].invoke }.to raise_error(SystemExit).and output(/Seal is not configured\. Nothing was sent\./).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "lists the rules and only reads" do
      stub_request(:get, "#{base}/subscription-rules?page=1").to_return(answer({ "payload" => { "subscription_rules" => [ rule ] } }))
      stub_request(:get, "#{base}/subscription-rules?page=2").to_return(answer({ "payload" => { "subscription_rules" => [] } }))
      ENV["SEAL_API_TOKEN"] = token

      Dir.mktmpdir do |directory|
        allow(Rails).to receive(:root).and_return(Pathname(directory))
        expect { Rake::Task["seal:rules"].invoke }.to output(/4711\s+Partial Payments\s+2 products listed/).to_stdout
      end
      expect(a_request(:put, //)).not_to have_been_made
    ensure
      ENV.delete("SEAL_API_TOKEN")
    end
  end
end
