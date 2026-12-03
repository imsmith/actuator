import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/actuator start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :actuator, ActuatorWeb.Endpoint, server: true
end

# The node's role (PRD NFR-04): ACTUATOR_ROLE wins; otherwise the release name
# decides (`actuator` is the runtime, `authoring` the authoring environment);
# otherwise the compiled default, `both`.
role =
  case {System.get_env("ACTUATOR_ROLE"), System.get_env("RELEASE_NAME")} do
    {"runtime", _} -> :runtime
    {"authoring", _} -> :authoring
    {"both", _} -> :both
    {nil, "actuator"} -> :runtime
    {nil, "authoring"} -> :authoring
    {nil, _} -> nil
    {other, _} -> raise "ACTUATOR_ROLE must be runtime, authoring or both, got #{inspect(other)}"
  end

if role, do: config(:actuator, role: role)

# The one place interface, port, and host are set. Every interface, and
# port 0 so the OS assigns one; Busybody.Client reads the bound port and
# registers it with the directory. PHX_HOST overrides the system hostname
# in generated URLs. Set PORT only to pin a port on purpose.
{:ok, hostname} = :inet.gethostname()

config :actuator, ActuatorWeb.Endpoint,
  url: [host: System.get_env("PHX_HOST") || to_string(hostname)],
  http: [ip: {0, 0, 0, 0}, port: String.to_integer(System.get_env("PORT", "0"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :actuator, ActuatorWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/actuator_web/router\.ex$"E,
        ~r"lib/actuator_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_path =
    System.get_env("DATABASE_PATH") ||
      raise """
      environment variable DATABASE_PATH is missing.
      For example: /var/lib/actuator/actuator.db
      """

  config :actuator, Actuator.Repo,
    database: database_path,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5")

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  config :actuator, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Stored credentials are locked under an Ed25519 key derived from this seed:
  # base64 of 32 random bytes. Lose it and every stored secret is unreadable.
  config :actuator, Actuator.Secrets,
    seed:
      System.get_env("ACTUATOR_SECRETS_SEED") ||
        raise("""
        environment variable ACTUATOR_SECRETS_SEED is missing.
        Generate one with: openssl rand -base64 32
        """)

  # Interface, port, and host come from the block above; nothing is pinned here.
  config :actuator, ActuatorWeb.Endpoint, secret_key_base: secret_key_base

  # The channel (PRD PR-19). ACTUATOR_CHANNEL_FILE is what the runtime writes and
  # a colocated authoring node reads; ACTUATOR_CHANNEL_PUBLIC_URL is the https
  # address the runtime announces when TLS terminates in front of it. An
  # authoring node reaching a remote instance sets ACTUATOR_CHANNEL_URL and the
  # secret name holding that instance's credential, ACTUATOR_CHANNEL_SECRET.
  config :actuator, Actuator.Channel,
    file: System.get_env("ACTUATOR_CHANNEL_FILE") || "/var/lib/actuator/channel",
    public_url: System.get_env("ACTUATOR_CHANNEL_PUBLIC_URL"),
    url: System.get_env("ACTUATOR_CHANNEL_URL"),
    credential_secret: System.get_env("ACTUATOR_CHANNEL_SECRET")

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :actuator, ActuatorWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :actuator, ActuatorWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :actuator, Actuator.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
