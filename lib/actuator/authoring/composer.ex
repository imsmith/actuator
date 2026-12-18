defmodule Actuator.Authoring.Composer do
  @moduledoc "Project an OpenAPI operation into editable policy source, preserving prior steps."
  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Authoring.{Derive, Document, Template}

  def operation(catalog, spec, id) do
    doc = catalog.specs[spec] || %{}
    ops = ApiSpec.operations(doc)
    op = Enum.find(ops, &(&1.id == id)) || List.first(ops)
    template = if op, do: Template.from_operation(spec, doc, op)
    reads = for o <- ops, o.method == "get", do: o.id

    %{
      models: models(template),
      warning: unsupported(template, doc),
      spec: spec,
      ops: ops,
      template: template,
      reads: reads,
      document: doc
    }
  end

  # A single operation is a reusable one-transition net. The caller may
  # replace its input names or bind constants before composing the policy.
  defp models(nil), do: nil

  defp models(t) do
    fields = for slot <- t.slots, do: {slot.name, "input-" <> slot.name}
    terms = Map.new(t.slots, &{"input-" <> &1.name, type(&1.schema)})

    if Enum.all?(fields, fn {key, term} -> identifier?(key) && terms[term] end) do
      doc = %Document{name: "source-#{t.spec}", trigger: fields}
      action = %Document.Action{name: "invoke", source: {:fire, t.spec, t.operation}}
      %{yang: Derive.yang(doc, terms), net: Derive.net(doc, [{action, t, %{}, nil}])}
    end
  end

  defp unsupported(nil, _), do: nil

  defp unsupported(t, doc) do
    item = doc["paths"][t.path]
    op = item[t.method]
    body = Template.resolve(op["requestBody"], doc)
    schema = Template.resolve(get_in(body, ["content", "application/json", "schema"]), doc)

    params =
      Enum.map((item["parameters"] || []) ++ (op["parameters"] || []), &Template.resolve(&1, doc))

    cond do
      Enum.any?(params, &(&1["required"] == true && &1["in"] not in ~w(path query))) ->
        "This operation requires a header or cookie binding. Choose an operation with path, query or JSON inputs."

      body && body["required"] && (is_nil(schema) || !is_list(schema["required"])) ->
        "This required body needs an explicit JSON object with required properties."

      schema && Enum.any?(~w(oneOf allOf anyOf), &Map.has_key?(schema, &1)) ->
        "Composite JSON schemas need a manual mapping."

      Enum.any?(t.slots, &is_nil(type(&1.schema))) ->
        "This operation requires a nested or unsupported value. Choose one with scalar inputs."

      true ->
        nil
    end
  end

  def type(%{"enum" => [_ | _] = values}) do
    if Enum.all?(values, &(is_binary(&1) and Regex.match?(~r/^[\w.-]+$/, &1))) do
      "type enumeration { " <> Enum.map_join(values, " ", &~s(enum "#{&1}";)) <> " }"
    end
  end

  def type(%{"type" => "integer"}), do: "type int64;"
  def type(%{"type" => "boolean"}), do: "type boolean;"
  def type(%{"format" => "ipv4"}), do: "type inet:ipv4-address;"
  def type(%{"format" => "ipv6"}), do: "type inet:ipv6-address;"
  def type(%{"type" => "string"}), do: "type string;"
  def type(schema) when schema == %{}, do: "type string;"
  def type(_), do: nil

  def add(_, %{warning: warning}, _) when is_binary(warning), do: {:error, warning}

  def add(source, %{template: t, reads: reads} = material, params) do
    doc = Document.parse(source)
    name = params["action"]
    snapshot = params["snapshot"]
    effect = if t.method in ~w(get head options), do: "observe", else: params["effect"]
    slots = Enum.map(t.slots, & &1.name)

    cond do
      source != "" and is_nil(doc.trigger) ->
        {:error, "Restore the trigger block before appending another step."}

      Enum.any?([t.operation, snapshot || ""], &String.contains?(&1, ["\n", "\r"])) ->
        {:error, "Operation names must fit on one line."}

      !identifier?(name) or name in ~w(inbox done) ->
        {:error, "Give the action a name beginning with a letter."}

      Enum.any?(doc.actions, &(&1.name == name)) ->
        {:error, "Use a distinct name for each step."}

      length(slots) != length(Enum.uniq(slots)) ->
        {:error, "Repeated input names need distinct bindings."}

      Enum.any?(slots, &(not Regex.match?(~r/^[\w-]+$/, &1))) ->
        {:error, "This operation has unsupported input names."}

      effect not in ~w(observe tighten relax) or
          (effect == "observe" and t.method not in ~w(get head options)) ->
        {:error, "Choose the effect of this change."}

      effect != "observe" and snapshot not in reads ->
        {:error, "A change needs a GET operation to capture the prior state."}

      effect != "observe" and not compatible_read?(material, snapshot, slots) ->
        {:error,
         "The snapshot needs inputs this action cannot supply. Choose a GET for the same resource."}

      true ->
        with {:ok, fields, bindings} <- inputs(t.slots, params, doc) do
          trigger = Enum.map_join(fields, "", fn {key, _} -> "#{key}: input-#{key}\n" end)

          terms =
            Enum.map_join(fields, "", fn {key, body} ->
              "\n```term input-#{key}\n#{body}\n```\n"
            end)

          base =
            if doc.trigger do
              Regex.replace(
                ~r/^```trigger[ \t]*\r?\n/m,
                source,
                fn header -> header <> trigger end,
                global: false
              )
            else
              "# #{params["policy"]}\n\n```trigger\n#{trigger}```\n\n```scenarios\nevery-action-fires\n```\n"
            end

          snap = if effect == "observe", do: "", else: "snapshot #{snapshot}\n"

          {:ok,
           base <>
             terms <>
             "\n```action #{name}\nfire #{t.spec} #{t.operation}\n#{snap}effect #{effect}\n#{bindings}```\n"}
        end
    end
  end

  defp compatible_read?(material, id, slots) do
    op = Enum.find(material.ops, &(&1.id == id))
    read = Template.from_operation(material.spec, material.document, op)
    is_nil(unsupported(read, material.document)) and Enum.all?(read.slots, &(&1.name in slots))
  end

  defp inputs(slots, params, doc) do
    Enum.reduce_while(Enum.with_index(slots), {:ok, [], ""}, fn {slot, i}, {:ok, fields, lines} ->
      field = String.trim(Map.get(params, "field#{i}", ""))
      fixed = params["fixed#{i}"]
      body = type(slot.schema)
      existing = List.keyfind(doc.trigger || [], field, 0)

      cond do
        !body ->
          {:halt, {:error, "Unsupported schema for #{slot.name}. Use a scalar input."}}

        fixed not in [nil, ""] and fixed in (slot.schema["enum"] || []) ->
          {:cont, {:ok, fields, lines <> ~s(#{slot.name}: "#{fixed}"\n)}}

        !identifier?(field) ->
          {:halt, {:error, "Name the caller field for #{slot.name}."}}

        existing && doc.terms[elem(existing, 1)] != body ->
          {:halt, {:error, "#{field} already has a different type."}}

        List.keymember?(fields, field, 0) and {field, body} not in fields ->
          {:halt, {:error, "Conflicting types for #{field}."}}

        true ->
          new =
            if existing || List.keymember?(fields, field, 0),
              do: fields,
              else: fields ++ [{field, body}]

          {:cont, {:ok, new, lines <> "#{slot.name}: $#{field}\n"}}
      end
    end)
  end

  defp identifier?(s), do: is_binary(s) and Regex.match?(~r/^[a-zA-Z][\w-]*$/, s)
end
