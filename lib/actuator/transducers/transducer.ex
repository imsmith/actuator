defmodule Actuator.Transducers.Transducer do
  @moduledoc """
  A transducer: a name, an enabled flag, and the version it currently runs
  (`Actuator.Versions`). `source`, `entry_place` and `time_budget_ms` mirror
  the current version's content; `Actuator.Versions.deploy/1` writes them.
  `net/1` gives the parsed form.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "transducers" do
    field :name, :string
    field :source, :string
    field :entry_place, :string
    field :enabled, :boolean, default: true
    field :time_budget_ms, :integer, default: 60_000
    field :dedupe_window_s, :integer, default: 3600
    field :corroboration_n, :integer, default: 2
    field :current_version_id, :integer

    timestamps(type: :utc_datetime)
  end

  @name_format ~r/^[a-z0-9][a-z0-9-]*$/

  @doc """
  Validates name, source (parse + `ExCpn.validate/1`), that place types resolve
  against imported YANG modules (`Actuator.YangModules.resolve/1`), and that
  `entry_place` exists in the net. A blank `entry_place` defaults to the first
  place the net reads but never writes (see `entry_candidates/1`), so a source
  alone is enough to create a transducer.
  """
  @spec changeset(t, map) :: Ecto.Changeset.t()
  def changeset(transducer, attrs) do
    {changeset, _net} = review(transducer, attrs)
    changeset
  end

  @doc "Builds the changeset and returns the validated source net for inspection."
  @spec review(t, map) :: {Ecto.Changeset.t(), ExCpn.Net.t() | nil}
  def review(transducer, attrs) do
    transducer
    |> cast(attrs, [
      :name,
      :source,
      :entry_place,
      :enabled,
      :time_budget_ms,
      :dedupe_window_s,
      :corroboration_n
    ])
    |> validate_number(:dedupe_window_s, greater_than: 0)
    |> validate_number(:corroboration_n, greater_than_or_equal_to: 2)
    |> default_entry_place()
    |> validate_required([:name, :source, :entry_place, :time_budget_ms])
    |> validate_number(:time_budget_ms, greater_than: 0)
    |> validate_format(:name, @name_format,
      message: "must be lowercase letters, digits, and dashes"
    )
    |> validate_length(:name, max: 64)
    |> unique_constraint(:name)
    |> review_net()
  end

  @doc """
  Places the net consumes but never produces and does not seed with `init`,
  in source order: where a request can enter. A seeded place already has its
  token, so it is not an entry.

      iex> {:ok, net} = ExCpn.parse("cpn-spec 1.0\\nplace a -type m:n\\nplace b -type m:n\\ntransition t {\\n  in {a x}\\n  out {b $x}\\n}\\n")
      iex> Actuator.Transducers.Transducer.entry_candidates(net)
      ["a"]
  """
  @spec entry_candidates(ExCpn.Net.t()) :: [String.t()]
  def entry_candidates(%ExCpn.Net{transitions: ts, places: ps, init: init}) do
    produced = for t <- ts, a <- t.out, into: MapSet.new(), do: a.place
    consumed = for t <- ts, a <- t.in, into: MapSet.new(), do: a.place
    seeded = MapSet.new(Map.keys(init))
    for p <- ps, p.name in consumed, p.name not in produced, p.name not in seeded, do: p.name
  end

  @doc false
  def default_entry_place(changeset) do
    with nil <- get_field(changeset, :entry_place),
         source when is_binary(source) <- get_field(changeset, :source),
         {:ok, net} <- ExCpn.parse(source),
         [place | _] <- entry_candidates(net) do
      put_change(changeset, :entry_place, place)
    else
      _ -> changeset
    end
  end

  @doc "Parses the stored source. Raises if it does not parse; the changeset guarantees it does."
  @spec net(t) :: ExCpn.Net.t()
  def net(%__MODULE__{source: source}) do
    {:ok, net} = ExCpn.parse(source)
    net
  end

  @doc false
  def validate_net(changeset) do
    {changeset, _net} = review_net(changeset)
    changeset
  end

  @doc "`validate_net/1` that also returns the parsed net, `nil` when the source does not pass."
  @spec review_net(Ecto.Changeset.t()) :: {Ecto.Changeset.t(), ExCpn.Net.t() | nil}
  def review_net(changeset) do
    with source when is_binary(source) <- get_field(changeset, :source),
         {:ok, net} <- ExCpn.parse(source),
         {:ok, net} <- ExCpn.validate(net),
         [] <- Actuator.YangModules.resolve(net) do
      {validate_entry_place(changeset, net), net}
    else
      nil ->
        {changeset, nil}

      {:error, {line, msg}} ->
        {add_error(changeset, :source, "line #{line}: #{msg}"), nil}

      {:error, problems} ->
        {Enum.reduce(problems, changeset, &add_problem/2), nil}

      unresolved when is_list(unresolved) ->
        {Enum.reduce(unresolved, changeset, &add_error(&2, :source, &1)), nil}
    end
  end

  defp add_problem({:error, msg}, changeset), do: add_error(changeset, :source, msg)
  defp add_problem({:warning, _}, changeset), do: changeset

  defp validate_entry_place(changeset, net) do
    case get_field(changeset, :entry_place) do
      nil ->
        changeset

      place ->
        if ExCpn.Net.place(net, place),
          do: changeset,
          else: add_error(changeset, :entry_place, "is not a place in the net")
    end
  end
end
