Rails.application.routes.draw do
  # Public health check for load balancers and uptime monitors. Exposes no data.
  get "up" => "rails/health#show", as: :rails_health_check

  root to: redirect("/admin")

  namespace :api, defaults: { format: :json } do
    namespace :v1 do
      get "openapi", to: "openapi#show", constraints: { format: /json|yaml/ }

      resources :suppliers, only: :index
      resources :products, only: %i[index show], constraints: { id: /[^\/]+/ } do
        collection do
          get :latest
          get :updated
        end
        member { get :changes }
      end
      resources :sync_runs, only: :index do
        collection { get :latest }
      end
    end

    match "*unmatched", to: "v1/errors#not_found", via: :all
  end
  match "api", to: "api/v1/errors#not_found", via: :all, defaults: { format: :json }

  # MCP endpoint for AI clients, and the OAuth 2.1 authorization server that
  # protects it (docs/MCP.md). The discovery documents are public and data-free.
  match "mcp", to: "mcp#handle", via: %i[get post delete], format: false
  get ".well-known/oauth-protected-resource(/mcp)", to: "oauth/metadata#protected_resource", format: false
  get ".well-known/oauth-authorization-server", to: "oauth/metadata#authorization_server", format: false
  # The receiver of the shop's webhooks (docs/SHOPIFY.md, "Webhooks"): no
  # session and no token, the signature of every request instead (AGENTS.md,
  # rule 11). It answers without data.
  post "webhooks/shopify", to: "shopify_webhooks#create", as: :shopify_webhooks, format: false

  use_doorkeeper do
    controllers authorizations: "oauth/authorizations", tokens: "oauth/tokens"
    # Clients are managed by administrators under /admin/connected_apps.
    skip_controllers :applications, :authorized_applications, :token_info
  end

  # Supplementary feeds
  get "feed", to: "feeds#show", constraints: { format: /xml|json/ }, defaults: { format: :xml }

  namespace :admin do
    root to: "dashboard#show"

    get "login", to: "sessions#new"
    post "login", to: "sessions#create"
    delete "logout", to: "sessions#destroy"
    # The ground of the admin interface for the signed-in person (#111).
    resource :ground, only: :update

    resources :products, only: %i[index show new create] do
      member do
        post :refetch
        post :reparse
        post :retry_images
        patch :review
        get :history
      end
      # The product as the shop will offer it (import layer).
      resource :preparation, only: %i[show create update] do
        post :run
        # Reads the shop's references again in a job, by queries, so that an
        # entry created in Shopify is offered at once (#73).
        post :references, action: :read_references
        patch :hold
        # Main or side for this product alone, or as its franchise again
        # (#121): a person's word, logged; nothing is run or sent.
        patch :standing
        patch :review
        patch :unlock
        # What the letters of the variants stand for in the description
        # (#117; docs/IMPORT.md, "What the letters stand for"): a person's
        # lines, and one handed back (label=A).
        patch :version_lines
        patch "version_lines/unlock", action: :unlock_version_line, as: :unlock_version_line
        # For a product the shop has (docs/IMPORT.md, "Products the shop
        # has"): the lines released for the shop's description or taken back,
        # and its photos asked about an open letter (one paid question).
        patch "version_lines/release", action: :release_version_lines, as: :release_version_lines
        patch "version_lines/withdraw", action: :withdraw_version_lines, as: :withdraw_version_lines
        patch "version_lines/photos", action: :ask_version_photos, as: :ask_version_photos
        patch "variants/:variant_id", action: :variant, as: :variant
        patch "images/:image_id", action: :image, as: :image
        # The first or the second image of a new product in the shop (#80;
        # docs/IMPORT.md, "The image order"): place=first|second.
        patch "images/:image_id/place", action: :place_image, as: :place_image
        # A successor listing (docs/IMPORT.md, "A successor listing"): the
        # page of either listing shows the proposal; joined, refused and
        # undone on the product of the shop.
        post "successors/:candidate_id/join", action: :join_successor, as: :join_successor
        delete "successors/:candidate_id/join", action: :undo_join, as: :undo_join
        post "successors/:candidate_id/refusal", action: :refuse_successor, as: :refuse_successor
      end
      # The prepared product and the shop: a dry run read in a job, and the
      # decisions about what it found (docs/SHOPIFY.md).
      resource :shop, only: [], controller: "shop" do
        post :preview
        post :link
        delete :link, action: :unlink
        post :other_statue
        delete :other_statue, action: :withdraw_other_statue
        # The confirmation of a write is a page of its own; only its POST writes.
        get :push, action: :confirm
        post :push
        # "Push & activate" (#97): the dry run, the push and the activation
        # of one product, confirmed by the button of the product's page.
        post :push_and_activate
        # The stock (docs/SHOPIFY.md, "Stock"): purchases, and taking the
        # stock of a product the shop had over.
        post :purchases, action: :record_purchase
        delete "purchases/:purchase_id", action: :void_purchase, as: :purchase
        post :take_over
        post :give_back
        # Which variant of the listing a variant is, after the pair was lost (#51).
        post :pair_again
        post :release_pair
        # A discount on a variant of the shop (docs/SHOPIFY.md, "Discounts"):
        # entered, changed and ended here, written by a maintenance run.
        post :discount, action: :set_discount
        delete :discount, action: :end_discount
      end
    end
    resources :imports, only: :index do
      # Reads the shop's stock of every variant in a job: queries only.
      post :reconcile_stock, on: :collection
    end
    # The shop's whole inventory as a reading a person starts finds it (#51;
    # docs/SHOPIFY.md, "The shop's inventory"): the POST asks for a
    # reading, which a job makes by queries. Nothing is written to the shop.
    resource :shop_inventory, only: %i[show create], controller: "shop_inventory" do
      # The older products compared with the supplier's catalogue (#51;
      # docs/SHOPIFY.md, "The older products and the supplier's
      # catalogue"): a person's words about vendors and about products.
      # Both write the two tables of those words and nothing else.
      resource :vendors, only: %i[show update], controller: "inventory_vendors"
      resource :decisions, only: :create, controller: "inventory_decisions"
      # The pictures of these products (#165; docs/SHOPIFY.md, "The pictures
      # of the comparison"): the POST asks for a reading, which a job makes,
      # by queries and from the shop's picture server. Nothing is written to the shop.
      resource :pictures, only: :create, controller: "inventory_pictures"
      # A model asked about the products that need clarification (#165;
      # docs/AI.md, "The statue comparison"): the page says how many
      # questions there are and what they may cost, its POST starts the one
      # run, which a job makes, and the DELETE stops it.
      resource :model, only: %i[show create destroy], controller: "inventory_model"
      # The products the supplier still lists, taken in for their stock (#51;
      # docs/SHOPIFY.md, "Taken in for the stock"): which listings the hourly
      # synchronisation shall read, and which product is linked with which
      # variants. The page is the confirmation; its jobs write nothing to the shop.
      resource :take_ins, only: :show, controller: "stock_take_ins" do
        post :read
        post :confirm
      end
      # Taking the stock of many of them over at once (docs/SHOPIFY.md,
      # "Taking over many"): the page is the confirmation. "read" reads the
      # shop's numbers in a job, by queries; neither writes to the shop.
      resource :take_overs, only: %i[show create], controller: "stock_take_overs" do
        post :read
      end
      # The file for Shopify's own inventory import (#51; docs/SHOPIFY.md,
      # "The stock file"): made here, downloaded and imported by a person.
      # Nothing here sends it anywhere or writes to the shop.
      resources :files, only: %i[index show create], controller: "inventory_files" do
        collection do
          # The units of StoreMate no product of the shop is found for, page by page.
          get :units
          # A person looked at what the code cannot decide.
          post :looked_at
          # The first line of the shop's own export: how it spells the columns.
          post :header
        end
        member do
          get :download
          # The file that puts back what was there before this one.
          post :reverse
          # A person says why other variants changed since the file was made.
          post :confirm_others
        end
      end
    end
    # The scheduled runs of the import, as they recorded themselves. Nothing
    # here starts one: Heroku Scheduler does, in the stage the owner set.
    resources :import_runs, only: :index
    # The stop of the scheduled run's drafts, and its release (#28).
    resource :automation_stop, only: %i[create destroy]
    # The option words the shop has no entry for, counted (#99): it reads the database only.
    resources :option_words, only: :index
    # Every discount a person entered (#16): it reads the database and changes nothing.
    resources :discounts, only: :index
    resources :franchises, only: %i[index update] do
      # Main or side for every franchise the table shows, in one save
      # (#121): the app's directory only.
      patch :sorting, on: :collection, action: :sort
      member do
        patch :confirm
        post :merge
        # Creates the franchise's entry in the shop, in a job (#115).
        post :entry
        # The franchise is an entry of the shop the row names, and the link
        # to an entry the shop no longer has is forgotten: the app's
        # directory only.
        post :same
        post :unlink
      end
    end
    # The instructions the model gets for product descriptions (docs/AI.md,
    # "The description prompt"): a person words them. Saving asks no model
    # and writes no description again.
    resource :description_instructions, only: %i[show create] do
      post "reuse/:text_id", action: :reuse, as: :reuse
      post :built_in
    end
    # The settings (#76; docs/ENVIRONMENT.md). An owner switch is changed on
    # its confirmation page (GET), by that page's POST with the password.
    resources :settings, only: %i[index show update destroy], param: :key, constraints: { key: /[A-Z][A-Z0-9_]*/ } do
      collection do
        get :takeover
        post :takeover, action: :take_over
      end
      member do
        get :confirm
        post :review
        post :confirm, action: :commit
      end
    end
    resources :sync_runs, only: %i[index show create]
    # StoreMate's purchases export as a person uploads it, and which of its
    # warehouses count (#107; docs/SHOPIFY.md, "StoreMate's export").
    resources :storemate_uploads, only: %i[index show create destroy] do
      member { post :confirmation, action: :confirm }
    end
    resource :storemate_warehouses, only: :update
    # The readings of StoreMate's API, and which of the two is used (#21;
    # docs/SHOPIFY.md, "StoreMate over its API").
    resources :storemate_readings, only: %i[create show] do
      member do
        post :use
        post :leave
      end
    end
    resource :storemate_source, only: :update
    # The own units per variant, as the app counts them and as StoreMate says.
    resources :storemate_counts, only: :index
    resources :connected_apps, only: %i[index new create edit update destroy] do
      member { post :revoke }
    end
  end
end
