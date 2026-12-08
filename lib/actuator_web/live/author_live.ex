defmodule ActuatorWeb.AuthorLive do
  @moduledoc """
  `/author`: the buffer loop. The author says what should happen in the
  omnibox; the system hears it in the vocabulary, states it as policy, writes
  the rule and derives the data model, the action model, the inbound spec
  and the outbound requests. Every pane is a buffer on one loop
  (`Actuator.Authoring.Loop`); accepting hands the loop's projection to the
  same session `/admin/authoring` uses.

  `?demo=home|two-lamps` starts from a demo record, `?load=NAME` from
  `<artifacts_path>/NAME/author.tcl`.
  """
  use ActuatorWeb, :live_view

  alias Actuator.Authoring.{Catalog, Loop, Record, Session}

  @panes %{
    "api" => [
      %{id: "inbound", label: "inbound"},
      %{id: "inbound-spec", label: "inbound spec"},
      %{id: "outbound", label: "outbound"}
    ],
    "ide" => [%{id: "transcript", label: "desire"}, %{id: "rule", label: "rule"}],
    "action" => [%{id: "graph", label: "graph"}, %{id: "cpn", label: "text"}]
  }

  @impl true
  def mount(params, _session, socket) do
    catalog = Catalog.load(Catalog.default_path()) |> Catalog.with_stored()
    {record, notes} = record(params)
    loop = Enum.reduce(notes, Loop.new(record, catalog), &Loop.bus(&2, "author.tcl", &1))

    {:ok,
     socket
     |> assign(:page_title, "Author")
     |> assign(:loop, loop)
     |> assign(:tabs, %{
       "api" => "inbound",
       "ide" => "transcript",
       "model" => "model:#{loop.record.name || "untitled"}",
       "action" => "graph"
     })
     |> assign(:principals, Enum.map(Actuator.Principals.list(), & &1.name))
     |> allow_upload(:spec,
       accept: :any,
       max_entries: 1,
       max_file_size: Application.fetch_env!(:actuator, :upload_limit),
       auto_upload: true,
       progress: &spec_uploaded/3
     )
     |> allow_upload(:module,
       accept: :any,
       max_entries: 1,
       max_file_size: Application.fetch_env!(:actuator, :upload_limit),
       auto_upload: true,
       progress: &module_uploaded/3
     )
     |> assign(
       :accept,
       to_form(%{"author" => "", "artifacts_dir" => artifacts_dir()}, as: :accept)
     )}
  end

  defp record(%{"demo" => demo}) when demo in ~w(home two-lamps),
    do:
      decode(
        File.read!(Path.join([:code.priv_dir(:actuator), "authoring", "demo", demo <> ".tcl"]))
      )

  @name ~r/^[a-z0-9][a-z0-9-]*$/

  defp record(%{"load" => name}) do
    if Regex.match?(@name, name) do
      file = Path.join([artifacts_dir(), name, "author.tcl"])

      case File.read(file) do
        {:ok, text} -> decode(text)
        {:error, _} -> {%Record{name: name}, ["no #{file}"]}
      end
    else
      {%Record{}, ["load: not a package name (lowercase letters, digits and -)"]}
    end
  end

  defp record(_), do: {%Record{}, []}

  defp decode(text) do
    {:ok, record, diags} = Record.decode(text)
    {record, diags}
  end

  defp artifacts_dir,
    do: Application.get_env(:actuator, Actuator.Authoring, []) |> Keyword.get(:artifacts_path, "")

  # A spec dropped on the api pane: stored under its file name by the same
  # path the admin uploader uses, then the catalog is reread and the loop
  # targets it.
  # sobelow_skip ["Traversal.FileModule"]
  defp spec_uploaded(:spec, %{done?: true} = entry, socket) do
    source =
      consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

    name =
      entry.client_name
      |> Path.rootname()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9-]+/, "-")

    case Actuator.ApiSpecs.upsert_content(name, source) do
      {:ok, spec} ->
        {:noreply,
         step(socket, fn loop ->
           catalog = Catalog.load(loop.catalog.path) |> Catalog.with_stored()
           Loop.prompt(%{loop | catalog: catalog}, "api", "target #{spec.name}")
         end)}

      {:error, changeset} ->
        {:noreply,
         assign(socket, :loop, Loop.bus(socket.assigns.loop, "upload", first_error(changeset)))}
    end
  end

  defp spec_uploaded(:spec, _entry, socket), do: {:noreply, socket}

  # A YANG module dropped on the model pane: stored under the name it
  # declares, next to the admin's modules, then imported.
  # sobelow_skip ["Traversal.FileModule"]
  defp module_uploaded(:module, %{done?: true} = entry, socket) do
    source =
      consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

    case Actuator.YangModules.upsert_source(source) do
      {:ok, m} ->
        {:noreply,
         step(socket, fn loop ->
           catalog = Catalog.load(loop.catalog.path) |> Catalog.with_stored()
           Loop.prompt(%{loop | catalog: catalog}, "model", "import #{m.name}")
         end)}

      {:error, changeset} ->
        {:noreply,
         assign(socket, :loop, Loop.bus(socket.assigns.loop, "upload", first_error(changeset)))}
    end
  end

  defp module_uploaded(:module, _entry, socket), do: {:noreply, socket}

  # ── events ──

  @impl true
  def handle_event("spec-upload", _params, socket), do: {:noreply, socket}
  def handle_event("module-upload", _params, socket), do: {:noreply, socket}

  def handle_event("say", %{"text" => text}, socket),
    do: {:noreply, step(socket, &Loop.say(&1, text))}

  def handle_event("edit", %{"buffer" => buffer, "text" => text} = params, socket),
    do:
      {:noreply,
       step(socket, &Loop.edited(&1, buffer, text),
         except: buffer,
         seq: params["seq"],
         sent: text
       )}

  def handle_event("prompt", %{"pane" => pane, "line" => line}, socket),
    do: {:noreply, step(socket, &Loop.prompt(&1, pane, line))}

  def handle_event("tab:" <> pane, %{"id" => id}, socket),
    do: {:noreply, assign(socket, :tabs, Map.put(socket.assigns.tabs, pane, id))}

  def handle_event("save", _params, socket) do
    loop = socket.assigns.loop
    name = loop.record.name || "untitled"

    if Regex.match?(@name, name) do
      dir = Path.join(artifacts_dir(), name)
      file = Path.join(dir, "author.tcl")

      with :ok <- File.mkdir_p(dir), :ok <- File.write(file, Record.encode(loop.record)) do
        {:noreply, assign(socket, :loop, Loop.bus(loop, "save", file))}
      else
        {:error, posix} ->
          {:noreply,
           assign(
             socket,
             :loop,
             Loop.bus(loop, "save", "cannot write #{file}: #{:file.format_error(posix)}")
           )}
      end
    else
      {:noreply, assign(socket, :loop, Loop.bus(loop, "save", "#{name}: not a package name"))}
    end
  end

  def handle_event("accept", %{"accept" => accept}, socket) do
    loop = socket.assigns.loop
    name = loop.record.name || "untitled"

    author =
      accept["author"]
      |> to_string()
      |> String.trim()
      |> blank(List.first(socket.assigns.principals) || "system")

    dir = accept["artifacts_dir"] |> to_string() |> String.trim()

    opts =
      [author: author, extra: Loop.extra(loop)] ++
        if(dir == "", do: [], else: [artifacts_dir: Path.join(dir, name)])

    case Session.accept(loop.projection, name, loop.catalog, opts) do
      {:ok, version} ->
        {:noreply,
         socket
         |> put_flash(:info, "Accepted #{name} as draft version #{version.number}.")
         |> push_navigate(to: ~p"/admin/deployments")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :loop, Loop.bus(loop, "accept", first_error(changeset)))}

      {:error, reasons} when is_list(reasons) ->
        {:noreply,
         assign(
           socket,
           :loop,
           Enum.reduce(Enum.reverse(reasons), loop, &Loop.bus(&2, "accept", &1))
         )}
    end
  end

  defp first_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp blank("", default), do: default
  defp blank(v, _), do: v

  # One loop step: run it, push every buffer that changed to its hook. A
  # module the loop created or edited is stored next to the admin's modules.
  defp step(socket, f, opts \\ []) do
    before = socket.assigns.loop
    loop = f.(before)
    except = opts[:except]

    loop =
      Enum.reduce(loop.catalog.modules, loop, fn {name, source}, loop ->
        case before.catalog.modules[name] do
          ^source ->
            loop

          _ ->
            case Actuator.YangModules.upsert_source(source) do
              {:ok, _} -> loop
              {:error, cs} -> Loop.bus(loop, "model:#{name}", "not stored: " <> first_error(cs))
            end
        end
      end)

    socket =
      Enum.reduce(loop.buffers, socket, fn {key, text}, socket ->
        cond do
          key == except ->
            # The edited buffer gets its text back only when the loop changed it; marks and lints always, with the edit's sequence number.
            push_event(socket, "buffer", %{
              buffer: key,
              text: if(text == opts[:sent], do: nil, else: text),
              marks: marks(loop, key),
              lints: lints(loop, key),
              seq: opts[:seq]
            })

          text != before.buffers[key] or lints(loop, key) != lints(before, key) or
              (key == "rule" and loop.marks != before.marks) ->
            push_event(socket, "buffer", %{
              buffer: key,
              text: text,
              marks: marks(loop, key),
              lints: lints(loop, key)
            })

          true ->
            socket
        end
      end)

    new_module = Enum.find(loop.record.imports, &(&1 not in before.record.imports))

    tabs =
      cond do
        loop.record.name != before.record.name ->
          Map.put(socket.assigns.tabs, "model", "model:#{loop.record.name}")

        new_module && Map.has_key?(loop.buffers, "model:#{new_module}") ->
          Map.put(socket.assigns.tabs, "model", "model:#{new_module}")

        true ->
          socket.assigns.tabs
      end

    socket |> assign(:loop, loop) |> assign(:tabs, tabs)
  end

  defp marks(%Loop{marks: marks}, "rule"), do: Enum.map(marks, &Tuple.to_list/1)
  defp marks(_, _), do: []
  defp lints(%Loop{lints: lints}, key), do: Map.get(lints, key, [])

  # ── render ──

  @impl true
  def render(assigns) do
    loop = assigns.loop
    pkg = loop.record.name || "untitled"

    modules =
      Enum.filter(Map.keys(loop.buffers), &String.starts_with?(&1, "model:"))
      |> Enum.sort_by(&(&1 != "model:#{pkg}"))

    assigns =
      assigns
      |> assign(:pkg, pkg)
      |> assign(:modules, modules)
      |> assign(
        :model_tabs,
        Enum.map(modules, &%{id: &1, label: String.replace_prefix(&1, "model:", "") <> ".yang"})
      )
      |> assign(:bus, Enum.take(loop.bus, 3))
      |> assign(:net, loop.projection && loop.projection.net)
      |> assign(
        :marking,
        (loop.projection && loop.projection.simulation && loop.projection.simulation.marking) ||
          %{}
      )
      |> assign(:labels, Map.new(loop.rows, &{&1.transition, "#{&1.spec}:#{&1.operation_id}"}))
      |> assign(:panes, @panes)

    ~H"""
    <Layouts.app flash={@flash} section={:authoring}>
      <div id="author-head">
        <span class="ds-label">AUTHOR · {@pkg}</span>
        <span class="ds-label">target <b>{@loop.record.target || "none"}</b></span>
        <span id="bus" title="the loop: which buffer spoke, what changed">
          <%= for m <- Enum.reverse(@bus) do %>
            <b>{m.origin}</b> → {m.text} &nbsp;·&nbsp;
          <% end %>
        </span>
        <.form for={@accept} id="accept-form" phx-submit="accept" class="flex items-center gap-2">
          <input
            type="text"
            name="accept[author]"
            value={@accept[:author].value}
            placeholder="author"
            list="author-principals"
            class="ds-input"
            style="width:8rem"
          />
          <datalist id="author-principals"><option :for={p <- @principals} value={p} /></datalist>
          <input type="hidden" name="accept[artifacts_dir]" value={@accept[:artifacts_dir].value} />
          <.button id="save" type="button" variant={:ghost} phx-click="save">save</.button>
          <.button id="accept" type="submit" variant={:primary}>accept</.button>
        </.form>
      </div>

      <div id="author">
        <section class="pane" id="pane-api">
          <.tabs id="tabs-api" tabs={@panes["api"]} active={@tabs["api"]} select="tab:api" />
          <div class="body">
            <.buffer
              :for={id <- ~w(inbound inbound-spec outbound)}
              id={id}
              loop={@loop}
              hidden={@tabs["api"] != id}
              lang={if id == "inbound-spec", do: "json", else: "text"}
              readonly={id != "inbound-spec"}
            />
            <form id="spec-upload" phx-change="spec-upload" hidden={@tabs["api"] != "outbound"}>
              <.file_drop
                upload={@uploads.spec}
                label="New API spec: drop it or choose a file"
                hint={"json · yaml · stored with the admin's specs · up to #{div(@uploads.spec.max_file_size, 1_000_000)} MB"}
              />
            </form>
            <.prompt
              pane="api"
              placeholder="/t/name · field name type · drop name · target spec"
              options={Enum.map(Map.keys(@loop.catalog.specs) |> Enum.sort(), &"target #{&1}")}
            />
          </div>
        </section>

        <section class="pane" id="pane-ide">
          <.tabs id="tabs-ide" tabs={@panes["ide"]} active={@tabs["ide"]} select="tab:ide" />
          <div class="body">
            <.buffer id="transcript" loop={@loop} hidden={@tabs["ide"] != "transcript"} lang="text" />
            <form id="omni" phx-submit="say" hidden={@tabs["ide"] != "transcript"}>
              <span class="mic" title="voice"></span>
              <input name="text" autocomplete="off" placeholder="say what should happen…" />
            </form>
            <.buffer id="rule" loop={@loop} hidden={@tabs["ide"] != "rule"} lang="rule" />
            <.prompt
              :if={@tabs["ide"] == "rule"}
              pane="ide"
              placeholder="[MOD::verb ?arg] · when EVENT [for 5min] · target spec · import module"
            />
          </div>
        </section>

        <section class="pane" id="pane-model">
          <.tabs id="tabs-model" tabs={@model_tabs} active={@tabs["model"]} select="tab:model" />
          <div class="body">
            <.buffer
              :for={m <- @modules}
              id={m}
              loop={@loop}
              hidden={@tabs["model"] != m}
              lang="yang"
            />
            <form
              id="module-upload"
              phx-change="module-upload"
              hidden={@tabs["model"] != "model:#{@pkg}"}
            >
              <.file_drop
                upload={@uploads.module}
                label="New YANG module: drop it or choose a file"
                hint="yang · stored with the admin's modules, then imported"
              />
            </form>
            <.prompt
              pane={@tabs["model"]}
              placeholder="leaf name { type t; } · namespace NAME · import module · module name (new)"
              options={Enum.map(Map.keys(@loop.catalog.modules) |> Enum.sort(), &"import #{&1}")}
            />
          </div>
        </section>

        <section class="pane" id="pane-action">
          <.tabs
            id="tabs-action"
            tabs={@panes["action"]}
            active={@tabs["action"]}
            select="tab:action"
          />
          <div class="body">
            <div id="author-net" hidden={@tabs["action"] != "graph"}>
              <.net :if={@net} id="author-net-svg" net={@net} marking={@marking} bindings={@labels} />
              <p :if={is_nil(@net)} class="ds-label">the net does not parse; see the text tab</p>
            </div>
            <.buffer id="cpn" loop={@loop} hidden={@tabs["action"] != "cpn"} lang="cpn" />
            <.prompt
              pane="action"
              placeholder="transition name { in {p r} out {q $r} } · guard step {expr}"
            />
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :loop, Loop, required: true
  attr :hidden, :boolean, default: false
  attr :lang, :string, default: "text"
  attr :readonly, :boolean, default: false

  defp buffer(assigns) do
    loop = assigns.loop
    id = assigns.id

    assigns =
      assigns
      |> assign(:text, Map.get(loop.buffers, id, ""))
      |> assign(:marks, Jason.encode!(marks(loop, id)))
      |> assign(:lints, Jason.encode!(lints(loop, id)))

    ~H"""
    <div id={"wrap-#{@id}"} class="bufwrap" hidden={@hidden}>
      <pre
        id={"buf-#{@id}"}
        class="buf"
        phx-hook="Buffer"
        phx-update="ignore"
        data-buffer={@id}
        data-lang={@lang}
        data-text={@text}
        data-marks={@marks}
        data-lints={@lints}
        data-readonly={@readonly && "1"}
      ></pre>
    </div>
    """
  end

  attr :pane, :string, required: true
  attr :placeholder, :string, default: ""
  attr :options, :list, default: [], doc: "completions offered by the browser (a datalist)"

  defp prompt(assigns) do
    assigns = assign(assigns, :id, "prompt-#{String.replace(assigns.pane, ":", "-")}")

    ~H"""
    <form id={@id} class="prompt" phx-submit="prompt">
      <input type="hidden" name="pane" value={@pane} />
      <span class="mark">▶</span>
      <input
        name="line"
        autocomplete="off"
        placeholder={@placeholder}
        list={@options != [] && "#{@id}-options"}
      />
      <datalist :if={@options != []} id={"#{@id}-options"}>
        <option :for={o <- @options} value={o} />
      </datalist>
    </form>
    """
  end
end
