defmodule ActuatorWeb.CoreComponents do
  @moduledoc """
  Actuator's own components on top of `GosUi.Components`.

  gos-ui carries the GRID·OPS design system: tokens, the mark sprite, and the
  component markup. What lives here is the Phoenix side it does not take yet: a
  `Phoenix.HTML.FormField`, a LiveView upload, a stream, a navigating link.
  Every class is the system's (`ds-*`) and every value is a token.
  """
  use Phoenix.Component
  use Gettext, backend: ActuatorWeb.Gettext

  import GosUi.Components, only: [mark: 1, modal: 1]

  alias Phoenix.HTML.Form
  alias Phoenix.LiveView.JS

  @doc """
  A button, or a button-styled link when given `navigate`, `href`, or `patch`.
  Variants and sizes are the system's; `danger` is the only control allowed to
  wear `status/critical`.
  """
  attr :variant, :atom, default: :ghost, values: [:primary, :ghost, :text, :danger]
  attr :size, :atom, default: :md, values: [:sm, :md, :lg]
  attr :icon, :string, default: nil, doc: "a mark id from the sprite"
  attr :type, :string, default: "button"

  attr :rest, :global,
    include: ~w(href navigate patch method disabled form name value phx-disable-with)

  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    assigns =
      assign(assigns, :class, [
        "ds-btn",
        "ds-btn--#{assigns.variant}",
        assigns.size != :md && "ds-btn--#{assigns.size}"
      ])

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@class} {@rest}>
        <.mark :if={@icon} name={@icon} size={16} />
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button type={@type} class={@class} {@rest}>
        <.mark :if={@icon} name={@icon} size={16} />
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  A form field in the system's input anatomy: UPPERCASE label, the control,
  and the error state as border + `m-critical` + message, never color alone.

      <.input field={@form[:name]} label="Name" />
      <.input field={@form[:source]} type="textarea" rows="18" />
      <.input field={@form[:enabled]} type="checkbox" label="Enabled" />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox hidden password select text textarea url)

  attr :field, Phoenix.HTML.FormField, doc: "the form field, for example @form[:email]"
  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, default: [], doc: "options for `Form.options_for_select/2`"

  attr :rest, :global,
    include: ~w(autocomplete disabled list placeholder readonly required rows spellcheck)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="ds-field">
      <input type="hidden" name={@name} value="false" disabled={@rest[:disabled]} />
      <label class="ds-check">
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          class="ds-check__input"
          {@rest}
        />
        <span class="ds-check__box" aria-hidden="true">
          <.mark name="m-low" size={14} class="ds-check__mark" />
        </span>
        <span :if={@label}>{@label}</span>
      </label>
      <.field_errors errors={@errors} />
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class={["ds-field", @errors != [] && "ds-field--error"]}>
      <label :if={@label} class="ds-field__label" for={@id}>{@label}</label>
      <div class="ds-select__wrap">
        <select
          id={@id}
          name={@name}
          class="ds-select"
          aria-invalid={@errors != [] && "true"}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Form.options_for_select(@options, @value)}
        </select>
        <span class="ds-select__chevron"><.mark name="m-chevron" size={16} /></span>
      </div>
      <.field_errors errors={@errors} />
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class={["ds-field", @errors != [] && "ds-field--error"]}>
      <label :if={@label} class="ds-field__label" for={@id}>{@label}</label>
      <div class="ds-field__wrap">
        <textarea
          id={@id}
          name={@name}
          class="ds-input ds-textarea"
          aria-invalid={@errors != [] && "true"}
          {@rest}
        >{Form.normalize_value("textarea", @value)}</textarea>
      </div>
      <.field_errors errors={@errors} />
    </div>
    """
  end

  def input(assigns) do
    ~H"""
    <div class={["ds-field", @errors != [] && "ds-field--error"]}>
      <label :if={@label} class="ds-field__label" for={@id}>{@label}</label>
      <div class="ds-field__wrap">
        <input
          type={@type}
          id={@id}
          name={@name}
          value={Form.normalize_value(@type, @value)}
          class="ds-input"
          aria-invalid={@errors != [] && "true"}
          {@rest}
        />
      </div>
      <.field_errors errors={@errors} />
    </div>
    """
  end

  attr :errors, :list, required: true

  defp field_errors(assigns) do
    ~H"""
    <div :for={msg <- @errors} class="ds-field__msg">
      <.mark name="m-critical" size={12} label="Error" />
      <span>{msg}</span>
    </div>
    """
  end

  @doc """
  The system's file drop around a real `<input type=file>`: a dashed target,
  `m-upload`, a title, and the hint line the system requires. The file is
  uploaded as soon as it is chosen or dropped; the owning LiveView reads it in
  its `:progress` callback.

      <.file_drop upload={@uploads.file} />
  """
  attr :upload, Phoenix.LiveView.UploadConfig, required: true
  attr :label, :string, default: "Drop a file or choose one"
  attr :hint, :string, default: nil, doc: "what is accepted; defaults to the size limit"

  def file_drop(assigns) do
    assigns =
      assign_new(assigns, :hint, fn ->
        "any text file · up to #{div(assigns.upload.max_file_size, 1_000_000)} MB"
      end)

    ~H"""
    <div class="ds-field">
      <label class="ds-drop" id={"#{@upload.ref}-drop"} phx-drop-target={@upload.ref}>
        <.mark name="m-upload" size={24} />
        <span class="ds-drop__title">{@label}</span>
        <span>{@hint}</span>
        <.live_file_input upload={@upload} class="ds-drop__input" />
      </label>
      <ul :if={@upload.entries != []} class="ds-drop__files">
        <li :for={entry <- @upload.entries}>
          <.mark name={if(entry.done?, do: "m-check", else: "m-refresh")} size={12} />
          {entry.client_name}
          <progress :if={!entry.done?} class="ds-progress" value={entry.progress} max="100"></progress>
        </li>
      </ul>
      <.field_errors errors={drop_errors(@upload)} />
    </div>
    """
  end

  defp drop_errors(upload) do
    Enum.map(upload_errors(upload), &upload_error/1) ++
      for entry <- upload.entries,
          err <- upload_errors(upload, entry),
          do: "#{entry.client_name}: #{upload_error(err)}"
  end

  defp upload_error(:too_large), do: "file is too large"
  defp upload_error(:not_accepted), do: "file type is not accepted"
  defp upload_error(:too_many_files), do: "one file at a time"
  defp upload_error(other), do: to_string(other)

  @doc """
  A code block with a head row and a copy button. The copy swaps glyph and
  word for two seconds, never color alone.

      <.code_block id="source" title="cpn-spec 1.0" code={@transducer.source} />
  """
  attr :id, :string, required: true
  attr :title, :string, default: nil
  attr :code, :string, required: true

  def code_block(assigns) do
    ~H"""
    <div class="ds-code" id={@id}>
      <div class="ds-code__head">
        <span>{@title}</span>
        <button
          type="button"
          class="ds-copy"
          id={"#{@id}-copy"}
          phx-hook=".Copy"
          phx-update="ignore"
          data-target={"#{@id}-pre"}
        >
          <.mark name="m-copy" size={14} /><span>copy</span>
        </button>
      </div>
      <pre id={"#{@id}-pre"}>{@code}</pre>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Copy">
      export default {
        mounted() {
          this.el.addEventListener("click", () => {
            const pre = document.getElementById(this.el.dataset.target)
            navigator.clipboard.writeText(pre.innerText).then(() => {
              const word = this.el.querySelector("span")
              const use = this.el.querySelector("use")
              word.textContent = "copied"
              use.setAttribute("href", "#m-check")
              setTimeout(() => {
                word.textContent = "copy"
                use.setAttribute("href", "#m-copy")
              }, 2000)
            })
          })
        }
      }
    </script>
    """
  end

  @doc """
  The page header: an h1, optional actions on the right, optional subtitle.
  """
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class="mb-6 flex flex-wrap items-center gap-4">
      <h1 style="font-size:var(--text-h3)">{render_slot(@inner_block)}</h1>
      <div :if={@actions != []} class="ml-auto flex gap-2">{render_slot(@actions)}</div>
      <p
        :if={@subtitle != []}
        class="basis-full"
        style="margin:0;color:var(--muted);font-size:var(--text-small)"
      >
        {render_slot(@subtitle)}
      </p>
    </header>
    """
  end

  @doc """
  An instance's lifecycle state as a chrome tag: glyph + word. Lifecycle is
  not a severity, so this is not the status badge; `<.status_badge>` is for
  health.
  """
  attr :state, :any,
    required: true,
    doc: "instance lifecycle atom, :enabled | :disabled, a job status string, or nil"

  # state => {icon, accent?}
  @tags %{
    "queued" => {"m-system", true},
    "running" => {"m-run", true},
    "pending_approval" => {"m-lock", true},
    "contained" => {"m-check", false},
    "reversed" => {"m-refresh", false},
    "failed" => {"m-critical", false},
    "rejected" => {"m-critical", false},
    "restored" => {"m-refresh", false},
    running: {"m-run", true},
    busy: {"m-refresh", true},
    quiescent: {"m-check", false},
    enabled: {"m-run", true},
    disabled: {"m-system", false}
  }

  def state_tag(assigns) do
    {icon, accent} = Map.get(@tags, assigns.state, {"m-system", false})
    word = to_string(assigns.state || "stopped")
    assigns = assign(assigns, icon: icon, word: word, accent: accent)

    ~H"""
    <span class={["ds-tag", @accent && "ds-tag--accent"]} data-role="status">
      <.mark name={@icon} size={12} />
      <span>{@word}</span>
    </span>
    """
  end

  @doc """
  The system's table over a list or a LiveView stream, with a DOM id per row
  and the empty state as one full-width row.

      <.table id="transducers" rows={@streams.transducers}>
        <:col :let={{_id, t}} label="Name">{t.name}</:col>
        <:empty>No transducers.</:empty>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :any, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"
  attr :density, :atom, default: :compact, values: [:comfortable, :compact, :dense]

  slot :col, required: true do
    attr :label, :string
  end

  slot :action, doc: "the slot for showing user actions in the last table column"
  slot :empty, doc: "rendered as the only row when there are no rows"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <table class={["ds-table", @density != :comfortable && "ds-table--#{@density}"]}>
      <thead>
        <tr>
          <th :for={col <- @col} scope="col" class="ds-table__th">{col[:label]}</th>
          <th :if={@action != []} scope="col" class="ds-table__th">
            <span class="sr-only">{gettext("Actions")}</span>
          </th>
        </tr>
      </thead>
      <tbody id={@id} phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}>
        <tr
          :for={row <- @rows}
          id={@row_id && @row_id.(row)}
          class={["ds-table__row", @row_click && "ds-table__row--interactive"]}
        >
          <td :for={col <- @col} class="ds-table__td" phx-click={@row_click && @row_click.(row)}>
            {render_slot(col, row)}
          </td>
          <td :if={@action != []} class="ds-table__td" style="width:0;white-space:nowrap">
            <div class="flex gap-2">
              <%= for action <- @action do %>
                {render_slot(action, row)}
              <% end %>
            </div>
          </td>
        </tr>
        <tr :if={@empty != []} id={"#{@id}-empty"} class="hidden only:table-row">
          <td class="ds-table__td ds-table__state" colspan={length(@col) + 1}>
            {render_slot(@empty)}
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  @doc """
  The destructive-confirm flow: names the target, states the consequence and
  irreversibility, and gates the verb button on typing the name. The owner
  handles `confirm-name` (`%{"name" => typed}`), `cancel-delete`, and `delete`.
  """
  attr :name, :string, required: true
  attr :consequence, :string, required: true
  attr :typed, :string, default: ""

  def delete_modal(assigns) do
    ~H"""
    <.modal
      id="delete-modal"
      show
      destructive
      title={"Delete #{@name}?"}
      on_cancel={JS.push("cancel-delete")}
    >
      <p style="margin:0 0 var(--space-2)">{@consequence} This can't be undone.</p>
      <form id="delete-confirm" phx-change="confirm-name" phx-submit="delete">
        <div class="ds-field">
          <label class="ds-field__label" for="delete-confirm-name">Type the name to confirm</label>
          <div class="ds-field__wrap">
            <input
              id="delete-confirm-name"
              name="name"
              value={@typed}
              class="ds-input"
              autocomplete="off"
              placeholder={@name}
            />
          </div>
        </div>
      </form>
      <:footer>
        <.button phx-click="cancel-delete">Cancel</.button>
        <.button
          variant={:danger}
          icon="m-delete"
          type="submit"
          form="delete-confirm"
          disabled={@typed != @name}
        >
          Delete
        </.button>
      </:footer>
    </.modal>
    """
  end

  @doc """
  An OpenAPI 3 document the way Swagger UI reads it: one row per operation —
  method badge, path, summary — each opening onto its description, parameters,
  request schema and responses. `$ref`s resolve against the document's own
  components. `raw` optionally keeps the document's JSON one click away.
  """
  attr :doc, :map, required: true
  attr :raw, :string, default: nil, doc: "the document encoded, under a collapsed Raw toggle"
  attr :id, :string, default: nil

  def api_doc(assigns) do
    paths = if is_map(assigns.doc), do: assigns.doc["paths"] || %{}, else: %{}
    assigns = assign(assigns, paths: paths)

    ~H"""
    <div class="ad" id={@id}>
      <%= for {path, item} <- Enum.sort(@paths),
              {method, op} <- Enum.sort(item),
              method in ~w(get put post delete options head patch trace),
              is_map(op) do %>
        <.ad_operation doc={@doc} method={method} path={path} op={op} />
      <% end %>
      <details :if={@raw} class="ad-raw">
        <summary>Raw document</summary>
        <pre>{@raw}</pre>
      </details>
    </div>
    """
  end

  defp ad_operation(assigns) do
    ~H"""
    <details class="ad-op">
      <summary>
        <span class={["ad-method", "ad-method-#{@method}"]}>{String.upcase(@method)}</span>
        <code class="ad-path">{@path}</code>
        <span class="ad-summary">{@op["summary"] || ""}</span>
        <code :if={@op["operationId"]} class="ad-opid">{@op["operationId"]}</code>
      </summary>
      <div class="ad-op-body">
        <p :if={@op["description"]} class="ad-desc">{@op["description"]}</p>
        <.ad_security :if={ad_present?(@op["security"])} security={@op["security"]} doc={@doc} />
        <.ad_params :if={ad_present?(@op["parameters"])} params={@op["parameters"]} doc={@doc} />
        <.ad_request :if={ad_present?(@op["requestBody"])} body={@op["requestBody"]} doc={@doc} />
        <.ad_responses :if={ad_present?(@op["responses"])} responses={@op["responses"]} doc={@doc} />
      </div>
    </details>
    """
  end

  defp ad_security(assigns) do
    schemes =
      for req <- assigns.security,
          {name, _scopes} <- req,
          scheme = get_in(assigns.doc, ["components", "securitySchemes", name]),
          is_map(scheme) do
        %{name: name, scheme: scheme}
      end

    assigns = assign(assigns, schemes: schemes)

    ~H"""
    <p :if={@schemes != []} class="ad-security">
      Authorization:
      <span :for={s <- @schemes}>
        <code>{s.scheme["scheme"] || s.name}</code>
        · {s.name}<span :if={s.scheme["description"]}> — {s.scheme["description"]}</span>
      </span>
    </p>
    """
  end

  defp ad_params(assigns) do
    ~H"""
    <div class="ad-section">
      <p class="ad-label">Parameters</p>
      <table class="ad-table">
        <thead>
          <tr>
            <th>Name</th>
            <th>In</th>
            <th>Type</th>
            <th>Required</th>
            <th>Description</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={param <- @params}>
            <td><code>{param["name"]}</code></td>
            <td>{param["in"]}</td>
            <td>
              {ad_type_text(param["schema"] || %{})}
              <span :for={value <- (param["schema"] || %{})["enum"] || []} class="ad-enum">{value}</span>
            </td>
            <td class={param["required"] && "ad-req"}>
              {if param["required"], do: "required", else: "—"}
            </td>
            <td>{param["description"] || ""}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp ad_request(assigns) do
    ~H"""
    <div class="ad-section">
      <p class="ad-label">
        Request body <span :if={@body["required"]} class="ad-req">required</span>
      </p>
      <%= for {ctype, media} <- @body["content"] || %{} do %>
        <p class="ad-ctype">{ctype}</p>
        <.ad_schema :if={media["schema"]} schema={media["schema"]} doc={@doc} depth={0} />
        <details :if={media["example"]} class="ad-example">
          <summary>Example value</summary>
          <pre>{Jason.encode!(media["example"], pretty: true)}</pre>
        </details>
      <% end %>
    </div>
    """
  end

  defp ad_responses(assigns) do
    ~H"""
    <div class="ad-section">
      <p class="ad-label">Responses</p>
      <%= for {status, resp} <- Enum.sort(@responses) do %>
        <% resolved = ad_resolve(@doc, resp) %>
        <div class="ad-response">
          <span class={["ad-status", "ad-status-#{ad_family(status)}"]}>{status}</span>
          <div class="ad-response-body">
            <p :if={resolved["description"]}>{resolved["description"]}</p>
            <%= for {_ctype, media} <- resolved["content"] || %{} do %>
              <.ad_schema :if={media["schema"]} schema={media["schema"]} doc={@doc} depth={0} />
            <% end %>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  @ad_max_depth 3

  defp ad_schema(assigns) do
    assigns = assign(assigns, :max_depth, @ad_max_depth)

    ~H"""
    <%= if @depth > @max_depth do %>
      <p class="ad-muted">(nested schema)</p>
    <% else %>
      <%= case ad_schema_kind(@schema) do %>
        <% {:ref, ref} -> %>
          <%= case ad_ref_target(@doc, ref) do %>
            <% nil -> %>
              <code class="ad-ref">{ad_ref_name(ref)}</code>
            <% target -> %>
              <.ad_schema schema={target} doc={@doc} depth={@depth + 1} />
          <% end %>
        <% {:anyof, variants} -> %>
          <div class="ad-anyof">
            <p class="ad-label">one of</p>
            <div :for={variant <- variants} class="ad-variant">
              <p class="ad-variant-title">{variant["title"] || ad_type_text(variant)}</p>
              <.ad_schema
                schema={Map.delete(variant, "title")}
                doc={@doc}
                depth={@depth + 1}
              />
            </div>
          </div>
        <% {:object, schema} -> %>
          <table class="ad-table">
            <thead>
              <tr>
                <th>Name</th>
                <th>Type</th>
                <th>Description</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={{name, prop} <- Enum.sort(schema["properties"] || %{})}>
                <td>
                  <code>{name}</code>
                  <span :if={name in (schema["required"] || [])} class="ad-req">required</span>
                </td>
                <td>
                  {ad_type_text(prop)}
                  <span :for={value <- prop["enum"] || []} class="ad-enum">{value}</span>
                </td>
                <td>{prop["description"] || ""}</td>
              </tr>
            </tbody>
          </table>
        <% :primitive -> %>
          <p class="ad-muted">{ad_type_text(@schema)}</p>
      <% end %>
    <% end %>
    """
  end

  defp ad_present?(nil), do: false
  defp ad_present?([]), do: false
  defp ad_present?(%{} = map), do: map_size(map) > 0
  defp ad_present?(_), do: true

  defp ad_schema_kind(%{"$ref" => ref}) when is_binary(ref), do: {:ref, ref}

  defp ad_schema_kind(%{"anyOf" => variants}) when is_list(variants) and variants != [],
    do: {:anyof, variants}

  defp ad_schema_kind(%{"type" => "object"} = schema), do: {:object, schema}

  defp ad_schema_kind(%{"properties" => props}) when map_size(props) > 0,
    do: {:object, %{"type" => "object", "properties" => props, "required" => []}}

  defp ad_schema_kind(_), do: :primitive

  defp ad_type_text(%{"$ref" => ref}), do: ad_ref_name(ref)

  defp ad_type_text(%{"anyOf" => variants}) when is_list(variants),
    do:
      "one of (" <>
        Enum.map_join(variants, ", ", &(&1["title"] || ad_type_text(Map.delete(&1, "title")))) <>
        ")"

  defp ad_type_text(%{"type" => "array"} = schema),
    do: "array[" <> ad_type_text(schema["items"] || %{"type" => "any"}) <> "]"

  defp ad_type_text(%{"type" => type} = schema) do
    if format = schema["format"], do: type <> " (" <> format <> ")", else: type
  end

  defp ad_type_text(_), do: "any"

  defp ad_resolve(doc, %{"$ref" => ref}) when is_binary(ref), do: ad_ref_target(doc, ref) || %{}
  defp ad_resolve(_doc, resp) when is_map(resp), do: resp
  defp ad_resolve(_, _), do: %{}

  defp ad_ref_target(doc, "#" <> rest) when is_map(doc),
    do: get_in(doc, String.split(rest, "/", trim: true))

  defp ad_ref_target(_, _), do: nil

  defp ad_ref_name(ref) when is_binary(ref), do: ref |> String.split("/") |> List.last()

  defp ad_family("2" <> _), do: "s2"
  defp ad_family("3" <> _), do: "s3"
  defp ad_family("4" <> _), do: "s4"
  defp ad_family("5" <> _), do: "s5"
  defp ad_family(_), do: "sx"

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(ActuatorWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(ActuatorWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
