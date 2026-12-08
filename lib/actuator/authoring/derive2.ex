defmodule Actuator.Authoring.Derive2 do
  @moduledoc """
  What the policies and the rule derive: the package's YANG module, the one
  action-model net with its binding rows, the listener's OpenAPI document and
  the outbound request previews. Text out, checked by the real parsers where
  one exists (`ExYang.parse/1`, `ExCpn.parse/1`).
  """

  alias Actuator.Authoring.{Policy, Rule}
  alias Actuator.Authoring.Vocabulary.Things

  @std_format %{
    "ipv4" => "inet:ipv4-address",
    "ipv6" => "inet:ipv6-address",
    "hostname" => "inet:domain-name",
    "uri" => "inet:uri",
    "uuid" => "yang:uuid",
    "date-time" => "yang:date-and-time"
  }
  @prefix_mod %{"inet" => "ietf-inet-types", "yang" => "ietf-yang-types"}

  @type field :: %{
          name: String.t(),
          type: String.t(),
          mandatory: boolean,
          schema: map,
          enums: [String.t()] | nil
        }
  @type row :: %{
          transition: String.t(),
          spec: String.t(),
          operation_id: String.t(),
          effect: String.t(),
          snapshot_operation_id: String.t() | nil,
          timeout_ms: pos_integer,
          slots: %{String.t() => String.t()}
        }

  @doc """
  The trigger container's leaves: each trigger thing, its field, each
  acted-on thing, then the fields the author declared (`{name, yang_type}`).
  First mention wins.
  """
  @spec fields([Policy.policy()], [Things.thing()], [{String.t(), String.t()}]) :: [field]
  def fields(policies, things, extra \\ []) do
    declared =
      for {name, type} <- extra,
          do: %{name: name, type: type, mandatory: false, schema: %{}, enums: nil}

    policies
    |> Enum.flat_map(fn p ->
      trig = Things.find(things, p["trig"]["thing"])
      schema = (trig && Map.get(trig.fields, p["trig"]["field"])) || %{}

      [
        field(p["trig"]["thing"], %{"type" => "string"}, true),
        field(p["trig"]["field"], schema, false)
        | Enum.map(p["acts"], &field(&1["thing"], %{"type" => "string"}, true))
      ]
    end)
    |> Kernel.++(declared)
    |> Enum.uniq_by(& &1.name)
  end

  defp field(name, schema, mandatory) do
    {type, enums} = yang_type(name, schema)
    %{name: name, type: type, mandatory: mandatory, schema: schema, enums: enums}
  end

  @doc "The YANG type of an OpenAPI schema: a standard type by format, `<name>-value` with the enums for an enum, else a builtin."
  @spec yang_type(String.t(), map) :: {String.t(), [String.t()] | nil}
  def yang_type(name, schema) do
    cond do
      @std_format[schema["format"]] ->
        {@std_format[schema["format"]], nil}

      is_list(schema["enum"]) ->
        {"#{name}-value", schema["enum"]}

      schema["type"] == "boolean" ->
        {"boolean", nil}

      schema["type"] == "integer" ->
        {if((schema["minimum"] || -1) >= 0, do: "uint32", else: "int32"), nil}

      schema["type"] == "number" ->
        {"decimal64", nil}

      true ->
        {"string", nil}
    end
  end

  @doc "The package module. `imports` are the author's YANG imports, name and prefix; `extra` the declared fields."
  @spec yang(
          String.t(),
          [Policy.policy()],
          [Things.thing()],
          [%{name: String.t(), prefix: String.t() | nil}],
          [{String.t(), String.t()}]
        ) :: String.t()
  def yang(pkg, policies, things, imports, extra \\ []) do
    fs = fields(policies, things, extra)

    std =
      fs
      |> Enum.map(&(&1.type |> String.split(":") |> hd()))
      |> Enum.filter(&Map.has_key?(@prefix_mod, &1))
      |> Enum.uniq()
      |> Enum.map(&"  import #{@prefix_mod[&1]} { prefix #{&1}; }\n")

    imps = Enum.map(imports, &"  import #{&1.name} { prefix #{&1.prefix || &1.name}; }\n")

    typedefs =
      for %{enums: enums, type: type} <- fs, enums != nil, into: "" do
        "\n  typedef #{type} {\n    type enumeration { #{Enum.map_join(enums, " ", &"enum \"#{&1}\";")} }\n  }\n"
      end

    leaves =
      for f <- fs, into: "" do
        extra =
          cond do
            f.type == "decimal64" -> " { fraction-digits 2; }"
            true -> ""
          end

        "    leaf #{f.name} { type #{f.type}#{extra};#{if f.mandatory, do: " mandatory true;", else: ""} }\n"
      end

    "module #{pkg} {\n  yang-version 1.1;\n  namespace \"urn:actuator:#{pkg}\";\n  prefix #{pkg};\n" <>
      Enum.join(std ++ imps) <>
      "\n  description \"Payload of the #{pkg} listener.\";\n  reference \"#{Enum.map_join(policies, " ", & &1["ref"])}\";\n" <>
      typedefs <> "\n  container trigger {\n" <> leaves <> "  }\n}\n"
  end

  @doc """
  One net for the rule: every handler starts at `inbox` and ends at `done`;
  a handler's conditions become the guard of its transitions; a handler
  that only refuses is one `refuse` transition. Handlers after the first
  carry `-N` on their names. With the binding rows the transitions need.
  """
  @spec net(String.t(), Rule.doc(), [Things.thing()], %{mod: String.t()}, [String.t()]) ::
          {String.t(), [row]}
  def net(pkg, %{handlers: handlers} = doc, things, ctx, extra \\ []) do
    trigs =
      handlers
      |> Enum.reject(&String.ends_with?(&1.event, "_REVERT"))
      |> Enum.with_index(1)
      |> Enum.map(fn {h, i} -> {h, if(i > 1, do: "-#{i}", else: "")} end)
      |> Enum.filter(fn {h, _} -> steps(h, things, ctx) != [] or h.forbidden end)

    sections = Enum.map(trigs, &handler_section(&1, pkg, things, ctx))

    places =
      ["inbox" | Enum.flat_map(sections, & &1.places)]
      |> Enum.uniq()
      |> Kernel.++(["done"])
      |> Enum.uniq()

    text =
      "# action-model.cpn.tcl\ncpn-spec 1.0\nyang import #{pkg}\n\n" <>
        Enum.map_join(places, "", &"place #{&1} -type #{pkg}:trigger\n") <>
        Enum.map_join(sections, "", & &1.text) <>
        Enum.map_join(extra, "", &("\n" <> String.trim_trailing(&1) <> "\n"))

    _ = doc
    {text, Enum.flat_map(sections, & &1.rows)}
  end

  # The commands of a handler that name an operation of a thing.
  defp steps(h, things, ctx) do
    for c <- h.cmds, c.mod == ctx.mod, op = operation(things, c.verb), op != nil, do: {c, op}
  end

  # Any operation of any thing, by id: the thing's canonical read or change first, then the rest.
  defp operation(things, verb) do
    Enum.find_value(things, fn t ->
      cond do
        t.put && t.put.id == verb ->
          {t, t.put, :put}

        t.get && t.get.id == verb ->
          {t, t.get, :get}

        op = Enum.find(t.ops, &(&1.id == verb)) ->
          {t, op, if(op.method == "get", do: :get, else: :put)}

        true ->
          nil
      end
    end)
  end

  defp handler_section({h, sfx}, _pkg, things, ctx) do
    title =
      "# when #{h.event}#{if h.dwell, do: " for #{h.dwell}", else: ""}#{if h.note, do: "   ; #{h.note}", else: ""}\n"

    case steps(h, things, ctx) do
      [] ->
        %{
          places: [],
          rows: [],
          text: "\n#{title}" <> transition("refuse#{sfx}", "inbox", "done", h.conds)
        }

      steps ->
        names = step_names(steps, sfx)
        named = Enum.zip(steps, names)
        groups = groups(named)
        n = length(groups)

        # places: each group starts where the one before it ended; a group with several branches joins
        {sections, _} =
          groups
          |> Enum.with_index()
          |> Enum.map_reduce("inbox", fn {branches, gi}, from ->
            last_branch_step = fn branch -> branch |> List.last() |> elem(1) end

            out =
              cond do
                gi == n - 1 -> "done"
                length(branches) > 1 -> "join-#{gi + 1}#{sfx}"
                true -> "after-#{last_branch_step.(hd(branches))}"
              end

            texts_rows =
              for branch <- branches do
                k = length(branch)

                branch
                |> Enum.with_index()
                |> Enum.map(fn {{{c, {thing, op, kind}}, name}, bi} ->
                  src = if bi == 0, do: from, else: "after-#{elem(Enum.at(branch, bi - 1), 1)}"
                  dst = if bi == k - 1, do: out, else: "after-#{name}"

                  {transition(name, src, dst, c.conds), row(name, c, h, thing, op, kind),
                   if(bi == k - 1, do: [], else: [dst])}
                end)
              end
              |> List.flatten()

            {%{
               texts: Enum.map(texts_rows, &elem(&1, 0)),
               rows: Enum.map(texts_rows, &elem(&1, 1)),
               places:
                 Enum.flat_map(texts_rows, &elem(&1, 2)) ++ if(out == "done", do: [], else: [out])
             }, out}
          end)

        %{
          places: Enum.flat_map(sections, & &1.places),
          rows: Enum.flat_map(sections, & &1.rows),
          text: "\n#{title}" <> Enum.join(Enum.flat_map(sections, & &1.texts))
        }
    end
  end

  # Consecutive steps under one if/elseif/else chain form one group with a
  # branch per arm; a step with no condition is a group of its own.
  defp groups(named) do
    named
    |> Enum.chunk_while(
      [],
      fn {{c, _}, _} = step, acc ->
        key = chain_key(c.conds)

        case acc do
          [] ->
            {:cont, [step]}

          [{{c0, _}, _} | _] when key != nil ->
            if chain_key(c0.conds) == key, do: {:cont, acc ++ [step]}, else: {:cont, acc, [step]}

          _ ->
            {:cont, acc, [step]}
        end
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, acc, []}
      end
    )
    |> Enum.map(fn group ->
      group
      |> Enum.chunk_by(fn {{c, _}, _} -> List.first(c.conds) end)
    end)
  end

  # The if expression a condition belongs to: `not (X)` and `not (X) and Y` belong to X.
  defp chain_key([]), do: nil

  defp chain_key([first | _]) do
    case Regex.run(~r/^not \((.*)\)(?: and .*)?$/, first) do
      [_, x] -> x
      nil -> first
    end
  end

  defp row(name, c, h, thing, op, kind) do
    effect =
      cond do
        kind == :get -> "observe"
        h.demand -> "relax"
        true -> "tighten"
      end

    slots =
      (op.params ++ Enum.map(op.body, &elem(&1, 0)))
      |> Enum.zip(c.args)
      |> Map.new(fn {slot, arg} -> {slot, String.replace(arg, ~r/^[?@$]/, "")} end)

    %{
      transition: name,
      spec: thing.spec,
      operation_id: op.id,
      effect: effect,
      snapshot_operation_id: if(effect == "tighten" and thing.get, do: thing.get.id, else: nil),
      timeout_ms: 10_000,
      slots: slots
    }
  end

  defp step_names(steps, sfx) do
    verbs = Enum.map(steps, fn {c, _} -> c.verb end)

    Enum.map(steps, fn {c, _} ->
      base =
        cond do
          c.bind ->
            c.bind

          Enum.count(verbs, &(&1 == c.verb)) > 1 ->
            "#{c.verb}-#{Enum.find_index(steps, &(elem(&1, 0) == c)) + 1}"

          true ->
            c.verb
        end

      base <> sfx
    end)
  end

  defp transition(name, from, to, conds) do
    guard = guard(conds)

    "transition #{name} {\n  in  {#{from} r}\n" <>
      if(guard == "", do: "", else: "  guard {local {#{guard}}}\n") <>
      Enum.join(notes(conds)) <> "  out {#{to} $r}\n}\n"
  end

  @doc """
  An Anemos condition list as one Tcl guard expression. Conditions on the
  token's fields (`?x`) are the guard; a condition on a rule variable
  (`$x`, `@x`) cannot be evaluated by the net and rides along as a `# if`
  comment inside the transition, which `Reverse.cpn_to_rule/3` reads back.
  """
  @spec guard([String.t()]) :: String.t()
  def guard(conds),
    do:
      conds |> Enum.reject(&(&1 == "else" or rule_var?(&1))) |> Enum.map_join(" && ", &tcl_expr/1)

  defp rule_var?(cond), do: Regex.match?(~r/^[$@]\w+/, cond)

  defp notes(conds), do: for(c <- conds, rule_var?(c), do: "  # if #{tcl_expr(c)}\n")

  defp tcl_expr(e) do
    e
    |> String.replace(~r/\?(\w+)/, "$r(\\1)")
    |> String.replace(" == ", " eq ")
    |> String.replace(" != ", " ne ")
    |> String.replace(~r/\s(and|AND)\s/, " && ")
    |> String.replace(~r/\s(or|OR)\s/, " || ")
    |> String.replace(~r/\bnot\s+/, "!")
  end

  @doc "The listener's OpenAPI document."
  @spec inbound_spec(String.t(), String.t(), [field], boolean) :: map
  def inbound_spec(pkg, path, fields, revert?) do
    ev = "CMD_" <> Policy.event_name(pkg)

    props =
      Map.new(fields, fn f ->
        base =
          cond do
            f.enums -> %{"type" => "string", "enum" => f.enums}
            f.type == "boolean" -> %{"type" => "boolean"}
            f.type in ["uint32", "int32"] -> %{"type" => "integer"}
            f.type == "decimal64" -> %{"type" => "number"}
            String.starts_with?(f.type, "inet:ipv4") -> %{"type" => "string", "format" => "ipv4"}
            String.starts_with?(f.type, "inet:ipv6") -> %{"type" => "string", "format" => "ipv6"}
            f.type == "yang:uuid" -> %{"type" => "string", "format" => "uuid"}
            f.type == "yang:date-and-time" -> %{"type" => "string", "format" => "date-time"}
            f.type == "inet:domain-name" -> %{"type" => "string", "format" => "hostname"}
            f.type == "inet:uri" -> %{"type" => "string", "format" => "uri"}
            true -> %{"type" => "string"}
          end

        {f.name, Map.put(base, "x-yang", "#{pkg}:trigger/#{f.name}")}
      end)

    trigger_ref = %{"$ref" => "#/components/schemas/trigger"}
    body = %{"required" => true, "content" => %{"application/json" => %{"schema" => trigger_ref}}}

    paths = %{
      path => %{
        "post" => %{
          "operationId" => "trigger",
          "summary" => "Dispatch #{ev} in context actuator.#{pkg}",
          "x-anemos-event" => ev,
          "x-yang-module" => pkg,
          "requestBody" => body,
          "responses" => %{
            "202" => %{
              "description" => "Accepted: a token is placed in inbox",
              "content" => %{
                "application/json" => %{"schema" => %{"$ref" => "#/components/schemas/accepted"}}
              }
            },
            "400" => %{"description" => "Body does not validate against the trigger container"},
            "409" => %{"description" => "A containment for this target is already in flight"}
          }
        }
      }
    }

    paths =
      if revert?,
        do:
          Map.put(paths, path <> "/revert", %{
            "post" => %{
              "operationId" => "revert",
              "summary" => "Dispatch #{ev}_REVERT: the declared inverse of every tighten (PR-04)",
              "x-anemos-event" => ev <> "_REVERT",
              "requestBody" => body,
              "responses" => %{"202" => %{"description" => "Accepted"}}
            }
          }),
        else: paths

    %{
      "openapi" => "3.0.3",
      "info" => %{"title" => "#{pkg} listener", "version" => "1", "x-actuator-package" => pkg},
      "paths" => paths,
      "components" => %{
        "schemas" => %{
          "trigger" => %{
            "type" => "object",
            "required" => for(f <- fields, f.mandatory, do: f.name),
            "properties" => props
          },
          "accepted" => %{
            "type" => "object",
            "properties" => %{
              "label" => %{"type" => "string", "example" => "p-7f3a"},
              "entry_place" => %{"type" => "string", "example" => "inbox"}
            }
          }
        }
      }
    }
  end

  @doc "The inbound spec as text."
  @spec inbound_text(map) :: String.t()
  def inbound_text(spec), do: Jason.encode!(spec, pretty: true) <> "\n"

  @doc "One request preview per command of the rule."
  @spec outbound(Rule.doc(), [Things.thing()], %{mod: String.t()}) :: [map]
  def outbound(%{handlers: handlers}, things, ctx) do
    handlers
    |> Enum.reject(&String.ends_with?(&1.event, "_REVERT"))
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {h, i} ->
      sfx = if i > 1, do: "-#{i}", else: ""
      steps = steps(h, things, ctx)
      names = step_names(steps, sfx)

      steps
      |> Enum.zip(names)
      |> Enum.map(fn {{c, {_thing, op, kind}}, name} ->
        args = Enum.map(c.args, &arg_text/1)
        by_name = op.params |> Enum.zip(args) |> Map.new()
        path = Regex.replace(~r/\{(\w+)\}/, op.path, fn m, p -> Map.get(by_name, p, m) end)

        body =
          op.body
          |> Enum.map(&elem(&1, 0))
          |> Enum.zip(Enum.drop(args, length(op.params)))
          |> Map.new()

        request =
          "#{op.method} #{path}" <> if(body == %{}, do: "", else: "\n  " <> Jason.encode!(body))

        %{
          step: name,
          request: request,
          mod: c.mod,
          verb: c.verb,
          event: h.event,
          effect:
            if(kind == :get, do: "observe", else: if(h.demand, do: "relax", else: "tighten"))
        }
      end)
    end)
  end

  defp arg_text("?" <> v), do: "‹#{v}›"
  defp arg_text("$" <> v), do: "‹#{v}›"
  defp arg_text("@" <> v), do: "‹#{v}›"
  defp arg_text(v), do: String.replace(v, "\"", "")
end
