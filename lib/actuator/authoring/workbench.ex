defmodule Actuator.Authoring.Workbench do
  @moduledoc "Translate edits from the workbench back into the policy document."
  alias Actuator.Authoring.{Document, Session}
  alias ExYang.Model.{Container, Leaf}

  @trigger ~r/^```trigger[ \t]*\r?\n.*?^```[ \t]*\r?$/ms
  @action ~r/^```action [^\n]+\n.*?^```[ \t]*\r?$/ms
  @net ~r/^```cpn[ \t]*\r?\n.*?^```[ \t]*\r?$/ms

  def intent(source, text) do
    if Regex.match?(~r/^(?:```|# )/m, text) do
      {:error, "Use the Code editor for headings and fenced blocks."}
    else
      doc = Document.parse(source)
      blocks = Regex.scan(~r/^```[^\n]+\n.*?^```[ \t]*\r?$/ms, source) |> List.flatten()

      if (doc.problems == [] and doc.name) &&
           length(blocks) * 2 == length(Regex.scan(~r/^```/m, source)) do
        {:ok, Enum.join(["# " <> doc.name, String.trim(text) | blocks], "\n\n") <> "\n"}
      else
        {:error, "Resolve the source errors before editing the intent."}
      end
    end
  end

  def step_body(source, name) do
    Enum.find_value(Regex.scan(@action, source), "", fn [block] ->
      case String.split(block, "\n", parts: 2) do
        [header, body] ->
          if String.trim(header) == "```action #{name}",
            do: body |> String.trim_trailing() |> String.trim_trailing("```") |> String.trim()

        _ ->
          nil
      end
    end)
  end

  def edit_step(source, name, body) do
    case Document.action_from_text(name, body, 1) do
      {:ok, _, []} ->
        if step_body(source, name) != "" and not String.contains?(body, "```") do
          {:ok,
           Regex.replace(@action, source, fn block ->
             if String.trim(hd(String.split(block, "\n", parts: 2))) == "```action #{name}",
               do: "```action #{name}\n#{String.trim(body)}\n```",
               else: block
           end)}
        else
          {:error, "Select an existing step and enter only its action body."}
        end

      _ ->
        {:error, "Start with fire SPEC OPERATION, then add bindings and the effect."}
    end
  end

  def move(source, name, direction) do
    doc = Document.parse(source)
    index = Enum.find_index(doc.actions, &(&1.name == name))
    blocks = Regex.scan(@action, source) |> List.flatten()

    cond do
      doc.cpn ->
        {:error, "Edit the custom net or restore the derived chain first."}

      is_nil(index) or length(blocks) != length(doc.actions) ->
        {:error, "Check the action blocks."}

      (index + direction) not in 0..(length(blocks) - 1) ->
        {:error, "Already at the end of the sequence."}

      true ->
        a = Enum.at(blocks, index)
        b = Enum.at(blocks, index + direction)

        {:ok,
         Regex.replace(@action, source, fn
           ^a -> b
           ^b -> a
           other -> other
         end)}
    end
  end

  def reset_net(source),
    do: Regex.replace(@net, source, "") |> String.trim_trailing() |> Kernel.<>("\n")

  def apply_net(source, text, catalog) do
    updated = reset_net(source) <> "\n```cpn\n" <> String.trim_trailing(text) <> "\n```\n"

    with false <- String.contains?(text, "```"),
         %{net: %{}, diagnostics: []} <- Session.evaluate(updated, catalog) do
      {:ok, updated}
    else
      %{diagnostics: [reason | _]} -> {:error, reason}
      _ -> {:error, "Enter a valid net using the policy's module, inbox and bound transitions."}
    end
  end

  def rename(source, p, old, new) do
    fields = p.document.trigger || []

    if Regex.match?(~r/^[A-Za-z][\w-]*$/, new) and List.keymember?(fields, old, 0) and
         not List.keymember?(fields, new, 0) do
      updated = List.keyreplace(fields, old, 0, {new, elem(List.keyfind(fields, old, 0), 1)})
      {:ok, rewrite(source, p, updated, %{old => new})}
    else
      {:error, "Choose an existing field and an unused identifier."}
    end
  end

  def apply_yang(source, p, text, catalog) do
    with {:ok, model} <- ExYang.parse(text),
         [%Container{name: "trigger", body: leaves}] <- model.body,
         true <- Enum.all?(leaves, &match?(%Leaf{}, &1)),
         fields = Enum.map(leaves, &{&1.name, &1.type.name}),
         old = p.document.trigger || [],
         removed = Enum.map(old, &elem(&1, 0)) -- Enum.map(fields, &elem(&1, 0)),
         added = Enum.map(fields, &elem(&1, 0)) -- Enum.map(old, &elem(&1, 0)),
         renames =
           if(length(removed) == length(added), do: Map.new(Enum.zip(removed, added)), else: %{}),
         updated = rewrite(source, p, fields, renames),
         updated = Enum.reduce(model.typedefs, updated, &put_term/2),
         projected = Session.evaluate(updated, catalog),
         {:ok, actual} <- ExYang.parse(projected.yang_source),
         true <- ExYang.encode(actual) == ExYang.encode(model) do
      {:ok, updated}
    else
      {:error, reason} ->
        {:error, "YANG: " <> inspect(reason, limit: 4)}

      _ ->
        {:error,
         "Edit trigger leaves and their typedefs. Keep the module name and trigger container."}
    end
  end

  def put_term(typedef, source) do
    {:ok, encoded} = ExYang.encode(typedef)

    body =
      encoded
      |> String.replace(~r/^typedef\s+\S+\s*\{\n?/, "")
      |> String.replace(~r/\n?\}\s*$/, "")
      |> String.replace(~r/^  /m, "")

    block = "```term #{typedef.name}\n#{body}\n```"
    pattern = ~r/^```term #{Regex.escape(typedef.name)}[ \t]*\r?\n.*?^```[ \t]*\r?$/ms

    if Regex.match?(pattern, source),
      do: Regex.replace(pattern, source, fn _ -> block end),
      else: source <> "\n" <> block <> "\n"
  end

  defp rewrite(source, p, fields, renames) do
    trigger =
      "```trigger\n" <>
        Enum.map_join(fields, "", fn {key, term} -> "#{key}: #{term}\n" end) <> "```"

    source = Regex.replace(@trigger, source, fn _ -> trigger end)

    Regex.replace(@action, source, fn block ->
      action = List.first(Document.parse(block).actions) || %Document.Action{}

      bindings =
        Enum.find_value(p.templates, %{}, fn {a, _, b, _} -> if a.name == action.name, do: b end)

      extra =
        for {slot, field} <- bindings,
            Map.has_key?(renames, field),
            !Map.has_key?(action.slots, slot),
            into: "",
            do: "#{slot}: $#{renames[field]}\n"

      updated =
        Regex.replace(~r/^(\s*[\w-]+:\s*\$)([\w-]+)[ \t]*$/m, block, fn _, prefix, field ->
          prefix <> Map.get(renames, field, field)
        end)

      String.replace_suffix(String.trim_trailing(updated), "```", extra <> "```")
    end)
  end
end
