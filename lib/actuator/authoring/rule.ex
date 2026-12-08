defmodule Actuator.Authoring.Rule do
  @moduledoc """
  The Anemos rule: policies through the code template, with the segments the
  lens needs; `Anemos.Parser.parse/1` as the lint; and a line-level reading
  of the rule's handlers, commands and conditions that the reverse
  derivations and the action model work from. The `;` notes on `when` lines
  carry the policy reference, which Anemos drops, so the reading is by line.
  """

  alias Actuator.Authoring.{Mustache, Policy}

  @cmd ~r/\[([A-Z][A-Z0-9_]*)::([\w-]+)([^\]]*)\]/

  @type cmd :: %{
          mod: String.t(),
          verb: String.t(),
          args: [String.t()],
          bind: String.t() | nil,
          conds: [String.t()],
          line: pos_integer
        }
  @type handler :: %{
          event: String.t(),
          dwell: String.t() | nil,
          note: String.t() | nil,
          cmds: [cmd],
          conds: [String.t()],
          forbidden: boolean,
          demand: boolean,
          assert: boolean,
          line: pos_integer
        }
  @type doc :: %{name: String.t() | nil, context: String.t() | nil, handlers: [handler]}
  @type lint :: %{line: pos_integer, msg: String.t(), sev: :err}

  @doc "The rule text and its segments."
  @spec render([Policy.policy()], String.t(), %{pkg: String.t(), mod: String.t()}) ::
          {String.t(), [Mustache.segment()]}
  def render(policies, template, ctx) do
    revs =
      for p <- policies,
          not p["forbidden"],
          p["reversible"],
          a <- p["acts"],
          a["get"] != nil,
          uniq: true,
          do: %{"thing" => a["thing"], "put" => a["put"]}

    data = %{
      "pkg" => ctx.pkg,
      "pkg_id" => String.replace(ctx.pkg, "-", "_"),
      "EV" => "CMD_" <> Policy.event_name(ctx.pkg),
      "MOD" => ctx.mod,
      "policies" => policies,
      "revs" => Enum.uniq_by(revs, & &1["thing"])
    }

    Mustache.render_segments(template, data)
  end

  @doc "The Anemos parser's verdict as a lint, or none."
  @spec lint(String.t()) :: [lint]
  def lint(text) do
    case Anemos.Parser.parse(text) do
      {:ok, _} ->
        []

      {:error, %{message: msg}} ->
        line =
          case Regex.run(~r/line (\d+)/, msg) do
            [_, n] -> String.to_integer(n)
            nil -> 1
          end

        [%{line: line, msg: msg, sev: :err}]
    end
  end

  @doc "Handlers, commands and conditions by line. Never raises."
  @spec parse(String.t()) :: doc
  def parse(text) do
    text
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.reduce(%{name: nil, context: nil, handlers: [], depth: 0, h: nil, conds: []}, &line/2)
    |> close_handler()
    |> then(&%{name: &1.name, context: &1.context, handlers: Enum.reverse(&1.handlers)})
  end

  @doc "The code before a `;` or `#` comment, quotes respected."
  @spec code(String.t()) :: String.t()
  def code(raw) do
    case Regex.run(~r/^((?:[^";#]|"(?:[^"\\]|\\.)*")*)/, raw) do
      [_, c] -> c
      nil -> raw
    end
  end

  defp line({raw, n}, st) do
    t = raw |> code() |> String.trim()
    note = raw |> String.split(~r/[;#]/, parts: 2) |> Enum.at(1)
    opens = t |> String.graphemes() |> Enum.count(&(&1 == "{"))
    closes = t |> String.graphemes() |> Enum.count(&(&1 == "}"))

    st =
      cond do
        t == "" ->
          st

        st.depth == 0 ->
          case Regex.run(~r/^rule\s+([\w.-]+)\s*\{/, t) do
            [_, name] -> %{st | name: name}
            nil -> st
          end

        st.depth == 1 ->
          cond do
            m = Regex.run(~r/^context\s+(?:"([^"]+)"|([\w.-]+))/, t) ->
              %{st | context: Enum.at(m, 1) |> blank(Enum.at(m, 2))}

            m =
                Regex.run(
                  ~r/^when\s+([A-Z][A-Z0-9_]*)(?:\s+for\s+(\d+(?:ms|s|min|h|d)))?\s*\{/,
                  t
                ) ->
              h = %{
                event: Enum.at(m, 1),
                dwell: Enum.at(m, 2) |> blank(nil),
                note: note && String.trim(note) |> blank(nil),
                cmds: [],
                conds: [],
                forbidden: false,
                demand: false,
                assert: false,
                line: n
              }

              %{st | h: h, conds: []}

            true ->
              st
          end

        st.h != nil ->
          stmt(t, n, st)

        true ->
          st
      end

    depth = st.depth + opens - closes
    st = %{st | depth: depth}
    if st.h != nil and depth <= 1, do: close_handler(st), else: st
  end

  defp stmt(t, n, %{h: h, conds: conds} = st) do
    cond do
      m = Regex.run(~r/^if\s+(.+?)\s*\{$/, t) ->
        %{st | conds: conds ++ [Enum.at(m, 1)], h: %{h | conds: h.conds ++ [Enum.at(m, 1)]}}

      m = Regex.run(~r/^\}\s*(?:elseif|else if)\s+(.+?)\s*\{$/, t) ->
        %{st | conds: Enum.drop(conds, -1) ++ ["not (#{List.last(conds)}) and #{Enum.at(m, 1)}"]}

      Regex.match?(~r/^\}\s*else\s*\{$/, t) ->
        %{st | conds: Enum.drop(conds, -1) ++ ["not (#{List.last(conds)})"]}

      t == "}" ->
        %{st | conds: Enum.drop(conds, -1)}

      true ->
        bind =
          case Regex.run(~r/^(?:let|set)\s+(\w+)\s*=/, t) do
            [_, name] -> name
            nil -> nil
          end

        h =
          h
          |> Map.update!(:forbidden, &(&1 or t == "done"))
          |> Map.update!(:demand, &(&1 or String.starts_with?(t, "demand approval")))
          |> Map.update!(:assert, &(&1 or String.starts_with?(t, "assert ")))

        cmds =
          for [_, mod, verb, rest] <- Regex.scan(@cmd, t) do
            %{
              mod: mod,
              verb: verb,
              args: rest |> String.trim() |> String.split(~r/[\s,]+/, trim: true),
              bind: bind,
              conds: conds,
              line: n
            }
          end

        %{st | h: %{h | cmds: h.cmds ++ cmds}}
    end
  end

  defp close_handler(%{h: nil} = st), do: st

  defp close_handler(%{h: h} = st) do
    h = %{h | forbidden: h.forbidden and h.cmds == []}
    %{st | handlers: [h | st.handlers], h: nil, conds: []}
  end

  defp blank(nil, default), do: default
  defp blank("", default), do: default
  defp blank(v, _), do: v
end
