defmodule Actuator.DataModel do
  @moduledoc """
  Validates a detection body against a version's YANG data model (PRD PR-02,
  decision S6-3). The `trigger` container's leaves are the fields: each is
  required, nothing else is admitted, and each value must fit its type.
  Typedefs resolve within the module; `inet:` types resolve by name.
  """

  alias Actuator.{Versions, YangModules}
  alias Actuator.Versions.Version
  alias ExYang.Model.{Container, Leaf, Type, Typedef}

  @type violation :: %{field: String.t(), message: String.t()}

  @doc "The YANG source the version's net imports (the first import), or nil when the net has none."
  @spec for_version(Version.t()) :: String.t() | nil
  def for_version(%Version{} = v) do
    case Versions.net(v) do
      %{imports: [name | _]} ->
        case YangModules.get_by_name(name) do
          nil -> nil
          m -> m.source
        end

      _ ->
        nil
    end
  end

  @doc "`:ok`, or every violation found in the body."
  @spec validate(String.t(), term) :: :ok | {:error, [violation]}
  def validate(source, body) when is_binary(source) do
    {:ok, module} = ExYang.parse(source)
    typedefs = Map.new(module.typedefs, &{&1.name, &1})

    leaves =
      case Enum.find(module.body, &match?(%Container{name: "trigger"}, &1)) do
        %Container{body: body} -> for %Leaf{} = l <- body, do: l
        nil -> []
      end

    case body do
      %{} = body ->
        known = MapSet.new(leaves, & &1.name)

        extra =
          for {k, _} <- body,
              not MapSet.member?(known, to_string(k)),
              do: %{field: to_string(k), message: "is not in the data model"}

        checks =
          for %Leaf{name: name, type: type} <- leaves, reduce: [] do
            acc ->
              case Map.fetch(body, name) do
                :error -> [%{field: name, message: "is required"} | acc]
                {:ok, value} -> check(name, resolve(type, typedefs), value, acc)
              end
          end

        case extra ++ Enum.reverse(checks) do
          [] -> :ok
          violations -> {:error, violations}
        end

      _ ->
        {:error, [%{field: "body", message: "is an object with one field per trigger leaf"}]}
    end
  end

  # ponytail: one level of typedef chain per step, bounded by the typedef count
  defp resolve(%Type{name: name} = type, typedefs) do
    case typedefs do
      %{^name => %Typedef{type: %Type{} = base}} when name not in ["string"] ->
        merge(resolve(base, Map.delete(typedefs, name)), type)

      _ ->
        type
    end
  end

  # A derived type keeps the base's kind and adds its own restrictions.
  defp merge(base, %Type{} = derived) do
    %{
      base
      | patterns: base.patterns ++ derived.patterns,
        range: derived.range || base.range,
        length: derived.length || base.length,
        enum_values:
          if(derived.enum_values == [], do: base.enum_values, else: derived.enum_values)
    }
  end

  defp check(name, type, value, acc) do
    case fit(type, value) do
      :ok -> acc
      {:error, message} -> [%{field: name, message: message} | acc]
    end
  end

  @ints %{
    "int8" => {-128, 127},
    "int16" => {-32_768, 32_767},
    "int32" => {-2_147_483_648, 2_147_483_647},
    "int64" => {-9_223_372_036_854_775_808, 9_223_372_036_854_775_807},
    "uint8" => {0, 255},
    "uint16" => {0, 65_535},
    "uint32" => {0, 4_294_967_295},
    "uint64" => {0, 18_446_744_073_709_551_615}
  }

  @doc "The listener contract uses the same resolved leaves as intake validation."
  def trigger_schema(source) do
    with {:ok, module} <- ExYang.parse(source),
         %Container{body: body} <-
           Enum.find(module.body, &match?(%Container{name: "trigger"}, &1)) do
      types = Map.new(module.typedefs, &{&1.name, &1})

      properties =
        for %Leaf{name: name, type: type} <- body,
            into: %{},
            do: {name, json_type(resolve(type, types))}

      schema = %{"type" => "object", "additionalProperties" => false, "properties" => properties}

      if map_size(properties) == 0,
        do: schema,
        else: Map.put(schema, "required", Enum.sort(Map.keys(properties)))
    else
      _ -> nil
    end
  end

  defp json_type(%Type{name: "enumeration", enum_values: values}),
    do: %{"type" => "string", "enum" => Enum.map(values, & &1.name)}

  defp json_type(%Type{name: "boolean"}), do: %{"type" => "boolean"}
  defp json_type(%Type{name: name}) when is_map_key(@ints, name), do: %{"type" => "integer"}
  defp json_type(%Type{name: "inet:ipv4-address"}), do: %{"type" => "string", "format" => "ipv4"}
  defp json_type(%Type{name: "inet:ipv6-address"}), do: %{"type" => "string", "format" => "ipv6"}
  defp json_type(_), do: %{"type" => "string"}

  defp fit(%Type{name: "enumeration", enum_values: enums}, value) do
    names = Enum.map(enums, & &1.name)
    if value in names, do: :ok, else: {:error, "is not one of #{Enum.join(names, ", ")}"}
  end

  defp fit(%Type{name: "boolean"}, value),
    do: if(is_boolean(value), do: :ok, else: {:error, "is not a boolean"})

  defp fit(%Type{name: "string"} = t, value) when is_binary(value) do
    with :ok <- patterns(t.patterns, value), do: length_fit(t.length, value)
  end

  defp fit(%Type{name: "string"}, _), do: {:error, "is not a string"}

  defp fit(%Type{name: int} = t, value) when is_map_key(@ints, int) do
    cond do
      not is_integer(value) -> {:error, "is not an integer"}
      t.range -> range_fit(t.range.expression, value)
      true -> range_fit(@ints[int], value)
    end
  end

  defp fit(%Type{name: "inet:ip-prefix"}, value) when is_binary(value) do
    with [addr, len] <- String.split(value, "/"),
         {:ok, parsed} <- :inet.parse_address(String.to_charlist(addr)),
         {n, ""} <- Integer.parse(len),
         true <- n >= 0 and n <= bits(parsed) do
      :ok
    else
      _ -> {:error, "is not an IP prefix"}
    end
  end

  defp fit(%Type{name: "inet:ipv4-address"}, value) when is_binary(value) do
    case :inet.parse_ipv4strict_address(String.to_charlist(value)) do
      {:ok, _} -> :ok
      _ -> {:error, "is not an IPv4 address"}
    end
  end

  defp fit(%Type{name: "inet:ipv6-address"}, value) when is_binary(value) do
    case :inet.parse_ipv6strict_address(String.to_charlist(value)) do
      {:ok, _} -> :ok
      _ -> {:error, "is not an IPv6 address"}
    end
  end

  defp fit(%Type{name: "inet:ip-address"}, value) when is_binary(value) do
    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, _} -> :ok
      _ -> {:error, "is not an IP address"}
    end
  end

  # RFC 1123 labels: 1..63 alphanumerics and hyphens, not at the ends, 253 total.
  defp fit(%Type{name: "inet:domain-name"}, value) when is_binary(value) do
    labels = String.split(value, ".")

    ok? =
      byte_size(value) <= 253 and
        Enum.all?(labels, &Regex.match?(~r/^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/, &1))

    if ok?, do: :ok, else: {:error, "is not a domain name"}
  end

  defp fit(%Type{name: "inet:" <> _}, _), do: {:error, "is not a string"}
  # Any other type (unions, bits, decimal64, unknown typedef): admitted as-is.
  defp fit(_type, _value), do: :ok

  defp patterns([], _), do: :ok

  defp patterns([%{value: p} | rest], value) do
    case Regex.compile("^(?:" <> p <> ")$") do
      {:ok, re} when not is_nil(re) ->
        if Regex.match?(re, value),
          do: patterns(rest, value),
          else: {:error, "does not match #{p}"}

      _ ->
        patterns(rest, value)
    end
  end

  defp length_fit(nil, _), do: :ok

  defp length_fit(%{expression: expr}, value) do
    if in_ranges?(expr, String.length(value), {0, :infinity}),
      do: :ok,
      else: {:error, "is outside length #{expr}"}
  end

  defp range_fit({lo, hi}, value) when value >= lo and value <= hi, do: :ok
  defp range_fit({lo, hi}, _), do: {:error, "is outside #{lo}..#{hi}"}

  defp range_fit(expr, value) when is_binary(expr) do
    if in_ranges?(expr, value, {:min, :max}), do: :ok, else: {:error, "is outside #{expr}"}
  end

  # "1..5 | 10 | 20..max"
  defp in_ranges?(expr, value, {min, max}) do
    expr
    |> String.split("|")
    |> Enum.any?(fn part ->
      case part |> String.trim() |> String.split("..") do
        [one] -> value == bound(one, min, max)
        [lo, hi] -> value >= bound(lo, min, max) and value <= bound(hi, min, max)
      end
    end)
  end

  defp bound("min", min, _), do: if(min == :min, do: :neg_infinity, else: min)
  defp bound("max", _, max), do: if(max == :max, do: :infinity, else: max)
  defp bound(s, _, _), do: String.to_integer(String.trim(s))

  defp bits({_, _, _, _}), do: 32
  defp bits(_), do: 128
end
