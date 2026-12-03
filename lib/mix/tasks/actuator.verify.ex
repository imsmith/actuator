defmodule Mix.Tasks.Actuator.Verify do
  @shortdoc "Verifies an exported journal batch: recomputes its hash chain"
  @moduledoc """
  Reads a CloudEvents batch exported from `GET /t/<name>/jobs/<id>/journal`
  and recomputes every address.

      mix actuator.verify run.json

  Prints `intact (N entries, first prev taken on trust)` and exits 0, or
  `altered at entry I (address)` and exits 1. A per-job export is a
  subsequence of one chain; where another run's entries sat between two of
  this job's, that is reported as a gap. Needs no database and no running
  Actuator.
  """
  use Mix.Task

  alias Actuator.Journal.Export

  @impl true
  def run([file]) do
    case check(file) do
      {:ok, msg} -> Mix.shell().info(msg)
      {:error, msg} -> Mix.raise(msg)
    end
  end

  def run(_), do: Mix.raise("usage: mix actuator.verify FILE")

  @doc "The check, separated from the shell for tests."
  @spec check(Path.t()) :: {:ok, String.t()} | {:error, String.t()}
  def check(file) do
    with {:ok, text} <- File.read(file),
         {:ok, events} when is_list(events) <- Jason.decode(text) do
      case Export.verify(events) do
        {:ok, %{entries: n, gaps: gaps}} -> {:ok, intact(n, gaps)}
        {:error, {:altered, i, address}} -> {:error, "altered at entry #{i} (#{address})"}
      end
    else
      {:ok, _} -> {:error, "#{file} is not a JSON array"}
      {:error, %Jason.DecodeError{} = e} -> {:error, "#{file}: #{Exception.message(e)}"}
      {:error, reason} -> {:error, "#{file}: #{inspect(reason)}"}
    end
  end

  defp intact(n, 0), do: "intact (#{n} entries, first prev taken on trust)"

  defp intact(n, gaps),
    do:
      "intact (#{n} entries, first prev taken on trust, #{gaps} gap#{if gaps == 1, do: "", else: "s"} where other runs interleave)"
end
