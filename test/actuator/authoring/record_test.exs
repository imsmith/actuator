defmodule Actuator.Authoring.RecordTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.{Defaults, Record}

  test "round trip" do
    r = %Record{
      name: "home",
      said: ["turn on the lights", "then off"],
      heard: [nil, ~s(WHEN THING "sensor" CHANGE "presence=false" THING "light" CHANGE "off")],
      imports: ["avx-common"],
      target: "home",
      namespaces: %{"avx-common" => "AVX"},
      inbound: "/t/home",
      fields: [{"detection-id", "string"}],
      transitions: ["transition x {\n  in {inbox r}\n  out {done $r}\n}"],
      rule: nil,
      reading: nil,
      grammar: nil,
      policy: nil,
      code: nil
    }

    text = Record.encode(r)
    assert text =~ "said {turn on the lights}"
    assert text =~ "said {turn on the lights}\nheard -\nsaid {then off}\nheard {WHEN THING"
    assert text =~ "namespace avx-common AVX"
    refute text =~ "grammar"
    assert {:ok, ^r, []} = Record.decode(text)
    assert Record.encode(r) == text
  end

  test "edited transforms travel; untouched ones fall back to the defaults" do
    r = %Record{name: "x", code: "rule {{pkg}} {}"}
    text = Record.encode(r)
    assert text =~ "code {rule {{pkg}} {}}"
    {:ok, back, []} = Record.decode(text)

    assert Record.transforms(back) == %{
             reading: Defaults.reading(),
             grammar: Defaults.grammar(),
             policy: Defaults.policy(),
             code: "rule {{pkg}} {}"
           }
  end

  test "an unknown command and an unterminated brace are diagnostics; the rest loads" do
    {:ok, r, diags} = Record.decode("name home\nfoo bar\nsaid {open\n")
    assert r.name == "home"
    assert ["author.tcl line 2: unknown command foo", "author.tcl line 3: " <> _] = diags
  end

  test "the demo records decode clean" do
    for f <- ~w(home two-lamps) do
      {:ok, r, []} = Record.decode(File.read!("priv/authoring/demo/#{f}.tcl"))
      assert r.name == f
    end

    {:ok, home, []} = Record.decode(File.read!("priv/authoring/demo/home.tcl"))
    assert length(home.said) == 3 and home.target == "home" and home.imports == ["avx-common"]
    {:ok, lamps, []} = Record.decode(File.read!("priv/authoring/demo/two-lamps.tcl"))

    assert lamps.rule =~ "rule two-lamps" and lamps.imports == ["two-lamps", "lamp-types"] and
             lamps.target == "lamp"
  end
end
