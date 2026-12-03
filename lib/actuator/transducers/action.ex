defmodule Actuator.Transducers.Action do
  @moduledoc """
  Turns a binding into an `ExCpn.Instance` action that performs the bound
  OpenAPI operation with Req.

  Request shape, from the consumed token (the first `in` variable's value):

    * `{param}` segments in the path are filled from token keys of the same name
    * remaining keys go in the query for GET, DELETE, HEAD, OPTIONS, and in the
      JSON body otherwise
    * the spec's secret, when it names one, is unlocked per call and sent as `Authorization`

  A 2xx response produces, for every out place, the token merged with
  `"status"` and `"response"` (the decoded body). Anything else is
  `{:error, {:http, status, body}}` or `{:error, {:transport, reason}}`.
  """

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Authoring.Template
  alias Actuator.Transducers.Binding
  alias ExCpn.Net.Transition

  @query_methods ~w(get delete head options)

  @doc "Builds the action for a binding whose `api_spec` is loaded."
  @spec build(Binding.t(), Transition.t()) :: ExCpn.Instance.action()
  def build(%Binding{api_spec: %ApiSpec{} = spec} = binding, %Transition{} = transition) do
    op =
      ApiSpec.operation(spec, binding.operation_id) ||
        raise ArgumentError, "unknown operation #{binding.operation_id}"

    in_var =
      case transition.in do
        [arc | _] -> arc.expr
        [] -> nil
      end

    out_places = Enum.map(transition.out, & &1.place)

    slots = Binding.slots_map(binding)

    fn _name, bound ->
      token = if in_var, do: Map.get(bound, in_var, %{}), else: %{}
      perform(spec, op, token, out_places, slots)
    end
  end

  @doc "Performs the operation with the whole token as the request. Public so it can be tested without an instance."
  @spec perform(ApiSpec.t(), ApiSpec.operation(), map, [String.t()]) ::
          {:ok, map} | {:error, term}
  def perform(%ApiSpec{} = spec, op, token, out_places),
    do: perform(spec, op, token, out_places, %{})

  @doc """
  Performs the operation. With a non-empty `slots` map the request is the
  operation's template filled from the token (PRD PR-03); a slot the token
  cannot fill is `{:error, {:unfilled, names}}` and nothing is sent.
  """
  @spec perform(ApiSpec.t(), ApiSpec.operation(), map, [String.t()], %{String.t() => String.t()}) ::
          {:ok, map} | {:error, term}
  def perform(%ApiSpec{} = spec, op, token, out_places, slots) when map_size(slots) > 0 do
    template = Template.from_operation(spec.name, ApiSpec.document(spec), op)

    case Template.fill(template, slots, token) do
      {:ok, %{path: path, query: query, body: body}} ->
        send_request(spec, op, token, out_places, path, query_or_body(op.method, query, body))

      {:error, names} ->
        {:error, {:unfilled, names}}
    end
  end

  def perform(%ApiSpec{} = spec, op, token, out_places, _slots) do
    {path, rest} = fill_path(op.path, token)
    send_request(spec, op, token, out_places, path, payload(op.method, rest))
  end

  defp query_or_body(method, query, body) when method in @query_methods,
    do: [params: Map.merge(query, body || %{})]

  defp query_or_body(_method, query, body), do: [params: query, json: body || %{}]

  defp send_request(spec, op, token, out_places, path, payload) do
    with {:ok, headers} <- auth(spec) do
      send_request(spec, op, token, out_places, path, payload, headers)
    end
  end

  defp send_request(spec, op, token, out_places, path, payload, headers) do
    method = String.to_existing_atom(op.method)

    req =
      [method: method, url: (spec.base_url || "") <> path, headers: headers, retry: false]
      |> Keyword.merge(payload)
      |> Keyword.merge(Application.get_env(:actuator, :req_options, []))
      |> Req.new()

    case Req.request(req) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        produced = Map.merge(token, %{"status" => status, "response" => body})
        {:ok, Map.new(out_places, &{&1, produced})}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http, status, body}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  defp fill_path(path, token) do
    Regex.scan(~r/\{([^}]+)\}/, path)
    |> Enum.reduce({path, token}, fn [whole, key], {p, t} ->
      {String.replace(p, whole, to_string(Map.get(t, key, ""))), Map.delete(t, key)}
    end)
  end

  defp payload(method, rest) when method in @query_methods, do: [params: rest]
  defp payload(_method, rest), do: [json: rest]

  # The credential is resolved per call and never stored on the spec (PRD PR-15).
  defp auth(%ApiSpec{secret_name: nil}), do: {:ok, []}
  defp auth(%ApiSpec{secret_name: ""}), do: {:ok, []}

  defp auth(%ApiSpec{secret_name: name}) do
    case Actuator.Secrets.fetch(name) do
      {:ok, value} -> {:ok, [authorization: value]}
      {:error, reason} -> {:error, {:secret, name, reason}}
    end
  end
end
