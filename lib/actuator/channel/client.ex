defmodule Actuator.Channel.Client do
  @moduledoc """
  The authoring environment's side of the channel (PRD PR-19): deploy an
  approved version's bundle to the Actuator instance, pull its journal,
  list its versions. Explicit config (`url`, `credential_secret`) wins;
  otherwise the colocated instance's channel file is read. A plain `http`
  url is refused unless `insecure: true`.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.{Artifacts, Channel, Journal, Repo, Secrets}
  alias Actuator.Versions.Version

  @type config :: %{url: String.t(), credential: String.t(), source: :config | :file}

  @doc "Where the channel points and how we authenticate, or why we cannot."
  @spec config() :: {:ok, config} | {:error, String.t()}
  def config do
    cfg = Channel.config()

    with {:ok, c} <- resolve(cfg[:url], cfg[:credential_secret], cfg[:file]),
         :ok <- check_scheme(c.url) do
      {:ok, c}
    end
  end

  defp resolve(url, secret, _file) when is_binary(url) do
    case Secrets.fetch(secret || Channel.secret_name()) do
      {:ok, credential} ->
        {:ok, %{url: String.trim_trailing(url, "/"), credential: credential, source: :config}}

      {:error, _} ->
        {:error, "channel credential #{secret} is not in the secrets store"}
    end
  end

  defp resolve(nil, _secret, file) when is_binary(file) do
    with {:ok, text} <- File.read(file),
         [url, credential] <- String.split(text) do
      {:ok, %{url: String.trim_trailing(url, "/"), credential: credential, source: :file}}
    else
      {:error, posix} ->
        {:error, "no channel: cannot read #{file} (#{:file.format_error(posix)})"}

      _ ->
        {:error, "no channel: #{file} does not hold `url credential`"}
    end
  end

  defp resolve(nil, _secret, nil),
    do: {:error, "no channel: neither a url nor a channel file is configured"}

  defp check_scheme("https://" <> _), do: :ok

  defp check_scheme(url) do
    if Channel.insecure?(), do: :ok, else: {:error, "channel url must be https: " <> url}
  end

  @doc """
  Sends the version's bundle. On success the local version is marked
  deployed (without touching a transducer row here) and `version.deployed`
  is journaled with the remote url.
  """
  @spec deploy(Version.t(), String.t()) :: {:ok, map} | {:error, String.t()}
  def deploy(%Version{status: "approved"} = v, approved_by) when is_binary(approved_by) do
    bundle = Artifacts.bundle(v)
    body = %{"bundle" => bundle, "approved_by" => approved_by}

    with :ok <- unchanged(v, bundle),
         {:ok, c} <- config(),
         {:ok, result} <- request(c, :post, "/channel/deploy", json: body) do
      mark_deployed_remote(v, c.url)
      {:ok, result}
    end
  end

  def deploy(%Version{status: status}, _approved_by), do: {:error, "version is #{status}"}

  # What was approved is what is sent: the carried specs and modules must hash as the stored manifest says.
  defp unchanged(%Version{manifest: manifest}, bundle) do
    if Artifacts.composition(manifest) == Artifacts.composition(bundle["manifest.tcl"]),
      do: :ok,
      else: {:error, "manifest: the version's specs or modules differ from what was approved"}
  end

  @doc "Journal entries after the cursor, as CloudEvents, with the new cursor."
  @spec journal(integer) :: {:ok, [map], integer} | {:error, String.t()}
  def journal(after_id) when is_integer(after_id) do
    with {:ok, c} <- config(),
         {:ok, events, headers} <-
           request_with_headers(c, :get, "/channel/journal", params: [after: after_id]) do
      cursor =
        case List.keyfind(headers, "x-actuator-cursor", 0) do
          {_, [value]} -> String.to_integer(value)
          {_, value} when is_binary(value) -> String.to_integer(value)
          _ -> after_id
        end

      {:ok, events, cursor}
    end
  end

  def events(name) do
    with {:ok, c} <- config() do
      request(c, :get, "/channel/events", params: [transducer: name])
    end
  end

  @doc "The instance's versions, newest first."
  @spec versions() :: {:ok, [map]} | {:error, String.t()}
  def versions do
    with {:ok, c} <- config(), do: request(c, :get, "/channel/versions", [])
  end

  defp request(c, method, path, opts) do
    with {:ok, body, _headers} <- request_with_headers(c, method, path, opts), do: {:ok, body}
  end

  defp request_with_headers(c, method, path, opts) do
    req =
      [
        method: method,
        url: c.url <> path,
        auth: {:bearer, c.credential},
        retry: false,
        receive_timeout: 15_000
      ]
      |> Keyword.merge(opts)
      |> Keyword.merge(Application.get_env(:actuator, :channel_req_options, []))
      |> Req.new()

    case Req.request(req) do
      {:ok, %Req.Response{status: status, body: body, headers: headers}}
      when status in 200..299 ->
        {:ok, body, Map.to_list(headers)}

      {:ok, %Req.Response{status: 401}} ->
        {:error, "the instance at #{c.url} refused the channel credential (401)"}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, "#{c.url}: refused (#{status}): #{describe(body)}"}

      {:error, reason} ->
        {:error, "#{c.url}: #{Exception.message(reason)}"}
    end
  end

  defp describe(%{"error" => error, "bindings" => bindings}),
    do: "#{error}: #{Enum.join(bindings, "; ")}"

  defp describe(%{"error" => error}), do: error
  defp describe(other), do: inspect(other)

  defp mark_deployed_remote(%Version{} = v, url) do
    Journal.serialized(fn ->
      Repo.transaction(fn ->
        v
        |> Ecto.Changeset.change(status: "deployed", deployed_at: DateTime.utc_now())
        |> Repo.update!()

        name =
          Repo.one(
            from(t in Actuator.Transducers.Transducer,
              where: t.id == ^v.transducer_id,
              select: t.name
            )
          )

        Journal.record!(%{
          topic: "version.deployed",
          transducer: name,
          data: %{
            "transducer" => name,
            "number" => v.number,
            "label" => v.label,
            "approved_by" => v.approved_by,
            "remote" => url
          }
        })
      end)
    end)
  end
end
