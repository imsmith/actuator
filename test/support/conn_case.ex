defmodule ActuatorWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use ActuatorWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint ActuatorWeb.Endpoint

      use ActuatorWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn

      @doc "The connection carrying a caller credential as a bearer token."
      def authed(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)

      @doc "Journal rejections for a transducer, newest first."
      def rejected_entries(name) do
        import Ecto.Query

        Actuator.Repo.all(
          from e in Actuator.Journal.Entry,
            where: e.topic == "run.rejected" and e.transducer == ^name,
            order_by: [desc: e.id]
        )
      end

      import Phoenix.ConnTest
      import ActuatorWeb.ConnCase
    end
  end

  setup tags do
    Actuator.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
