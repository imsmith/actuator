defmodule ActuatorWeb.AuthoringLive do
  @moduledoc """
  A policy workbench with a simulation console and editable YANG and CPN projections. Accepting a clean
  projection creates the transducer, its data model and its bindings.
  """
  use ActuatorWeb, :live_view

  alias Actuator.Channel.EventStream
  alias ActuatorWeb.AuthorLive
  alias Actuator.Authoring.{Formal, Loop, Record, Policy}
  alias Actuator.Authoring.{Catalog, Composer, Session, Simulate, Workbench}

  @external_resource "demo/pve-quarantine.md"
  @pve_quarantine File.read!(@external_resource)

  @views %{
    "caller" => [{"repl", "REPL"}, {"api", "Served API"}, {"telemetry", "Telemetry"}],
    "author" => [{"code", "Code"}, {"policy", "Policy"}],
    "client" => [{"model", "Data model"}, {"remote", "Remote API"}, {"calls", "Calls"}],
    "action" => [
      {"graph", "Graph"},
      {"text", "Text"},
      {"workflow", "Workflow"},
      {"flow", "Sankey"}
    ]
  }

  defp pane_tabs(assigns) do
    assigns = assign(assigns, :views, assigns[:choices] || Map.fetch!(@views, assigns.pane))

    ~H"""
    <header class="pane-tabs">
      <div role="group" aria-label={@label}>
        <button
          :for={{key, label} <- @views}
          type="button"
          id={"view-#{key}"}
          aria-pressed={to_string(@active == key)}
          phx-click="view"
          phx-value-pane={@pane}
          phx-value-view={key}
        >
          <span :if={key == "repl"} class="prompt-glyph">›_</span>{label}
        </button>
      </div>
      <span class="pane-meta">{@meta}</span>
    </header>
    """
  end

  @starting_document """
  # Lights

  When the SOC says a lamp should change, set it.

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```action set
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```

  ```scenarios
  every-action-fires
  ```
  """

  @two_lamps """
  # Two lamps

  Set both lamps to the requested state. If the second refuses, restore the first.

  ```trigger
  device: device-id
  other: device-id
  state: lamp-state
  ```

  ```action first
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```

  ```action second
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $other
  ```

  ```scenarios
  every-action-fires
  ```
  """

  @impl true
  def mount(params, _session, socket) do
    catalog = Catalog.load(Catalog.default_path()) |> Catalog.with_stored()

    params =
      case params do
        %{"label" => label, "revision" => revision}
        when is_binary(label) and is_binary(revision) ->
          with {number, ""} when number in 1..9_223_372_036_854_775_807 <- Integer.parse(revision),
               %{} = v <- Actuator.Versions.by_revision(label, number) do
            %{"version" => to_string(v.id)}
          else
            _ -> %{"version" => ""}
          end

        other ->
          other
      end

    case params do
      %{"version" => id} when is_binary(id) ->
        case Actuator.Authoring.Revision.open(id, catalog) do
          {:ok, revision} ->
            studio(socket, %{}, catalog, revision)

          :error ->
            {:ok,
             socket
             |> put_flash(:error, "This version has no recoverable workbench document.")
             |> redirect(to: ~p"/admin/deployments")}
        end

      _ ->
        studio(socket, params, catalog, nil)
    end
  end

  defp studio(socket, params, catalog, revision) do
    loop =
      cond do
        revision && revision.version.author_record ->
          {:ok, record, notes} = Record.decode(revision.version.author_record)
          open_loop(%{record | name: record.name || revision.name}, notes, catalog)

        params["demo"] == "home" or params["mode"] == "author" ->
          {record, notes} = AuthorLive.record(params)
          open_loop(%{record | name: record.name || "untitled"}, notes, catalog)

        true ->
          nil
      end

    demo = params["demo"] == "two-lamps"
    building = is_nil(loop) and (Map.has_key?(params, "spec") || revision != nil)

    {spec, op} =
      if revision && !loop do
        case Actuator.Authoring.Document.parse(revision.source).actions do
          [%{source: {:fire, spec, op}} | _] -> {spec, op}
          _ -> {nil, nil}
        end
      else
        {params["spec"], params["op"]}
      end

    material = Composer.operation(catalog, spec, op)

    socket =
      socket
      |> assign(loop: loop, tabs: %{}, say_form: to_form(%{"text" => ""}, as: :desire))
      |> assign(revision: revision, building: building, material: material, compose_error: nil)
      |> assign(:page_title, "Authoring")
      |> assign(:catalog, catalog)
      |> assign(
        :source,
        cond do
          loop -> Record.encode(loop.record)
          revision -> revision.source
          building -> ""
          params["demo"] == "pve-quarantine" -> @pve_quarantine
          demo -> @two_lamps
          true -> @starting_document
        end
      )
      |> assign(prompt_id: 0, command: nil, console: to_form(%{"line" => ""}, as: :console))
      |> stream(:history, [])
      |> stream(:events, [])
      |> assign(
        views: %{
          "caller" => if(revision, do: "telemetry", else: "repl"),
          "author" =>
            cond do
              loop -> "transcript"
              params["demo"] == "pve-quarantine" -> "rule"
              true -> "code"
            end,
          "client" => "model",
          "action" => "graph"
        },
        selected: nil,
        telemetry_name: nil,
        telemetry_status: "",
        event_ids: [],
        warehouse_result: nil,
        event_feed: nil
      )
      |> assign(:fail, "none")
      |> assign(:principals, Enum.map(Actuator.Principals.list(), & &1.name))
      |> assign(
        :accept,
        to_form(
          %{
            "name" =>
              cond do
                revision -> revision.name
                loop -> loop.record.name
                true -> ""
              end,
            "author" => "",
            "artifacts_dir" => if(revision || loop, do: "", else: default_artifacts_dir())
          },
          as: :accept
        )
      )
      |> evaluate()

    {:ok, assign(socket, :initial_source, socket.assigns.source)}
  end

  defp open_loop(record, notes, catalog) do
    Enum.reduce(notes, Loop.new(record, catalog), &Loop.bus(&2, "author.tcl", &1))
  end

  defp sync_loop(socket) do
    loop = socket.assigns.loop
    accept = to_form(Map.put(socket.assigns.accept.params, "name", loop.record.name), as: :accept)

    socket
    |> assign(source: Record.encode(loop.record), catalog: loop.catalog, accept: accept)
    |> evaluate()
  end

  defp author_tabs(nil), do: @views["author"] ++ [{"records", "CommonRule"}, {"rule", "Anemos"}]

  defp author_tabs(_),
    do: [{"transcript", "Policy"}, {"records", "CommonRule"}, {"rule", "Anemos"}]

  @impl true
  def handle_event(
        "modality",
        %{"ref" => ref, "mode" => mode},
        %{assigns: %{loop: %Loop{}}} = socket
      ) do
    {:noreply, socket |> AuthorLive.step(&Loop.modality(&1, ref, mode)) |> sync_loop()}
  end

  def handle_event("say", %{"desire" => %{"text" => text}}, %{assigns: %{loop: %Loop{}}} = socket) do
    {:noreply,
     socket
     |> AuthorLive.step(&Loop.say(&1, text))
     |> sync_loop()
     |> update(:prompt_id, &(&1 + 1))}
  end

  def handle_event(
        "edit",
        %{"buffer" => key, "text" => text} = params,
        %{assigns: %{loop: %Loop{} = loop}} = socket
      ) do
    if key in ["rule", "transcript", "inbound-spec", "cpn", "model:" <> loop.record.name] do
      {:noreply,
       socket
       |> AuthorLive.step(&Loop.edited(&1, key, text),
         except: key,
         seq: params["seq"],
         sent: text
       )
       |> sync_loop()}
    else
      {:noreply, socket}
    end
  end

  def handle_event(event, _, %{assigns: %{loop: %Loop{}}} = socket)
      when event in ~w(evaluate edit-intent edit-step move-step compose derive-net model-edit) do
    {:noreply, socket}
  end

  def handle_event("view", %{"pane" => pane, "view" => view}, socket) do
    choices =
      if pane == "author", do: author_tabs(socket.assigns.loop), else: Map.get(@views, pane, [])

    if List.keymember?(choices, view, 0) do
      socket = update(socket, :views, &Map.put(&1, pane, view))
      {:noreply, sync_feed(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("warehouse-run", %{"case" => choice}, socket)
      when choice in ["locked", "available"] do
    if warehouse_enabled?(
         socket.assigns.revision,
         socket.assigns.source,
         endpoint_name(socket.assigns)
       ) and socket.assigns.warehouse_result != :running do
      run = Application.fetch_env!(:actuator, :warehouse_caller)

      {:noreply,
       socket
       |> assign(warehouse_result: :running)
       |> start_async(:warehouse, fn -> run.(choice) end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("refresh-runs", _, socket),
    do: {:noreply, socket |> close_feed() |> sync_feed()}

  def handle_event("inspect-action", %{"step" => name}, socket) do
    {:noreply,
     socket |> assign(:selected, name) |> update(:views, &Map.put(&1, "action", "graph"))}
  end

  def handle_event("select-step", %{"step" => name}, socket) do
    {:noreply, assign(socket, :selected, name)}
  end

  def handle_event("edit-intent", %{"intent" => %{"text" => text}}, socket) do
    case Workbench.intent(socket.assigns.source, text) do
      {:ok, source} -> {:noreply, update_policy(socket, source)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, reason)}
    end
  end

  def handle_event("edit-step", %{"step" => %{"name" => name, "body" => body}}, socket) do
    case Workbench.edit_step(socket.assigns.source, name, body) do
      {:ok, source} -> {:noreply, update_policy(socket, source)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, reason)}
    end
  end

  def handle_event("choose-operation", %{"pick" => p}, socket) do
    a = socket.assigns
    id = if p["spec"] == a.material.spec, do: p["operation"]

    {:noreply,
     assign(socket, material: Composer.operation(a.catalog, p["spec"], id), compose_error: nil)}
  end

  def handle_event("compose", %{"build" => params}, socket) do
    a = socket.assigns

    policy =
      if a.source == "", do: String.trim(params["policy"] || ""), else: a.accept[:name].value

    if a.material.template && is_binary(policy) && Regex.match?(~r/^[a-z][a-z0-9-]*$/, policy) do
      case Composer.add(a.source, a.material, Map.put(params, "policy", policy)) do
        {:ok, source} ->
          form = to_form(Map.put(a.accept.params, "name", policy), as: :accept)

          {:noreply,
           socket
           |> assign(source: source, accept: form, compose_error: nil)
           |> update(:views, &Map.put(&1, "caller", "api"))
           |> evaluate()}

        {:error, message} ->
          {:noreply, assign(socket, :compose_error, message)}
      end
    else
      {:noreply,
       assign(
         socket,
         :compose_error,
         "Use a policy name starting with a lowercase letter, followed by letters, digits or dashes."
       )}
    end
  end

  def handle_event("draft-fields", %{"accept" => fields}, socket) do
    {:noreply, socket |> assign(:accept, to_form(fields, as: :accept)) |> sync_feed()}
  end

  def handle_event("try-trigger", %{"trial" => %{"body" => body}}, socket) do
    p = socket.assigns.projection

    result =
      with true <- p.net != nil and blockers(p) == [],
           {:ok, token} <- Jason.decode(body),
           :ok <- Actuator.DataModel.validate(p.yang_source, token) do
        {:ok, Simulate.run(p.net, p.templates, token)}
      else
        false -> {:error, "Resolve the policy diagnostics first."}
        {:error, %Jason.DecodeError{}} -> {:error, "Enter a JSON object."}
        {:error, errors} -> {:error, Enum.map_join(errors, " · ", &"#{&1.field} #{&1.message}")}
      end

    {:noreply,
     assign(socket, fail: "none", trial: to_form(%{"body" => body}, as: :trial), result: result)}
  end

  def handle_event("evaluate", %{"source" => source}, socket) do
    {:noreply, socket |> assign(:source, source) |> evaluate()}
  end

  def handle_event("repl", %{"cmd" => cmd}, socket),
    do: handle_event("repl", %{"console" => %{"line" => cmd}}, socket)

  def handle_event("model-edit", %{"model" => %{"kind" => kind, "text" => text}}, socket) do
    a = socket.assigns

    result =
      case kind do
        "yang" -> Workbench.apply_yang(a.source, a.projection, text, a.catalog)
        "anemos" -> Formal.apply_rule(a.projection, endpoint_name(a), text, a.catalog)
        "net" -> Workbench.apply_net(a.source, text, a.catalog)
        _ -> {:error, "Unknown model."}
      end

    case result do
      {:ok, source} ->
        {:noreply, update_policy(socket, source)}

      {:error, error} ->
        {:noreply, assign(socket, model_error: {kind, error}, pending: {kind, text})}
    end
  end

  def handle_event("reset-model", _, socket),
    do: {:noreply, assign(socket, model_error: nil, pending: nil)}

  def handle_event("derive-net", _, socket),
    do: {:noreply, update_policy(socket, Workbench.reset_net(socket.assigns.source))}

  def handle_event("move-step", %{"step" => name, "direction" => direction}, socket) do
    shift = if direction == "left", do: -1, else: 1
    {:noreply, apply_change(socket, Workbench.move(socket.assigns.source, name, shift))}
  end

  def handle_event("repl", %{"console" => %{"line" => line}}, socket) do
    line = String.trim(line)
    a = socket.assigns
    p = a.projection
    socket = assign(socket, :command, line)

    socket =
      case String.split(line, ~r/\s+/, parts: 2) do
        ["run"] ->
          run_command(socket, Jason.encode!(p.sample))

        ["run", body] ->
          run_command(socket, body)

        ["fail", action] ->
          if p.dry_run && p.dry_run.nominal && action in change_actions(p) do
            socket |> assign(fail: action, result: nil) |> log_reply(run_text(preview(p, action)))
          else
            log_reply(socket, "Choose a change: " <> Enum.join(change_actions(p), ", "))
          end

        ["/t/" <> _] when not is_nil(a.loop) ->
          socket
          |> AuthorLive.step(&Loop.prompt(&1, "api", line))
          |> sync_loop()
          |> log_reply("Updated endpoint")

        ["rename", _] when not is_nil(a.loop) ->
          log_reply(socket, "Edit the heard line or the Anemos rule to change a binding.")

        ["rename", args] ->
          case String.split(args) do
            [old, new] -> apply_change(socket, Workbench.rename(a.source, p, old, new))
            _ -> log_reply(socket, "rename OLD NEW")
          end

        ["fields"] ->
          log_reply(socket, Jason.encode!(p.sample, pretty: true))

        ["steps"] ->
          log_reply(
            socket,
            Enum.map_join(p.templates, " → ", fn {action, _, _, _} -> action.name end)
          )

        ["clear"] ->
          stream(socket, :history, [], reset: true)

        [cmd | _]
        when not is_nil(a.loop) and cmd in ~w(target import field drop transition guard) ->
          pane = if cmd in ~w(transition guard), do: "action", else: "api"
          socket = socket |> AuthorLive.step(&Loop.prompt(&1, pane, line)) |> sync_loop()

          log_reply(
            socket,
            case socket.assigns.loop.bus do
              [msg | _] -> msg.text
              [] -> "Updated"
            end
          )

        ["help"] when not is_nil(a.loop) ->
          log_reply(
            socket,
            "target SPEC · import MODULE · field NAME TYPE · drop NAME · transition NAME · guard STEP {EXPR} · run · fail STEP · fields · steps"
          )

        _ ->
          log_reply(socket, "run [JSON] · fail STEP · rename OLD NEW · fields · steps · clear")
      end

    {:noreply, socket |> update(:prompt_id, &(&1 + 1)) |> assign(:command, nil)}
  end

  def handle_event("dry_run", %{"dry_run" => %{"fail" => fail}}, socket),
    do: {:noreply, assign(socket, fail: fail, result: nil)}

  def handle_event("reload", _, %{assigns: %{loop: %Loop{}}} = socket) do
    catalog = Catalog.load(socket.assigns.catalog.path) |> Catalog.with_stored()
    {:noreply, socket |> AuthorLive.step(&Loop.derive(%{&1 | catalog: catalog})) |> sync_loop()}
  end

  def handle_event("reload", _params, socket) do
    catalog = Catalog.load(socket.assigns.catalog.path) |> Catalog.with_stored()
    material = socket.assigns.material

    {:noreply,
     socket
     |> assign(:catalog, catalog)
     |> assign(
       :material,
       Composer.operation(
         catalog,
         material.spec,
         material.template && material.template.operation
       )
     )
     |> evaluate()}
  end

  def handle_event("accept", %{"accept" => %{"name" => name} = accept}, socket) do
    author = accept["author"] || List.first(socket.assigns.principals) || "system"
    dir = accept["artifacts_dir"] |> to_string() |> String.trim()
    opts = [author: author] ++ if(dir == "", do: [], else: [artifacts_dir: Path.join(dir, name)])

    opts = Keyword.put(opts, :revision, socket.assigns.revision != nil)

    opts =
      if socket.assigns.loop,
        do: Keyword.put(opts, :extra, Loop.extra(socket.assigns.loop)),
        else: Keyword.put(opts, :extra, Formal.project(socket.assigns.projection, name) || %{})

    result =
      if socket.assigns.loop && name != socket.assigns.loop.record.name do
        {:error, ["The package name must match the Anemos rule."]}
      else
        Session.accept(socket.assigns.projection, name, socket.assigns.catalog, opts)
      end

    case result do
      {:ok, version} ->
        {:noreply,
         socket
         |> put_flash(:info, "Accepted #{name} as draft version #{version.number}.")
         |> push_navigate(to: ~p"/admin/deployments")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, first_error(changeset))}

      {:error, [first | _]} ->
        {:noreply, put_flash(socket, :error, first)}
    end
  end

  defp first_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp evaluate(socket) do
    projection =
      if socket.assigns.loop,
        do: socket.assigns.loop.projection,
        else: Session.evaluate(socket.assigns.source, socket.assigns.catalog)

    fail = socket.assigns.fail

    assign(socket,
      trial: to_form(%{"body" => Jason.encode!(projection.sample, pretty: true)}, as: :trial),
      result: nil,
      projection: projection,
      model_error: nil,
      pending: nil,
      fail: if(fail in change_actions(projection), do: fail, else: "none")
    )
    |> sync_feed()
  end

  @impl true
  def render(assigns) do
    p = assigns.projection
    endpoint = endpoint_name(assigns)

    selected =
      Enum.find(p.templates, fn {action, _, _, _} -> action.name == assigns.selected end) ||
        List.first(p.templates)

    step_name = if selected, do: elem(selected, 0).name
    remote_names = for {_, t, _, _} <- p.templates, t != nil, do: t.spec
    remotes = Enum.uniq(remote_names) |> Enum.map(&{&1, assigns.catalog.specs[&1]})

    contract_doc =
      if p.net && blockers(p) == [] && Regex.match?(~r/^[a-z0-9][a-z0-9-]*$/, endpoint) do
        Actuator.Transducers.ListenerSpec.draft(endpoint, p.net_source, p.yang_source, p.sample)
      end

    contract = contract_doc && Jason.encode!(contract_doc, pretty: true)

    assigns =
      assign(assigns,
        pick:
          to_form(
            %{
              "spec" => assigns.material.spec,
              "operation" => assigns.material.template && assigns.material.template.operation
            },
            as: :pick
          ),
        selected_step: step_name,
        remotes: remotes,
        intent: to_form(%{"text" => p.document.prose}, as: :intent),
        step_form:
          to_form(
            %{"name" => step_name, "body" => Workbench.step_body(assigns.source, step_name)},
            as: :step
          ),
        build: to_form(%{}, as: :build),
        formal: if(!assigns.loop, do: Formal.project(p, endpoint)),
        endpoint: endpoint,
        contract: contract,
        contract_doc: contract_doc,
        visible_run:
          case assigns.result do
            {:ok, run} -> run
            _ -> p.dry_run && preview(p, assigns.fail)
          end,
        lamp_demo?: lamp_demo?(p.templates),
        edited?:
          if(assigns.revision,
            do: assigns.source != assigns.revision.source,
            else: assigns.source != assigns.initial_source
          ),
        issues: blockers(assigns.projection)
      )

    ~H"""
    <Layouts.app flash={@flash} section={:authoring}>
      <div id="policy-studio">
        <header class="studio-head">
          <div>
            <h1>Policy workbench <span> / {@endpoint}</span></h1>
            <span
              :if={@revision}
              id="version-origin"
              class="text-xs text-sky-300"
              title="Editing a copy. Saving creates a new draft and leaves the deployed version running."
            >
              {@revision.version.status} v{@revision.version.number}{if !@revision.version.workbench_source &&
                                                                          !@loop,
                                                                        do: " · recovered"}{if @edited?,
                do: " · unsaved changes"}
            </span>
          </div>
          <nav aria-label="Examples">
            <details :if={!@building || @source != ""} id="draft-options">
              <summary>
                {if @issues == [],
                  do: if(@revision, do: "Save new draft", else: "Save as draft"),
                  else: "Draft blocked · #{hd(@issues)}"}
              </summary>
              <.form
                for={@accept}
                id="authoring-accept-form"
                phx-submit="accept"
                phx-change="draft-fields"
                class="flex items-end gap-2"
              >
                <div class="grow">
                  <.input
                    field={@accept[:name]}
                    id="authoring-name"
                    readonly={@loop != nil}
                    type="text"
                    label="Transducer name"
                    placeholder="lights"
                  />
                </div>
                <div>
                  <.input
                    field={@accept[:author]}
                    id="principal"
                    type="select"
                    label="As principal"
                    options={@principals}
                  />
                </div>
                <div class="grow">
                  <.input
                    field={@accept[:artifacts_dir]}
                    id="authoring-artifacts-dir"
                    type="text"
                    label="Artifacts directory"
                  />
                </div>
                <.button
                  id="authoring-accept"
                  type="submit"
                  disabled={blockers(@projection) != []}
                  title={Enum.join(blockers(@projection), "; ")}
                >
                  {if @revision, do: "Save new draft", else: "Accept"}
                </.button>
              </.form>
            </details>
            <.link
              :if={!@building}
              id="start-from-api"
              navigate={~p"/admin/authoring?spec=lamp&op=setState"}
              data-confirm={@edited? && "Leave your edits to start a new policy?"}
            >Start from OpenAPI</.link>
            <.link
              id="open-author-loop"
              href={~p"/admin/authoring?demo=home"}
              data-confirm={@edited? && "Leave your edits to open Home?"}
            >Home policy</.link>
            <.link
              id="new-author-loop"
              href={~p"/admin/authoring?mode=author"}
              data-confirm={@edited? && "Leave your edits to start a policy?"}
            >New policy</.link>
            <.link
              id="open-pve"
              href={~p"/admin/authoring?demo=pve-quarantine"}
              data-confirm={@edited? && "Leave your edits to open PVE?"}
            >PVE quarantine</.link>
            <.link
              id="two-lamp-demo"
              href={~p"/admin/authoring?demo=two-lamps"}
              data-confirm={@edited? && "Replace your edits with the two-lamp example?"}
            >Two-lamp example</.link>
            <.button id="authoring-reload" icon="m-refresh" phx-click="reload" variant={:ghost}>Reload catalog</.button>
          </nav>
        </header>
        <details :if={@building} id={"api-options-#{@source == ""}"} open={@source == ""}>
          <summary>Source API · {@material.spec} · Add an operation</summary>
          <section id="source-api">
            <div class="source-title">
              <div>
                <span class="studio-kicker">01 / Source API</span><h2>
                  Choose what the policy can do
                </h2>
              </div>
              <.link
                id="import-openapi"
                navigate={~p"/admin/authoring/import"}
                data-confirm={@source != "" && "Leave this unsaved policy to import another API?"}
              >Import OpenAPI · JSON or YAML</.link>
            </div>
            <.form for={@pick} id="operation-picker" phx-change="choose-operation">
              <.input
                field={@pick[:spec]}
                type="select"
                label="API"
                options={Enum.sort(Map.keys(@catalog.specs))}
              />
              <.input
                field={@pick[:operation]}
                type="select"
                label={"Operations · #{length(@material.ops)}"}
                options={
                  for op <- @material.ops,
                      do: {"#{String.upcase(op.method)} #{op.path} · #{op.id}", op.id}
                }
              />
            </.form>
            <p :if={!@material.template}>No operations found. Choose another API.</p>
            <%= if t = @material.template do %>
              <.form for={@build} id="compose-action" phx-submit="compose">
                <div
                  id={"bindings-#{@material.spec}-#{URI.encode_www_form(t.operation)}-#{length(@projection.templates)}"}
                  class="material-grid"
                >
                  <div>
                    <h3>Data model</h3>
                    <p>Rename a field for callers or fix its value inside the policy.</p>
                    <p :if={t.slots == []}>This operation has no required inputs.</p>
                    <div :for={{slot, i} <- Enum.with_index(t.slots)} class="slot-row">
                      <div>
                        <strong>{slot.name}</strong>
                        · {slot.in}<code>{Composer.type(slot.schema) || "Unsupported schema"}</code>
                      </div>
                      <.input
                        field={@build["field#{i}"]}
                        type="text"
                        label="Caller field"
                        value={slot.name}
                      />
                      <.input
                        :if={is_list(slot.schema["enum"]) && Composer.type(slot.schema)}
                        field={@build["fixed#{i}"]}
                        type="select"
                        label="Value"
                        options={[
                          {"From caller", ""} | Enum.map(slot.schema["enum"], &{"Always #{&1}", &1})
                        ]}
                      />
                    </div>
                  </div>
                  <div>
                    <h3>Action model</h3>
                    <p>Each step runs after the previous step succeeds.</p>
                    <div class="operation-line">
                      <span>inbox</span> → <strong>{t.operation}</strong> → <span>done</span>
                    </div>
                    <div class="step-fields">
                      <.input
                        :if={@source == ""}
                        field={@build[:policy]}
                        type="text"
                        label="Policy / endpoint name"
                        value={"#{@material.spec}-policy"}
                        required
                      />
                      <.input
                        field={@build[:action]}
                        type="text"
                        label="Step name"
                        value={"step-#{length(@projection.templates)+1}"}
                        required
                      />
                      <%= if t.method not in ~w(get head options) do %>
                        <.input
                          field={@build[:snapshot]}
                          type="select"
                          label="Read before change"
                          options={[{"Choose GET…", ""} | @material.reads]}
                          required
                        />
                        <.input
                          field={@build[:effect]}
                          type="select"
                          label="Effect"
                          options={[{"Tighten", "tighten"}, {"Relax · approval required", "relax"}]}
                        />
                      <% end %>
                    </div>
                  </div>
                </div>
                <details :if={@material.models} id="source-models">
                  <summary>Inspect source YANG and action net</summary>
                  <div class="material-grid">
                    <pre>{@material.models.yang}</pre>
                    <div>
                      <code>invoke → {t.spec} / {t.operation}</code><pre>{@material.models.net}</pre>
                    </div>
                  </div>
                </details>
                <p :if={@material.warning} role="alert">{@material.warning}</p>
                <p :if={@compose_error} role="alert">{@compose_error}</p>
                <.button
                  id="add-action"
                  disabled={@material.warning != nil}
                  variant={:primary}
                  type="submit"
                >{if @source == "", do: "Build policy", else: "Append step"}</.button>
              </.form>
            <% end %>
          </section>
        </details>
        <div :if={@building && !@revision && @source != ""} id="policy-route" aria-live="polite">
          <span class="studio-kicker">02 / Policy</span>
          <strong>POST /t/{@endpoint}</strong>
          <span :for={{action, template, _, _} <- @projection.templates}>→ {action.name} · {if template,
            do: template.operation,
            else: "unresolved"}</span>
        </div>
        <div :if={!@building || @source != ""} class="studio-grid">
          <section id="authoring-repl" class="xm-pane">
            <.pane_tabs pane="caller" active={@views["caller"]} label="Caller" meta="" />
            <div class="pane-view" hidden={@views["caller"] != "repl"}>
              <div class="request-title"><b>POST</b> /t/{@endpoint} <span>Simulated</span></div>
              <div id="repl-scroll" phx-hook="ConsoleScroll">
                <pre class="sample">{Jason.encode!(@projection.sample, pretty: true)}</pre>
                <div :if={@visible_run} class="live-output">
                  <div
                    :for={step <- @visible_run.fired}
                    class="console-call"
                    data-refused={to_string(step.status >= 400)}
                  >
                    <b>{step.status}</b><span>{request_line(step.request)}</span>
                  </div>
                  <strong>{outcome_title(@visible_run)}</strong>
                </div>
                <p :if={@issues != []} role="alert">{hd(@issues)}</p>
                <div id="repl-history" phx-update="stream" role="log">
                  <div :for={{id, entry} <- @streams.history} id={id}>
                    <strong :if={entry.line}>› {entry.line}</strong><pre>{entry.text}</pre>
                  </div>
                </div>
              </div>
              <div id="repl-shortcuts">
                <button
                  :for={cmd <- ["fields", "steps", "help", "clear"]}
                  type="button"
                  phx-click="repl"
                  phx-value-cmd={cmd}
                >{cmd}</button>
              </div>
              <.form for={@console} id="repl-form" phx-submit="repl">
                <span>›</span>
                <.input
                  field={@console[:line]}
                  id={"repl-input-#{@prompt_id}"}
                  type="text"
                  autocomplete="off"
                  aria-label="REPL command"
                  placeholder="run or enter a command"
                />
                <button type="submit">Run</button>
              </.form>
            </div>
            <div class="pane-scroll" hidden={@views["caller"] != "api"}>
              <details :if={@loop} id="inbound-rule">
                <summary>Edit trigger fields · OpenAPI</summary>
                <AuthorLive.buffer id="inbound-spec" loop={@loop} lang="json" />
              </details>
              <section id="authoring-trigger">
                <%= if @contract do %>
                  <h2>POST /t/{@endpoint}</h2>
                  <p>One request starts the policy after deployment. Testing here sends nothing.</p>
                  <.form for={@trial} id="try-trigger" phx-submit="try-trigger">
                    <.input
                      field={@trial[:body]}
                      type="textarea"
                      label="JSON request"
                      rows="5"
                      spellcheck="false"
                    />
                    <.button id="run-trigger" type="submit" variant={:primary}>Test trigger</.button>
                    <a
                      id="download-trigger"
                      download={"#{@endpoint}.openapi.json"}
                      href={"data:application/json;base64," <> Base.encode64(@contract)}
                    >Download OpenAPI</a>
                  </.form>
                  <div id="trigger-result" aria-live="polite">
                    <%= case @result do %>
                      <% {:ok, run} -> %>
                        <h3>{outcome_title(run)}</h3>
                        <code :for={step <- run.fired}>{step.transition} → {request_line(step.request)} · {step.status}</code>
                      <% {:error, reason} -> %>
                        <p role="alert">{reason}</p>
                      <% nil -> %>
                    <% end %>
                  </div>
                  <section class="ad-doc">
                    <h3>Generated OpenAPI document</h3>
                    <.api_doc doc={@contract_doc} raw={@contract} />
                  </section>
                <% else %>
                  <p>{List.first(@issues) || "Enter a valid transducer name under Save as draft."}</p>
                <% end %>
              </section>
            </div>
            <div class="pane-scroll" id="api-telemetry" hidden={@views["caller"] != "telemetry"}>
              <div class="request-title">
                <b>POST</b>
                /t/{@endpoint} <button id="refresh-runs" phx-click="refresh-runs">Reconnect</button>
              </div>
              <p>
                {if @endpoint == @telemetry_name,
                  do: @telemetry_status,
                  else: "Refresh for this endpoint."}
              </p>
              <section :if={warehouse_enabled?(@revision, @source, @endpoint)} id="warehouse-proof">
                <strong>Live warehouse mock</strong>
                <p>Each run starts with available bins.</p>
                <div class="flex flex-wrap gap-2 my-2">
                  <button
                    :for={
                      {key, label} <- [{"locked", "Refuse second bin"}, {"available", "Accept both"}]
                    }
                    id={"warehouse-#{key}"}
                    phx-click="warehouse-run"
                    phx-value-case={key}
                    disabled={@warehouse_result == :running}
                    class="rounded border px-2 py-1 text-xs hover:bg-sky-500/20 disabled:opacity-50"
                  >{label}</button>
                </div>
                <div id="warehouse-result" aria-live="polite">
                  <%= case @warehouse_result do %>
                    <% :running -> %>
                      Waiting for warehouse evidence…
                    <% :failed -> %>
                      Could not verify this run. Check the runtime journal.
                    <% nil -> %>
                    <% proof -> %>
                      <b>#{proof.id} · {proof.result}</b>
                      <p>A-17 {proof.bins["A-17"]} · {proof.backup} {proof.bins[proof.backup]}</p>
                      <details>
                        <summary>Warehouse request log</summary>
                        <pre class="text-xs whitespace-pre-wrap">{Enum.join(proof.trace, "\n")}</pre>
                      </details>
                  <% end %>
                </div>
              </section>
              <div id="listener-runs" phx-update="stream" hidden={@telemetry_name != @endpoint}>
                <details :for={{id, event} <- @streams.events} id={id} class="comn-event">
                  <summary>
                    <span><strong>{event.topic}</strong><time title={event.time}>{String.slice(
                      event.time,
                      11,
                      12
                    )}</time></span>
                    <span><small>{event.context}</small><b>{event.detail}</b></span>
                  </summary>
                  <pre>{event.json}</pre>
                </details>
              </div>
            </div>
          </section>
          <section id="authoring-document" class="xm-pane">
            <.pane_tabs
              pane="author"
              active={@views["author"]}
              choices={author_tabs(@loop)}
              label="Author"
              meta={if @loop, do: @loop.record.target || "No target", else: ""}
            />
            <%= if @loop do %>
              <AuthorLive.buffer
                id="transcript"
                loop={@loop}
                hidden={@views["author"] != "transcript"}
              />
              <AuthorLive.buffer
                id="rule"
                loop={@loop}
                lang="rule"
                hidden={@views["author"] != "rule"}
              />
              <div id="commonrule-records" class="pane-scroll" hidden={@views["author"] != "records"}>
                <article :for={p <- @loop.policies} id={"proposition-#{p["i"]}"}>
                  <b>{p["sym"]} · {p["statement"]}</b>
                  <small>{p["ref"]}</small>
                  <button
                    :for={mode <- ~w(obligatory permitted forbidden necessary)}
                    type="button"
                    phx-click="modality"
                    phx-value-ref={p["ref"]}
                    phx-value-mode={mode}
                    aria-pressed={to_string(mode == p["modality"])}
                  >{mode}</button>
                  <details>
                    <summary>Record and justification</summary><pre>{Policy.records([p])}</pre>
                  </details>
                </article>
                <p :if={@loop.policies == []}>
                  No recognized statements. Edit a heard line in Policy.
                </p>
              </div>
              <div id="loop-feedback" aria-live="polite">
                <%= if @projection.diagnostics != [] do %>
                  {hd(@projection.diagnostics)}
                <% else %>
                  {case @loop.bus do
                    [m | _] -> m.text
                    [] -> "Edit a heard line or the Anemos rule."
                  end}
                <% end %>
              </div>
              <.form
                :if={@views["author"] == "transcript"}
                for={@say_form}
                id="workbench-say"
                phx-submit="say"
              >
                <.input
                  field={@say_form[:text]}
                  id={"desire-#{@prompt_id}"}
                  aria-label="Add intent"
                  placeholder={
                    if @loop.record.target,
                      do: "Say what should happen…",
                      else: "Choose a target in the REPL · target home"
                  }
                  autocomplete="off"
                />
                <button type="submit">Add</button>
              </.form>
            <% else %>
              <div
                class="pane-scroll"
                id="workbench-formal"
                hidden={@views["author"] not in ["records", "rule"]}
              >
                <%= if @formal do %>
                  <p class="subtle">
                    {if @views["author"] == "records",
                      do: "Known bindings · K",
                      else: "Edit call arguments · CPN controls execution"}
                  </p>
                  <pre
                    class="formal-source"
                    id="formal-records"
                    hidden={@views["author"] != "records"}
                  >{@formal.policies}</pre>
                  <div class="formal-edit" hidden={@views["author"] != "rule"}>
                    <.model_editor
                      kind="anemos"
                      label="Anemos"
                      text={@formal.rule}
                      error={@model_error}
                      pending={@pending}
                    />
                  </div>
                  <div class="policy-steps">
                    <button
                      :for={{action, _, _, _} <- @projection.templates}
                      type="button"
                      phx-click="inspect-action"
                      phx-value-step={action.name}
                    >Edit {action.name}</button>
                  </div>
                <% else %>
                  <p>
                    {if @projection.document.cpn,
                      do: "Custom nets may branch. Inspect the action model for control flow.",
                      else: "A complete chain with supported API bindings is required."}
                  </p>
                <% end %>
              </div>
              <div class="pane-view" hidden={@views["author"] != "code"}>
                <form
                  id="authoring-source-form"
                  phx-change="evaluate"
                  class="code-surface"
                  phx-hook="WorkbenchEditor"
                >
                  <pre aria-hidden="true" id="policy-ink" phx-update="ignore"></pre>
                  <textarea
                    id="authoring-source"
                    name="source"
                    class="ds-input ds-textarea"
                    rows="26"
                    aria-label="Policy document"
                    spellcheck="false"
                    phx-debounce="150"
                  >{@source}</textarea>
                </form>
                <p id="authoring-elapsed" class="ds-label mt-2">
                  Evaluated in {@projection.elapsed_ms} ms · {action_count(@projection.templates)}
                  <span :if={@catalog.skipped != []}> · {length(@catalog.skipped)} catalog files skipped</span>
                </p>
              </div>
              <div class="pane-scroll" hidden={@views["author"] != "policy"}>
                <.form for={@intent} id="edit-intent" phx-submit="edit-intent">
                  <.input field={@intent[:text]} type="textarea" label="Policy intent" rows="4" />
                  <button id="apply-intent">Update intent</button>
                </.form>
                <p class="subtle">Edit the steps below to change what runs.</p>
                <div class="policy-steps">
                  <button
                    :for={{action, t, _, _} <- @projection.templates}
                    type="button"
                    phx-click="inspect-action"
                    phx-value-step={action.name}
                  >
                    {action.name} → {if t, do: t.operation, else: "unresolved"}
                  </button>
                </div>
                <section id="authoring-statement">
                  <h3>Policy statement</h3>
                  <p style="white-space: pre-wrap">{@projection.statement}</p>
                </section>
                <section id="authoring-diagnostics">
                  <h3>Diagnostics</h3>
                  <p :if={@projection.diagnostics == []} style="color:var(--muted)">
                    Nothing to report.
                  </p>
                  <ul :if={@projection.diagnostics != []}>
                    <li :for={d <- @projection.diagnostics}>{d}</li>
                  </ul>
                </section>
              </div>
            <% end %>
          </section>
          <section id="authoring-yang" class="xm-pane">
            <.pane_tabs pane="client" active={@views["client"]} label="Remote API" meta="" />
            <div class="pane-view" hidden={@views["client"] != "model"}>
              <AuthorLive.buffer
                :if={@loop}
                id={"model:" <> @loop.record.name}
                loop={@loop}
                lang="yang"
              />
              <.model_editor
                :if={!@loop}
                kind="yang"
                label="YANG"
                text={@projection.yang_source}
                error={@model_error}
                pending={@pending}
              />
            </div>
            <div id="remote-api" class="pane-scroll" hidden={@views["client"] != "remote"}>
              <p :if={@remotes == []}>Bind an operation to inspect its OpenAPI document.</p>
              <section :for={{name, spec} <- @remotes}>
                <h3>{name} · {length(Actuator.ApiSpecs.ApiSpec.operations(spec))} operations</h3>
                <.api_doc doc={spec} raw={Jason.encode!(spec, pretty: true)} />
              </section>
            </div>
            <div class="pane-scroll" hidden={@views["client"] != "calls"}>
              <section id="authoring-simulation">
                <h3>Requests & reversals</h3>
                <.state_panel :if={is_nil(@visible_run)} title="Nothing to simulate." />
                <ol :if={@visible_run}>
                  <li :for={step <- @visible_run.fired} class="mb-2">
                    <button type="button" phx-click="inspect-action" phx-value-step={step.transition}>{step.transition} · {step.status}</button>
                    <pre :if={step.snapshot}>snapshot  {request_line(step.snapshot)}</pre>
                    <pre :if={step.request}>request   {request_line(step.request)}</pre>
                    <pre :if={step.reversal}>reversal  {request_line(step.reversal)}</pre>
                    <p :if={step.gate} style="color:var(--muted)">
                      gate: waits for corroborating callers and an approve_relax principal
                    </p>
                    <p :if={step.unfilled != []} style="color:var(--muted)">
                      unfilled: {Enum.join(step.unfilled, ", ")}
                    </p>
                    <p :if={is_nil(step.request) and step.unfilled == []} style="color:var(--muted)">
                      no request: nothing bound
                    </p>
                  </li>
                </ol>
              </section>
              <section id="authoring-templates">
                <h3>Bindings</h3>
                <.state_panel :if={@projection.templates == []} title="No actions yet." />
                <div
                  :for={{action, template, bindings, snapshot} <- @projection.templates}
                  class="mb-3"
                >
                  <p class="ds-label">
                    {action.name} · {action.effect}
                    <span :if={snapshot}> · snapshot {String.upcase(snapshot.method)} {snapshot.path}</span>
                  </p>
                  <p :if={is_nil(template)} style="color:var(--muted)">
                    no template: the spec or operation is not in the catalog
                  </p>
                  <div :if={template}>
                    <p class="ds-data" style="white-space:pre;overflow-x:auto">
                      {String.upcase(template.method)} {template.path}
                    </p>
                    <ul>
                      <li
                        :for={slot <- template.slots}
                        class="ds-data"
                        style="white-space:pre;overflow-x:auto"
                      >
                        {slot.name} ({slot.in}) ← {bindings[slot.name] &&
                          binding_text(bindings[slot.name])}
                        <span :if={is_nil(bindings[slot.name])} style="color:var(--muted)">no binding</span>
                      </li>
                    </ul>
                  </div>
                </div>
              </section>
            </div>
          </section>
          <section id="authoring-net" class="xm-pane">
            <.pane_tabs
              pane="action"
              active={@views["action"]}
              label="Action model"
              meta={action_count(@projection.templates)}
            />
            <div class="net-workspace" hidden={@views["action"] != "graph"}>
              <div id="authoring-net-diagram">
                <.net
                  :if={@projection.net}
                  id="authoring-net-svg"
                  select="select-step"
                  selected={@selected_step}
                  failed={@visible_run && @visible_run.failed}
                  net={@projection.net}
                  marking={if @visible_run, do: @visible_run.marking, else: %{}}
                  bindings={template_labels(@projection)}
                />
                <p :if={!@projection.net}>Check the action model and diagnostics.</p>
                <div :if={@visible_run} class="graph-outcome" data-outcome={@visible_run.outcome}>
                  <span>Simulation · {outcome_title(@visible_run)}</span>
                  <span :if={@visible_run.failed}> · {@visible_run.failed} failed</span>
                </div>
                <div :if={!@loop && !@projection.document.cpn} id="step-order">
                  <div :for={{{step, _, _, _}, index} <- Enum.with_index(@projection.templates)}>
                    <button
                      type="button"
                      id={"earlier-#{index}"}
                      disabled={index == 0}
                      phx-click="move-step"
                      phx-value-direction="left"
                      phx-value-step={step.name}
                      aria-label={"Move #{step.name} earlier"}
                    >←</button>
                    <button
                      type="button"
                      id={"select-step-#{index}"}
                      phx-click="select-step"
                      phx-value-step={step.name}
                      aria-pressed={to_string(@selected_step == step.name)}
                    >{step.name}</button>
                    <button
                      type="button"
                      id={"later-#{index}"}
                      disabled={index == length(@projection.templates) - 1}
                      phx-click="move-step"
                      phx-value-direction="right"
                      phx-value-step={step.name}
                      aria-label={"Move #{step.name} later"}
                    >→</button>
                  </div>
                </div>
              </div>

              <aside id="step-inspector">
                <div :if={@loop} id="loop-step">
                  <b>{@selected_step}</b>
                  <pre :for={row <- @loop.rows} :if={row.transition == @selected_step}>{row.spec} · {row.operation_id}
    {Enum.map_join(row.slots, "\n", fn {slot, field} -> "#{slot} ← #{binding_text(field)}" end)}</pre>
                  <button phx-click="view" phx-value-pane="author" phx-value-view="rule">Edit Anemos</button>
                  <button
                    :if={@selected_step in change_actions(@projection)}
                    phx-click="repl"
                    phx-value-cmd={"fail " <> @selected_step}
                  >Simulate refusal</button>
                </div>
                <.form
                  :if={!@loop && @selected_step}
                  for={@step_form}
                  id="edit-step"
                  phx-submit="edit-step"
                >
                  <.input field={@step_form[:name]} type="hidden" />
                  <.input
                    field={@step_form[:body]}
                    type="textarea"
                    label={"Action · #{@selected_step}"}
                    spellcheck="false"
                    rows="4"
                  />
                  <div class="step-submit">
                    <button id="apply-step" type="submit">Apply action</button>
                    <button
                      :if={@selected_step in change_actions(@projection)}
                      id="fail-step"
                      type="button"
                      phx-click="repl"
                      phx-value-cmd={"fail " <> @selected_step}
                    >Simulate refusal</button>
                  </div>
                </.form>
                <p :if={!@selected_step}>Add an action in Code to begin.</p>
              </aside>
            </div>
            <div class="pane-view" hidden={@views["action"] != "text"}>
              <button
                :if={@projection.document.cpn}
                type="button"
                phx-click="derive-net"
                id="derive-net"
              >Restore derived chain</button>
              <div id="authoring-net-source">
                <AuthorLive.buffer :if={@loop} id="cpn" loop={@loop} lang="cpn" />
                <.model_editor
                  :if={!@loop}
                  kind="net"
                  label="CPN"
                  text={@projection.net_source}
                  error={@model_error}
                  pending={@pending}
                />
              </div>
            </div>
            <div class="pane-scroll workflow" hidden={@views["action"] != "workflow"}>
              <section id="authoring-dry-run">
                <h3>Dry run</h3>
                <p class="studio-kicker">Local simulation · No requests sent</p>
                <p :if={@issues != []} id="studio-issue" role="alert">{hd(@issues)}</p>
                <%= if @projection.dry_run && @projection.dry_run.nominal do %>
                  <% run = @visible_run %>
                  <form id="dry-run-form" phx-change="dry_run">
                    <fieldset>
                      <legend>What if a device refuses the change?</legend>
                      <label :for={
                        {value, label} <- [
                          {"none", "All succeed"}
                          | Enum.map(change_actions(@projection), &{&1, "Refuse " <> &1})
                        ]
                      }>
                        <input
                          type="radio"
                          name="dry_run[fail]"
                          value={value}
                          checked={@fail == value}
                        />
                        {label}
                      </label>
                    </fieldset>
                  </form>
                  <div id="run-trace" aria-live="polite" data-outcome={run.outcome}>
                    <div :if={@lamp_demo?} id="lamp-circuit" aria-label="Simulated device changes">
                      <div
                        :for={{name, label} <- [{"first", "Lamp 01"}, {"second", "Lamp 02"}]}
                        data-lamp={lamp_status(run, name)}
                      >
                        <svg viewBox="0 0 80 80" aria-hidden="true">
                          <circle
                            cx="40"
                            cy="40"
                            r="36"
                            fill="none"
                            stroke="currentColor"
                            stroke-dasharray="1 5.28"
                            stroke-width="4"
                          />
                          <circle cx="40" cy="40" r="29" fill="currentColor" opacity=".09" />
                          <path
                            d="M34 49 C34 44 27 42 27 34 A13 13 0 0 1 53 34 C53 42 46 44 46 49 Z M35 54 H45 M38 59 H42 M40 49 V39 L35 34 M40 39 L45 34"
                            fill="none"
                            stroke="currentColor"
                            stroke-width="2.5"
                            stroke-linecap="round"
                            stroke-linejoin="round"
                          />
                        </svg>
                        <span>{label}<strong>{lamp_status(run, name)}</strong></span>
                      </div>
                    </div>
                    <h2>{outcome_title(run)}</h2>
                    <p :if={run.left_in_effect != []}>
                      Still in effect: {Enum.join(run.left_in_effect, ", ")}
                    </p>
                    <ol>
                      <li
                        :for={step <- run.fired}
                        data-state={if step.transition == run.failed, do: "failed", else: "ok"}
                      >
                        <strong>{step.transition}</strong>
                        <b>{step.status}</b>
                        <code :if={step.snapshot}>Snapshot · {request_line(step.snapshot)}</code>
                        <code>{request_line(step.request)}</code>
                        <small :if={step.unfilled != []}>Missing: {Enum.join(step.unfilled, ", ")}</small>
                        <small :if={step.gate}>Approval gate: {step.gate}</small>
                      </li>
                      <li :for={name <- run.reversed} data-state="restored">
                        <strong>Restore {name}</strong>
                        <code>{request_line(Enum.find(run.fired, &(&1.transition == name)).reversal)}</code>
                      </li>
                    </ol>
                  </div>
                <% end %>
              </section>
              <section id="authoring-scenarios">
                <h3>Scenarios</h3>
                <.state_panel :if={@projection.scenarios == []} title="No scenarios.">
                  Add a <code>scenario NAME</code>
                  block or list catalog features in a <code>scenarios</code> block.
                </.state_panel>
                <ul :if={@projection.scenarios != []}>
                  <li :for={r <- @projection.scenarios} class="mb-2">
                    <span class="ds-label">{r.name}</span> · {r.status}
                    <span :if={r.failed_step}> · at: {r.failed_step.text}</span>
                    <span :if={r.message} style="color:var(--muted)"> ({r.message})</span>
                  </li>
                </ul>
                <details id="scenario-vocabulary" class="mt-3">
                  <summary class="ds-label">Step vocabulary</summary>
                  <ul>
                    <li :for={line <- Actuator.Scenarios.Runner.vocabulary()} class="ds-data">
                      {line}
                    </li>
                  </ul>
                </details>
              </section>
              <section id="authoring-drawings">
                <h3>Context map</h3>
                <div id="authoring-context-map">{Phoenix.HTML.raw(@projection.context_map)}</div>
              </section>
            </div>
            <div class="pane-scroll" id="information-flow" hidden={@views["action"] != "flow"}>
              <div class="flow-caption">
                Information flow <span>Ribbon width = number of input bindings</span>
              </div>
              <ActuatorWeb.InformationFlow.diagram templates={@projection.templates} />
            </div>
          </section>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp endpoint_name(a) do
    case a.accept[:name].value do
      v when v in [nil, ""] ->
        (a.projection.document.name || "policy")
        |> String.downcase()
        |> String.replace(~r/[^a-z0-9-]+/, "-")

      v ->
        v
    end
  end

  defp warehouse_enabled?(revision, source, endpoint) do
    config = Application.get_env(:actuator, :warehouse_demo)

    is_function(Application.get_env(:actuator, :warehouse_caller), 1) and
      match?(%{version: _, endpoint: _}, config) and revision != nil and
      revision.version.id == config.version and
      source == revision.source and endpoint == config.endpoint
  end

  @impl true
  def handle_async(:warehouse, {:ok, result}, socket),
    do: {:noreply, assign(socket, warehouse_result: result)}

  def handle_async(:warehouse, {:exit, _}, socket),
    do: {:noreply, assign(socket, warehouse_result: :failed)}

  defp close_feed(socket) do
    EventStream.close(socket.assigns.event_feed)
    assign(socket, event_feed: nil)
  end

  defp sync_feed(socket) do
    name = endpoint_name(socket.assigns)

    cond do
      !connected?(socket) || socket.assigns.views["caller"] != "telemetry" ->
        close_feed(socket)

      socket.assigns.event_feed != nil and socket.assigns.telemetry_name == name ->
        socket

      true ->
        socket = close_feed(socket)

        socket =
          if socket.assigns.telemetry_name == name,
            do: socket,
            else: socket |> stream(:events, [], reset: true) |> assign(event_ids: [])

        assign(socket,
          telemetry_name: name,
          telemetry_status: "Connecting…",
          event_feed: EventStream.open(name)
        )
    end
  end

  @impl true
  def handle_info({:feed, ref, message}, %{assigns: %{event_feed: {ref, _}}} = socket) do
    case message do
      :disconnected ->
        {:noreply, assign(socket, telemetry_status: "Disconnected · reconnecting…")}

      :ready ->
        {:noreply, put_events(socket, Actuator.Events.recent(socket.assigns.telemetry_name))}

      {:history, events} ->
        {:noreply, put_events(socket, events)}

      %Comn.Events.EventStruct{} = event ->
        {:noreply, put_events(socket, [Actuator.Events.to_map(event)])}

      %{"id" => _} = event ->
        {:noreply, put_events(socket, [event])}
    end
  end

  def handle_info({:feed, _, _}, socket), do: {:noreply, socket}

  def handle_info(
        {:event, {:actuator, name}, event},
        %{assigns: %{event_feed: {_, {:local, name}}}} = socket
      ) do
    {:noreply, put_events(socket, [Actuator.Events.envelope(event)])}
  end

  def handle_info({:event, {:actuator, _}, _}, socket), do: {:noreply, socket}

  defp put_events(socket, events) do
    old = socket.assigns.event_ids
    fresh = Enum.reject(events, &(&1["id"] in old))
    ids = Enum.take(Enum.map(fresh, & &1["id"]) ++ old, 100)

    socket =
      Enum.reduce(Enum.reverse(fresh), socket, fn event, s ->
        stream_insert(s, :events, event_row(event), at: 0, limit: 100)
      end)

    status =
      if ids == [],
        do: "Live · No recorded events.",
        else: "Live · Comn.Events · #{length(ids)} · UTC"

    assign(socket, telemetry_status: status, event_ids: ids)
  end

  defp event_row(event) do
    data = event["data"] || %{}
    version = get_in(event, ["metadata", "policy_version"])
    correlation = event["correlation_id"]

    context =
      [version && "v#{version}", correlation && "##{correlation}", event["type"]]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" · ")

    detail =
      [data["transition"], data["status"], data["code"]]
      |> Enum.filter(&(is_binary(&1) or is_integer(&1)))
      |> Enum.join(" · ")

    %{
      id: event["id"],
      topic: event["topic"],
      time: event["timestamp"],
      context: context,
      detail: detail,
      json: Jason.encode!(event, pretty: true)
    }
  end

  defp action_count([_]), do: "1 action"
  defp action_count(templates), do: "#{length(templates)} actions"

  defp lamp_demo?(templates) do
    steps = for {a, %{spec: "lamp", operation: "setState"}, _, _} <- templates, do: a.name
    length(templates) == 2 and Enum.sort(steps) == ["first", "second"]
  end

  defp lamp_status(run, name) do
    cond do
      name in run.reversed -> "Reversed"
      run.failed == name -> "Failed"
      Enum.any?(run.fired, &(&1.transition == name)) -> "Applied"
      true -> "Skipped"
    end
  end

  defp outcome_title(%{outcome: :contained, fired: []}), do: "No actions fired"
  defp outcome_title(%{outcome: :contained}), do: "All steps completed"
  defp outcome_title(%{outcome: :reversed}), do: "Earlier changes reversed"
  defp outcome_title(%{outcome: :rejected}), do: "Approval denied"
  defp outcome_title(%{failed: failed}), do: "Run failed at #{failed}"

  defp binding_text("\"" <> _ = value), do: value
  defp binding_text(field), do: "$" <> field

  defp request_line(nil), do: "No request"

  defp request_line(req) do
    body = if req.body, do: " " <> Jason.encode!(req.body), else: ""
    query = if req.query == %{}, do: "", else: "?" <> URI.encode_query(req.query)
    String.upcase(req.method) <> " " <> req.path <> query <> body
  end

  defp run_command(socket, body) do
    {:noreply, socket} = handle_event("try-trigger", %{"trial" => %{"body" => body}}, socket)

    case socket.assigns.result do
      {:ok, run} -> socket |> assign(:fail, "none") |> log_reply(run_text(run))
      {:error, message} -> log_reply(socket, message)
    end
  end

  defp run_text(run) do
    Enum.map_join(run.fired, "\n", &"#{&1.status} #{request_line(&1.request)}") <>
      "\n" <> outcome_title(run)
  end

  defp log_reply(socket, text) do
    stream_insert(
      socket,
      :history,
      %{id: System.unique_integer([:positive]), line: socket.assigns.command, text: text},
      limit: -40
    )
  end

  defp update_policy(socket, source), do: socket |> assign(:source, source) |> evaluate()

  defp apply_change(socket, {:ok, source}),
    do: socket |> update_policy(source) |> log_reply("Policy updated.")

  defp apply_change(socket, {:error, reason}), do: log_reply(socket, reason)

  defp model_editor(assigns) do
    text =
      case assigns.pending do
        {kind, draft} when kind == assigns.kind -> draft
        _ -> assigns.text
      end

    assigns =
      assign(assigns, form: to_form(%{"kind" => assigns.kind, "text" => text}, as: :model))

    ~H"""
    <.form for={@form} id={"edit-#{@kind}"} phx-submit="model-edit" class="model-editor">
      <.input field={@form[:kind]} id={"#{@kind}-kind"} type="hidden" />
      <div id={"#{@kind}-surface"} class="code-surface" phx-hook="WorkbenchEditor">
        <pre aria-hidden="true" id={"#{@kind}-ink"} phx-update="ignore"></pre>
        <.input
          field={@form[:text]}
          type="textarea"
          id={"#{@kind}-editor"}
          aria-label={@label}
          spellcheck="false"
        />
      </div>
      <footer>
        <span :if={@error && elem(@error, 0) == @kind} role="alert">{elem(@error, 1)}</span>
        <button :if={@pending && elem(@pending, 0) == @kind} type="button" phx-click="reset-model">Discard</button>
        <button id={"apply-#{@kind}"} type="submit">Apply {@label}</button>
      </footer>
    </.form>
    """
  end

  # The preview the author chose: the nominal run, or the run with one action made to fail.
  defp preview(%{dry_run: %{nominal: nominal}}, "none"), do: nominal

  defp preview(%{dry_run: %{previews: previews, nominal: nominal}}, fail),
    do: previews[fail] || nominal

  defp change_actions(projection),
    do: for({a, _, _, _} <- projection.templates, a.effect in ["tighten", "relax"], do: a.name)

  # Why Accept is disabled, for its title (PRD PR-11).
  defp blockers(projection) do
    dry =
      case projection.dry_run do
        %{passed?: true} -> []
        %{reasons: reasons} -> ["the dry run did not pass" | reasons]
        nil -> ["a dry run and its scenarios are required"]
      end

    failed = for %{status: :failed, name: n} <- projection.scenarios, do: "scenario #{n} failed"

    scenarios =
      if projection.scenarios == [], do: ["Add a scenario to verify the policy."], else: []

    projection.diagnostics ++ dry ++ failed ++ scenarios
  end

  defp template_labels(projection) do
    for {action, %{} = template, _, _} <- projection.templates, into: %{} do
      {action.name, "#{template.spec}:#{template.operation}"}
    end
  end

  defp default_artifacts_dir do
    Application.get_env(:actuator, Actuator.Authoring, []) |> Keyword.get(:artifacts_path, "")
  end
end
