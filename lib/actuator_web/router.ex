defmodule ActuatorWeb.Router do
  @moduledoc """
  Routes.

    * `/t/:name` (POST), `/t/:name/jobs/:id` (GET) and `/t/openapi.json` (GET): the
      listener API
    * `/labels/:label`: the label decoder, on both roles
    * `/channel/*`: the deployment API, behind the channel credential
    * `/admin/*`: the admin UI; `/admin/authoring` and `/admin/deployments`
      are the authoring environment's, the rest the runtime's
    * `/author`: the authoring loop, a desire in, a transducer out (authoring)
    * `/dev/dashboard`: LiveDashboard in dev

  A route is served only on a node whose role includes it
  (`ActuatorWeb.Plugs.Role`).

  No authentication. Reaching the port is the credential; who may reach it is
  decided by the network in front of this service.
  """
  use ActuatorWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ActuatorWeb.Layouts, :root}
    plug :protect_from_forgery
    # style-src keeps 'unsafe-inline' for the style attributes LiveView and the
    # design-system components set; see ISSUES.md.
    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'"
    }
  end

  pipeline :authoring_node do
    plug ActuatorWeb.Plugs.Role, only: :authoring
  end

  pipeline :runtime_node do
    plug ActuatorWeb.Plugs.Role, only: :runtime
  end

  # The authoring environment's pages (PRD NFR-04: the `authoring` release).
  # Each role has its own live_session, so a live navigation across them is a
  # full request through the Role plug, and on_mount guards the mount itself.
  scope "/admin", ActuatorWeb do
    pipe_through [:browser, :authoring_node]

    live_session :authoring_pages, on_mount: {ActuatorWeb.Plugs.Role, :authoring} do
      live "/authoring", AuthoringLive, :index
      live "/authoring/import", ApiSpecLive.Form, :import
      live "/deployments", DeploymentsLive, :index
    end
  end

  # The buffer loop: say a desire, get a transducer (the `authoring` release).
  scope "/", ActuatorWeb do
    pipe_through [:browser, :authoring_node]

    live_session :author_page, on_mount: {ActuatorWeb.Plugs.Role, :authoring} do
      live "/author", AuthorLive, :index
    end
  end

  # The runtime's admin pages (the `actuator` release).
  scope "/admin", ActuatorWeb do
    pipe_through [:browser, :runtime_node]

    live_session :runtime_pages, on_mount: {ActuatorWeb.Plugs.Role, :runtime} do
      live "/transducers", TransducerLive.Index, :index
      live "/transducers/new", TransducerLive.Form, :new
      live "/transducers/:id", TransducerLive.Show, :show
      live "/transducers/:id/edit", TransducerLive.Form, :edit

      live "/runs", RunsLive.Index, :index
      live "/runs/:id", RunsLive.Show, :show

      live "/api_specs", ApiSpecLive.Index, :index
      live "/api_specs/new", ApiSpecLive.Form, :new
      live "/api_specs/:id", ApiSpecLive.Show, :show
      live "/api_specs/:id/edit", ApiSpecLive.Form, :edit
      get "/api_specs/:id/source", ApiSpecController, :source

      live "/yang_modules", YangModuleLive.Index, :index
      live "/yang_modules/new", YangModuleLive.Form, :new
      live "/yang_modules/:id", YangModuleLive.Show, :show
      live "/yang_modules/:id/edit", YangModuleLive.Form, :edit

      live "/listener", ListenerDocLive, :index
    end
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug ActuatorWeb.Plugs.Role, only: :runtime
  end

  scope "/t", ActuatorWeb do
    pipe_through :api

    get "/openapi.json", ListenerSpecController, :show
    get "/:name/jobs/:id", TransducerController, :job
    get "/:name/jobs/:id/journal", TransducerController, :journal
    get "/:name/detections/:id/journal", TransducerController, :detection_journal
    get "/:name/mttc", TransducerController, :mttc
  end

  # A detection or a confirmation needs a caller credential (PRD PR-02).
  scope "/t", ActuatorWeb do
    pipe_through [:api, ActuatorWeb.Plugs.CallerAuth, ActuatorWeb.Plugs.BodyLimit]

    post "/:name", TransducerController, :actuate
  end

  # The label decoder (PRD PR-06, D4) is served on both roles.
  scope "/labels", ActuatorWeb do
    pipe_through :accepts_json

    get "/:label", LabelController, :show
  end

  pipeline :accepts_json do
    plug :accepts, ["json"]
  end

  pipeline :channel do
    plug :accepts, ["json"]
    plug ActuatorWeb.Plugs.Role, only: :runtime
    plug ActuatorWeb.Plugs.ChannelAuth
  end

  # The deployment API (PRD PR-19), for an authoring environment holding the channel credential.
  scope "/channel", ActuatorWeb do
    pipe_through :channel

    post "/deploy", ChannelController, :deploy
    get "/journal", ChannelController, :journal
    get "/events", ChannelController, :events
    get "/events/stream", ChannelController, :stream_events
    get "/versions", ChannelController, :versions
  end

  scope "/", ActuatorWeb do
    pipe_through :browser

    get "/", PageController, :home
  end

  # Other scopes may use custom stacks.
  # scope "/api", ActuatorWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:actuator, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: ActuatorWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
