# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :actuator,
  ecto_repos: [Actuator.Repo],
  generators: [timestamp_type: :utc_datetime],
  # Queue workers running transducer jobs.
  workers: 4

# Configure the endpoint
# No `url:` or `http:` here: host, interface, and port are set once, in config/runtime.exs.
# The one size limit for every file an admin page takes: a spec, a data model, a net.
# Cloud providers' OpenAPI documents and vendor YANG trees both run to tens of megabytes.
config :actuator, upload_limit: 64_000_000

# A detection body is small (PRD NFR-02); the queue is bounded so a flood answers 503, not an OOM.
config :actuator, listener_body_limit: 1_000_000, queue_capacity: 1000

# Which deployable this node is: :runtime, :authoring or :both (dev and test). See Actuator.role/0.
config :actuator, role: :both

config :actuator, Actuator.Authoring,
  catalog_path: Path.expand("../catalog", __DIR__),
  artifacts_path: Path.expand("../artifacts", __DIR__)

config :actuator, ActuatorWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: ActuatorWeb.ErrorHTML, json: ActuatorWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Actuator.PubSub,
  live_view: [signing_salt: "705wRZHF"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :actuator, Actuator.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  actuator: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  actuator: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
