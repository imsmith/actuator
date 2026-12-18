defmodule Actuator.Authoring.Revision do
  @moduledoc "Open an immutable version as an editable workbench document."
  alias Actuator.{Repo, Transducers, Versions, YangModules}
  alias Actuator.Authoring.{Derive, Document, Workbench}
  alias Actuator.Transducers.Binding
  alias Actuator.Versions.Version
  alias ExYang.Model.{Container, Leaf}

  def open(id, catalog) do
    with {n, ""} when n > 0 and n <= 9_223_372_036_854_775_807 <- Integer.parse(id),
         %Version{} = v <- Repo.get(Version, n) |> Repo.preload(:transducer),
         source when is_binary(source) <-
           v.author_record || v.workbench_source || recover(v, catalog) do
      {:ok, %{version: v, source: source, name: v.transducer.name}}
    else
      _ -> :error
    end
  end

  # Before source preservation, generated policies retained their typed net,
  # bindings, statement and Gherkin. Keep a custom net if the chain differs.
  defp recover(v, catalog) do
    net = Versions.net(v)
    bindings = Map.new(Transducers.list_bindings(v), &{&1.transition, &1})

    with [name] <- net.imports,
         %{source: yang} <- YangModules.get_by_name(name),
         {:ok, %{body: [%Container{name: "trigger", body: leaves}]} = model} <- ExYang.parse(yang),
         true <- Enum.all?(leaves, &match?(%Leaf{}, &1)),
         true <- Enum.all?(net.transitions, &Map.has_key?(bindings, &1.name)) do
      fields = Enum.map_join(leaves, "\n", &"#{&1.name}: #{&1.type.name}")

      prose =
        Regex.replace(
          ~r/(?:^|\n\n)When a caller posts a trigger with [^\n]*\z/,
          v.statement || "",
          ""
        )

      source =
        ["# " <> name, prose, fence("trigger", fields)]
        |> Enum.reject(&(&1 == ""))
        |> Enum.join("\n\n")

      source = Enum.reduce(model.typedefs, source <> "\n", &Workbench.put_term/2)
      actions = Enum.map(net.transitions, &action(bindings[&1.name]))

      text =
        Enum.join([String.trim_trailing(source) | actions ++ scenarios(v.scenarios)], "\n\n") <>
          "\n"

      doc = Document.parse(text)

      if String.trim(Derive.net(doc, Derive.resolve_actions(doc, catalog))) ==
           String.trim(v.source),
         do: text,
         else: text <> "\n" <> fence("cpn", String.trim_trailing(v.source)) <> "\n"
    else
      _ -> nil
    end
  end

  defp fence(kind, body), do: "```#{kind}\n#{body}\n```"

  defp action(b) do
    slots =
      for {key, value} <- Binding.slots_map(b) do
        key <> ": " <> if(String.starts_with?(value, ~s(")), do: value, else: "$" <> value)
      end

    lines = [
      "fire #{b.api_spec.name} #{b.operation_id}",
      b.snapshot_operation_id && "snapshot #{b.snapshot_operation_id}",
      "effect #{b.effect}" | slots
    ]

    fence("action " <> b.transition, Enum.join(Enum.reject(lines, &is_nil/1), "\n"))
  end

  defp scenarios(nil), do: []

  defp scenarios(text) do
    for [_, name, body] <-
          Regex.scan(~r/^  Scenario: ([^\n]+)\n(.*?)(?=^  Scenario: |\z)/ms, text) do
      fence("scenario " <> name, String.trim_trailing(body))
    end
  end
end
