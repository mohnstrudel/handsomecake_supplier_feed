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

  # Supplementary feeds
  get "feed", to: "feeds#show", constraints: { format: /xml|json/ }, defaults: { format: :xml }

  namespace :admin do
    root to: "dashboard#show"

    get "login", to: "sessions#new"
    post "login", to: "sessions#create"
    delete "logout", to: "sessions#destroy"

    resources :products, only: %i[index show new create] do
      member do
        post :refetch
        post :reparse
        post :retry_images
        patch :review
      end
    end
    resources :sync_runs, only: %i[index show create]
  end
end
