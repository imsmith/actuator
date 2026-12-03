import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :actuator, Actuator.Repo,
  database: Path.expand("../actuator_test#{System.get_env("MIX_TEST_PARTITION")}.db", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 5

config :actuator, Actuator.Authoring,
  catalog_path: Path.expand("../test/support/fixtures/catalog", __DIR__)

# Outbound API calls are stubbed with Req.Test.
config :actuator, req_options: [plug: {Req.Test, Actuator.Transducers.Action}]
config :actuator, channel_req_options: [plug: {Req.Test, Actuator.Channel.Client}]

# No queue workers: tests run jobs with Actuator.Jobs.work/0 inside the sandbox.
config :actuator, workers: 0

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :actuator, ActuatorWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "MzNXJ2RVD6QXzCGzpOJsH3Zy7Ukpyfx1HGLK2miX5JZ7BNRtnieAnPSE/JT5VncD",
  server: false

# In test we don't send emails
config :actuator, Actuator.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# A fixed, non-secret seed for locking stored credentials in tests.
config :actuator, Actuator.Secrets, seed: "dGVzdC1zZWVkLXRlc3Qtc2VlZC10ZXN0LXNlZWQtMTI="

config :actuator, Actuator.Channel,
  file: Path.expand("../tmp/test-channel", __DIR__),
  insecure: true,
  announce: false
