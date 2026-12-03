defmodule Actuator.Transducers.Action do
  @moduledoc """
  Turns a binding into an `ExCpn.Instance` action that performs the bound
  OpenAPI operation with Req.

  Request shape, from the consumed token (the first `in` variable's value):

    * with slot bindings, the operation's template is filled from the token (PRD PR-03)
    * without, `{param}` segments in the path are filled from token keys of the
      same name and the remaining keys go in the query for GET, DELETE, HEAD,
      OPTIONS, and in the JSON body otherwise
    * the spec's secret, when it names one, is unlocked per call and sent as `Authorization`

  A `tighten` or `relax` binding first fires its snapshot operation with the
  same token and records the response as the action's before-state
  (`Actuator.Jobs.Snapshot`), then sends the change (PRD PR-04). Every call
  is bounded by the binding's `timeout_ms`.

  A 2xx response produces, for every out place, the token merged with
  `"status"` and `"response"` (the decoded body). Anything else is
  `{:error, {:http, status, body}}`, `{:error, {:transport, reason}}`,
  `{:error, {:secret, name, reason}}`, `{:error, {:unfilled, slots}}` or
  `{:error, {:snapshot, reason}}`.
  """

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Authoring.Template
  alias Actuator.Jobs.Snapshot
  alias Actuator.Journal
  alias Actuator.Transducers.Binding
  alias ExCpn.Net.Transition

  @query_methods ~w(get delete head options)

  @type context :: %{
          optional(:job_id) => integer,
          optional(:transducer) => String.t(),
          optional(:label) => String.t()
        }

  @doc "Builds the action for a binding whose `api_spec` is loaded. `context` carries the job id for snapshots and the version's policy label for scope."
  @spec build(Binding.t(), Transition.t(), context) :: ExCpn.Instance.action()
  def build(
        %Binding{api_spec: %ApiSpec{} = spec} = binding,
        %Transition{} = transition,
        context \\ %{}
      ) do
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

    opts = [
      timeout_ms: binding.timeout_ms,
      label: context[:label],
      gate: gate_opts(binding, context),
      snapshot: snapshot_opts(binding, spec, context),
      journal: %{
        job_id: context[:job_id],
        transducer: context[:transducer],
        transition: binding.transition
      }
    ]

    fn _name, bound ->
      token = if in_var, do: Map.get(bound, in_var, %{}), else: %{}
      perform(spec, op, token, out_places, slots, opts)
    end
  end

  defp snapshot_opts(%Binding{effect: effect, snapshot_operation_id: id} = b, spec, context)
       when effect in ["tighten", "relax"] and is_binary(id) do
    %{
      operation:
        ApiSpec.operation(spec, id) || raise(ArgumentError, "unknown snapshot operation #{id}"),
      job_id: context[:job_id],
      transition: b.transition,
      api_spec_id: spec.id,
      operation_id: b.operation_id,
      slots: b.slots,
      timeout_ms: b.timeout_ms
    }
  end

  defp snapshot_opts(_binding, _spec, _context), do: nil

  # A relax is always gated (PRD PR-08); without a run deadline it fails closed.
  defp gate_opts(%Binding{effect: "relax", transition: transition}, context),
    do: %{job_id: context[:job_id], deadline: context[:deadline], transition: transition}

  defp gate_opts(_binding, _context), do: nil

  @doc "Performs the operation with the whole token as the request. Public so it can be tested without an instance."
  @spec perform(ApiSpec.t(), ApiSpec.operation(), map, [String.t()]) ::
          {:ok, map} | {:error, term}
  def perform(%ApiSpec{} = spec, op, token, out_places),
    do: perform(spec, op, token, out_places, %{}, [])

  @doc "Performs the operation through its template when `slots` is non-empty."
  @spec perform(ApiSpec.t(), ApiSpec.operation(), map, [String.t()], %{String.t() => String.t()}) ::
          {:ok, map} | {:error, term}
  def perform(%ApiSpec{} = spec, op, token, out_places, slots),
    do: perform(spec, op, token, out_places, slots, [])

  @doc """
  Performs the operation. Options: `:timeout_ms` (default 10_000),
  `:snapshot` (a map as `build/3` makes; the snapshot is taken and recorded
  before the change is sent, and a snapshot failure is `{:error, {:snapshot, reason}}`)
  and `:label` (the policy label the snapshot must carry, PRD PR-06; a target
  without it is `{:error, {:scope, label}}` and nothing is sent).
  """
  @spec perform(
          ApiSpec.t(),
          ApiSpec.operation(),
          map,
          [String.t()],
          %{String.t() => String.t()},
          keyword
        ) ::
          {:ok, map} | {:error, term}
  def perform(%ApiSpec{} = spec, op, token, out_places, slots, opts) do
    journal = opts[:journal]

    with {:ok, snapshot} <- take_snapshot(spec, token, slots, opts[:snapshot], journal),
         :ok <- in_scope(snapshot, opts[:label], journal),
         {:ok, snapshot} <- gate(snapshot, opts, spec, token, slots, journal),
         {:ok, path, payload} <- shape(spec, op, token, slots) do
      case send_request(
             spec,
             token,
             out_places,
             op.method,
             path,
             payload,
             opts[:timeout_ms] || 10_000,
             journal
           ) do
        # A 4xx is a definite refusal: the change is not in effect and is not
        # set back, though its before-state stays on record. A 5xx or a
        # transport failure may have landed, so that snapshot is set back too.
        {:error, {:http, status, _}} = refused when status in 400..499 ->
          if snapshot, do: Snapshot.refuse(snapshot)
          refused

        other ->
          other
      end
    end
  end

  @doc """
  Sends one already-filled request and returns the status and decoded body.
  Used by reversal, which fills the template itself.
  """
  @spec request(ApiSpec.t(), String.t(), Template.request(), keyword) ::
          {:ok, non_neg_integer, term} | {:error, term}
  def request(%ApiSpec{} = spec, method, %{path: path, query: query, body: body}, opts) do
    with {:ok, headers} <- auth(spec) do
      do_request(
        spec,
        method,
        path,
        query_or_body(method, query, body),
        headers,
        opts[:timeout_ms] || 10_000,
        opts[:journal]
      )
    end
  end

  # A relax (PRD PR-08) waits for corroboration and approval before the change
  # is sent. An expired wait sends nothing, so its snapshot is not set back.
  # After a wait the target may have moved: the snapshot is taken again and
  # the scope re-checked; the stale one is kept for the record, not set back.
  defp gate(snapshot, opts, spec, token, slots, journal) do
    case opts[:gate] do
      nil ->
        {:ok, snapshot}

      %{deadline: nil} ->
        if snapshot, do: Snapshot.refuse(snapshot)
        {:error, {:gate, :no_deadline}}

      %{job_id: job_id, deadline: deadline, transition: transition} ->
        case Actuator.Jobs.Gate.await(job_id, deadline, transition) do
          :ok ->
            if snapshot, do: Snapshot.refuse(snapshot)

            with {:ok, fresh} <- take_snapshot(spec, token, slots, opts[:snapshot], journal),
                 :ok <- in_scope(fresh, opts[:label], journal) do
              {:ok, fresh}
            end

          {:error, {:gate, :expired, counts}} ->
            if snapshot, do: Snapshot.refuse(snapshot)
            {:error, {:gate, :expired, counts}}
        end
    end
  end

  # Scope at the edge (PRD PR-06): a target that does not carry the label is
  # refused like a 4xx would be: nothing changed, nothing to set back.
  defp in_scope(nil, _label, _journal), do: :ok
  defp in_scope(_snapshot, nil, _journal), do: :ok

  defp in_scope(%Snapshot{} = snapshot, label, journal) do
    if Actuator.Transducers.Scope.carries?(snapshot.before, label) do
      :ok
    else
      Snapshot.refuse(snapshot)
      journal(journal, "action.refused", %{"reason" => "scope", "label" => label})
      {:error, {:scope, label}}
    end
  end

  # ponytail: one snapshot per action, taken inside the action; a visible snapshot transition when the net generator grows beyond a chain
  defp take_snapshot(_spec, _token, _slots, nil, _journal), do: {:ok, nil}

  defp take_snapshot(spec, token, slots, %{operation: snap_op} = snap, journal) do
    template = Template.from_operation(spec.name, ApiSpec.document(spec), snap_op)

    with {:ok, req} <- fill(template, slots, token),
         {:ok, status, body} when status in 200..299 <-
           request(spec, snap_op.method, req, timeout_ms: snap.timeout_ms, journal: journal),
         {:ok, snapshot} <-
           Snapshot.record(%{
             job_id: snap.job_id,
             transition: snap.transition,
             api_spec_id: snap.api_spec_id,
             operation_id: snap.operation_id,
             slots: snap.slots,
             timeout_ms: snap.timeout_ms,
             token: token,
             before: if(is_map(body), do: body, else: %{"value" => body})
           }),
         :ok <- journal(journal, "action.snapshot", %{"before" => snapshot.before}) do
      {:ok, snapshot}
    else
      {:ok, status, body} -> {:error, {:snapshot, {:http, status, body}}}
      {:error, %Ecto.Changeset{} = cs} -> {:error, {:snapshot, {:record, inspect(cs.errors)}}}
      {:error, reason} -> {:error, {:snapshot, reason}}
    end
  end

  defp fill(template, slots, token) do
    case Template.fill(template, slots, token) do
      {:ok, req} -> {:ok, req}
      {:error, names} -> {:error, {:unfilled, names}}
    end
  end

  defp shape(spec, op, token, slots) when map_size(slots) > 0 do
    template = Template.from_operation(spec.name, ApiSpec.document(spec), op)

    with {:ok, %{path: path, query: query, body: body}} <- fill(template, slots, token) do
      {:ok, path, query_or_body(op.method, query, body)}
    end
  end

  defp shape(_spec, op, token, _slots) do
    {path, rest} = fill_path(op.path, token)
    {:ok, path, payload(op.method, rest)}
  end

  defp query_or_body(method, query, body) when method in @query_methods,
    do: [params: Map.merge(query, body || %{})]

  defp query_or_body(_method, query, body), do: [params: query, json: body || %{}]

  defp send_request(spec, token, out_places, method, path, payload, timeout_ms, journal) do
    with {:ok, headers} <- auth(spec),
         {:ok, status, body} <-
           do_request(spec, method, path, payload, headers, timeout_ms, journal) do
      if status in 200..299 do
        produced = Map.merge(token, %{"status" => status, "response" => body})
        {:ok, Map.new(out_places, &{&1, produced})}
      else
        {:error, {:http, status, body}}
      end
    end
  end

  # Every request and its outcome are journaled around the send; headers never are (PRD PR-09).
  defp do_request(spec, method, path, payload, headers, timeout_ms, journal) do
    with :ok <- journal(journal, "action.request", request_data(method, path, payload)) do
      case do_request(spec, method, path, payload, headers, timeout_ms) do
        {:ok, status, body} = ok ->
          with :ok <- journal(journal, "action.response", %{"status" => status, "body" => body}),
               do: ok

        {:error, reason} = err ->
          with :ok <- journal(journal, "action.failed", %{"reason" => inspect(reason)}), do: err
      end
    end
  end

  defp request_data(method, path, payload) do
    %{
      "method" => method,
      "path" => path,
      "query" => Keyword.get(payload, :params, %{}),
      "body" => Keyword.get(payload, :json)
    }
  end

  defp journal(nil, _topic, _data), do: :ok

  defp journal(%{job_id: job_id, transition: transition} = ctx, topic, data) do
    Journal.record!(%{
      topic: topic,
      job_id: job_id,
      transducer: ctx[:transducer],
      data:
        data
        |> Map.merge(%{"transition" => transition, "reversal" => ctx[:reversal] == true})
        |> then(&if(ctx[:restoration], do: Map.put(&1, "restoration", true), else: &1))
    })

    :ok
  rescue
    e in Journal.WriteError -> {:error, {:journal, Exception.message(e)}}
  end

  defp do_request(spec, method, path, payload, headers, timeout_ms) do
    req =
      [
        method: String.to_existing_atom(method),
        url: (spec.base_url || "") <> path,
        headers: headers,
        retry: false,
        receive_timeout: timeout_ms
      ]
      |> Keyword.merge(payload)
      |> Keyword.merge(Application.get_env(:actuator, :req_options, []))
      |> Req.new()

    case Req.request(req) do
      {:ok, %Req.Response{status: status, body: body}} -> {:ok, status, body}
      {:error, reason} -> {:error, {:transport, reason}}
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
