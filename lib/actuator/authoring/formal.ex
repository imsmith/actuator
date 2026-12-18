defmodule Actuator.Authoring.Formal do
  @moduledoc """
  CommonRule facts and the nominal Anemos call sequence for a Markdown chain.
  Never infer deontic force from prose or flatten a custom net into a sequence.
  """
  alias Actuator.Authoring.{Namespaces, Policy, Rule}

  def project(p, name) do
    with true <- is_nil(p.document.cpn) && p.templates != [] && p.diagnostics == [],
         true <- Regex.match?(~r/^[a-z][a-z0-9-]*$/, name),
         true <- Enum.all?(p.templates, &complete?/1) do
      lines = Enum.with_index(p.templates, 1)
      policies = Enum.map(lines, &fact(&1, name)) |> ExCommonrule.encode_all()
      body = Enum.map_join(lines, "\n", &commands(&1, name))

      rule = """
      rule #{name} {
        context actuator.#{String.replace(name, "-", "_")}

        when CMD_#{Policy.event_name(name)} {
      #{body}
        }
      }
      """

      with {:ok, _} <- ExCommonrule.parse_all(policies), [] <- Rule.lint(rule) do
        %{rule: rule, policies: policies}
      else
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  @doc "Apply changed Anemos arguments only if the complete rule round-trips."
  def apply_rule(p, name, text, catalog) do
    with %{rule: original} <- project(p, name),
         [] <- Rule.lint(text),
         {:ok, source} <- apply_calls(p, original, text),
         %{rule: check} <- project(Actuator.Authoring.Session.evaluate(source, catalog), name),
         true <- String.trim(check) == String.trim(text) do
      {:ok, source}
    else
      [%{msg: msg} | _] ->
        {:error, msg}

      _ ->
        {:error,
         "Only action arguments can change here. Keep snapshot arguments in sync. Edit the action model for structural changes."}
    end
  end

  defp apply_calls(p, original, text) do
    lines = String.split(text, "\n")

    calls =
      Rule.parse(original).handlers |> Enum.flat_map(& &1.cmds) |> Enum.filter(&is_nil(&1.bind))

    if length(calls) == length(p.templates) do
      Enum.zip(p.templates, calls)
      |> Enum.reduce_while({:ok, p.markdown}, fn {{a, t, bindings, _}, cmd}, {:ok, source} ->
        line = Enum.at(lines, cmd.line - 1, "")
        args = Regex.scan(~r/"[^"]*"|\?[\w-]+/, line) |> List.flatten()
        body = Actuator.Authoring.Workbench.step_body(source, a.name)

        updated =
          Enum.zip(t.slots, args)
          |> Enum.reduce(body, fn {slot, value}, acc ->
            field = String.replace_prefix(value, "?", "$")

            if String.replace_prefix(value, "?", "") == bindings[slot.name] do
              acc
            else
              pattern = ~r/^[ \t]*#{Regex.escape(slot.name)}[ \t]*:.*$/m
              entry = "#{slot.name}: #{field}"

              if Regex.match?(pattern, acc),
                do: Regex.replace(pattern, acc, fn _ -> entry end),
                else: acc <> "\n" <> entry
            end
          end)

        if updated == body do
          {:cont, {:ok, source}}
        else
          case Actuator.Authoring.Workbench.edit_step(source, a.name, updated) do
            {:ok, next} -> {:cont, {:ok, next}}
            _ -> {:halt, :error}
          end
        end
      end)
    end
  end

  defp complete?({_, nil, _, _}), do: false

  defp complete?({_, t, bindings, snap}) do
    Enum.all?(Enum.reject([t, snap], &is_nil/1), fn template ->
      Regex.match?(~r/^[\w-]+$/, template.operation) and
        Enum.all?(template.slots, &is_binary(bindings[&1.name]))
    end)
  end

  defp fact({{a, t, bindings, snapshot}, i}, name) do
    doc = %Actuator.Authoring.Document{actions: [a]}
    call = Actuator.Authoring.Derive.statement(doc, [{a, t, bindings, snapshot}])
    statement = "Step #{i} (#{a.name}) calls #{t.spec}.#{t.operation}"

    %ExCommonrule.Policy{
      modality: :known,
      statement: statement,
      reference: "urn:actuator:#{name}##{i}",
      result: Policy.uuid(name <> call <> statement),
      scope: "actuator." <> String.replace(name, "-", "_"),
      justified_by: ["spec:#{t.method} #{t.path}"]
    }
  end

  defp commands({{a, t, bindings, snapshot}, i}, name) do
    before = if snapshot, do: "    set prior_#{i} = #{call(snapshot, bindings)}\n", else: ""
    "    ; #{a.name} · urn:actuator:#{name}##{i}\n" <> before <> "    " <> call(t, bindings)
  end

  defp call(t, bindings) do
    args =
      Enum.map_join(t.slots, "", fn slot ->
        case bindings[slot.name] do
          "\"" <> _ = literal -> " " <> literal
          field -> " ?" <> field
        end
      end)

    "[#{Namespaces.of(t.spec, nil)}::#{t.operation}#{args}]"
  end
end
