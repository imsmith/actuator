defmodule Actuator.Transducers.ListenerSpec do
  @moduledoc """
  The listener side of Actuator as an OpenAPI 3 document: per enabled
  transducer, `POST /t/{name}` queues a job and `GET /t/{name}/jobs/{id}`
  reports it, so callers can see how to structure requests.

  The entry schema follows the deployed trigger model when available.
  """

  alias Actuator.Jobs.Job
  alias Actuator.Transducers.Transducer

  @doc """
  Builds the document for the given transducers, served under `base_url`.

      iex> source = "cpn-spec 1.0\\nplace inbox -type home:request\\n"
      iex> doc = ListenerSpec.document([%Transducer{name: "lights", source: source, entry_place: "inbox"}], "https://a.example")
      iex> Map.keys(doc["paths"])
      ["/t/lights", "/t/lights/detections/{id}/journal", "/t/lights/jobs/{id}", "/t/lights/jobs/{id}/journal", "/t/lights/mttc"]
      iex> [token | _] = get_in(doc, ["paths", "/t/lights", "post", "requestBody", "content", "application/json", "schema", "anyOf"])
      iex> token["title"]
      "home:request"
  """
  @spec document([Transducer.t()], String.t()) :: map
  def document(transducers, base_url) do
    %{
      "openapi" => "3.0.3",
      "info" => %{
        "title" => "Actuator listeners",
        "version" => "1",
        "description" =>
          "Each transducer is one POST. The JSON body becomes a queued job; poll the job for the outcome."
      },
      "servers" => [%{"url" => base_url}],
      "components" => %{
        "securitySchemes" => %{
          "caller" => %{
            "type" => "http",
            "scheme" => "bearer",
            "description" => "A credential issued for this transducer to one caller"
          }
        },
        "responses" => %{
          "Accepted" => %{
            "description" => "Job queued; poll `href` for the outcome",
            "content" => %{"application/json" => %{"schema" => accepted_schema()}}
          },
          "Job" => %{
            "description" => "The job's status and, once finished, its code and result",
            "content" => %{"application/json" => %{"schema" => job_schema()}}
          },
          "NotFound" => %{
            "description" => "No enabled transducer under that name, or no such job"
          }
        }
      },
      "paths" =>
        Map.new(
          Enum.flat_map(
            transducers,
            &[
              {"/t/#{&1.name}", path_item(&1)},
              job_path(&1),
              journal_path(&1),
              detection_journal_path(&1),
              mttc_path(&1)
            ]
          )
        )
    }
  end

  @doc """
  A curl example for one transducer.

      iex> ListenerSpec.curl(%Transducer{name: "lights"}, "https://actuator.example")
      ...> |> String.starts_with?("curl -X POST https://actuator.example/t/lights")
      true
  """
  @spec curl(Transducer.t(), String.t()) :: String.t()
  def curl(%Transducer{name: name}, base_url) do
    ~s|curl -X POST #{base_url}/t/#{name} \\\n  -H "Content-Type: application/json" \\\n  -d '{"example": "value"}'|
  end

  @doc "Generate the caller-facing POST contract before deployment."
  def draft(name, source, yang, sample) do
    t = %Transducer{name: name, source: source, entry_place: "inbox"}
    path = "/t/#{name}"
    doc = document([t], "/") |> Map.delete("servers")
    schema = Actuator.DataModel.trigger_schema(yang)

    post =
      put_in(doc["paths"][path]["post"]["requestBody"]["content"]["application/json"], %{
        "schema" => schema,
        "example" => sample
      })

    Map.put(post, "paths", Map.take(post["paths"], [path]))
  end

  defp token_schema(t, place) do
    model =
      with %{} = version <- Actuator.Versions.current(t),
           source when is_binary(source) <- Actuator.DataModel.for_version(version) do
        Actuator.DataModel.trigger_schema(source)
      end

    Map.put(model || %{"type" => "object", "additionalProperties" => true}, "title", place.type)
  end

  defp path_item(%Transducer{} = t) do
    place = ExCpn.Net.place(Transducer.net(t), t.entry_place)

    %{
      "post" => %{
        "operationId" => "actuate-#{t.name}",
        "summary" => "Queue a job with the body as the token on #{t.entry_place}",
        "description" =>
          "Body becomes one job; when it runs, the body is the token on `#{t.entry_place}` (type `#{place.type}`). " <>
            "A body of `{\"type\": \"confirmation\", \"job\": id}` is instead the caller confirming that job's run contained the threat; it ends the MTTC clock." <>
            label_sentence(t),
        "requestBody" => %{
          "required" => true,
          "content" => %{
            "application/json" => %{
              "schema" => %{
                "anyOf" => [
                  token_schema(t, place),
                  %{
                    "type" => "object",
                    "title" => "corroboration",
                    "description" =>
                      "One caller's agreement that the run paused at a relax may proceed (PRD PR-08); callers are counted by credential",
                    "required" => ["type", "job"],
                    "properties" => %{
                      "type" => %{"type" => "string", "enum" => ["corroboration"]},
                      "job" => %{"type" => "integer"}
                    }
                  },
                  %{
                    "type" => "object",
                    "title" => "confirmation",
                    "description" => "Containment confirmation for a contained job",
                    "required" => ["type", "job"],
                    "properties" => %{
                      "type" => %{"type" => "string", "enum" => ["confirmation"]},
                      "job" => %{"type" => "integer"}
                    }
                  }
                ]
              }
            }
          }
        },
        "security" => [%{"caller" => []}],
        "responses" => %{
          "401" => %{"description" => "No credential issued for this transducer to the caller"},
          "413" => %{"description" => "The body exceeds the configured listener body limit"},
          "422" => %{
            "description" =>
              "The body does not fit the version's data model: `violations` lists `field` and `message`"
          },
          "200" => %{
            "description" =>
              "Confirmation recorded (`status`, `job`, `confirmed_at`), or a repeated detection id within the window: `status` duplicate and the existing `job`"
          },
          "202" => %{"$ref" => "#/components/responses/Accepted"},
          "400" => %{"description" => "A confirmation without a job id"},
          "409" => %{
            "description" =>
              "The job is not contained, or is already confirmed; `error` names its status"
          },
          "503" => %{
            "description" =>
              "The journal cannot be written or the queue is full; retry after `retry-after`"
          },
          "404" => %{"$ref" => "#/components/responses/NotFound"}
        }
      }
    }
  end

  defp journal_path(%Transducer{name: name}) do
    {"/t/#{name}/jobs/{id}/journal",
     %{
       "get" => %{
         "operationId" => "journal-#{name}",
         "summary" =>
           "The job's journal as a CloudEvents 1.0 batch; verify it with mix actuator.verify",
         "parameters" => [
           %{
             "name" => "id",
             "in" => "path",
             "required" => true,
             "schema" => %{"type" => "integer"}
           },
           %{
             "name" => "lineage",
             "in" => "query",
             "required" => false,
             "schema" => %{"type" => "boolean"},
             "description" =>
               "true adds the policy behind the run: the version's acceptance, approval and deployment, and the entries carried from the authoring environment"
           }
         ],
         "responses" => %{
           "200" => %{
             "description" => "Every event of the run, content-addressed and chained",
             "content" => %{
               "application/cloudevents-batch+json" => %{"schema" => %{"type" => "array"}}
             }
           },
           "404" => %{"$ref" => "#/components/responses/NotFound"}
         }
       }
     }}
  end

  defp detection_journal_path(%Transducer{name: name}) do
    {"/t/#{name}/detections/{id}/journal",
     %{
       "get" => %{
         "operationId" => "detection-journal-#{name}",
         "summary" =>
           "The run for a detection id with the policy behind it, as a CloudEvents 1.0 batch (PRD PR-20)",
         "parameters" => [
           %{
             "name" => "id",
             "in" => "path",
             "required" => true,
             "schema" => %{"type" => "string"},
             "description" => "The value of the trigger's detection-id field"
           }
         ],
         "responses" => %{
           "200" => %{
             "description" =>
               "The run's events, then the version's own, then the ones carried from the authoring environment",
             "content" => %{
               "application/cloudevents-batch+json" => %{"schema" => %{"type" => "array"}}
             }
           },
           "404" => %{"$ref" => "#/components/responses/NotFound"}
         }
       }
     }}
  end

  defp mttc_path(%Transducer{name: name}) do
    {"/t/#{name}/mttc",
     %{
       "get" => %{
         "operationId" => "mttc-#{name}",
         "summary" => "Mean time to containment from the journal: accepted to confirmed",
         "responses" => %{
           "200" => %{
             "description" =>
               "`mttc_s`, `p50_s`, `p95_s` in seconds over confirmed runs; `confirmed`, `unconfirmed_contained`, `counts` by status; `reason` when there is nothing to average",
             "content" => %{"application/json" => %{"schema" => %{"type" => "object"}}}
           },
           "404" => %{"$ref" => "#/components/responses/NotFound"}
         }
       }
     }}
  end

  defp job_path(%Transducer{name: name}) do
    {"/t/#{name}/jobs/{id}",
     %{
       "get" => %{
         "operationId" => "job-#{name}",
         "summary" => "Status and outcome of one job",
         "parameters" => [
           %{
             "name" => "id",
             "in" => "path",
             "required" => true,
             "schema" => %{"type" => "integer"}
           }
         ],
         "responses" => %{
           "200" => %{"$ref" => "#/components/responses/Job"},
           "404" => %{"$ref" => "#/components/responses/NotFound"}
         }
       }
     }}
  end

  defp accepted_schema do
    %{
      "type" => "object",
      "required" => ["status", "job", "transducer", "place", "href"],
      "properties" => %{
        "status" => %{"type" => "string", "enum" => ["queued"]},
        "job" => %{"type" => "integer"},
        "transducer" => %{"type" => "string"},
        "place" => %{"type" => "string"},
        "href" => %{"type" => "string"}
      }
    }
  end

  defp job_schema do
    %{
      "type" => "object",
      "required" => ["id", "transducer", "status", "token"],
      "properties" => %{
        "id" => %{"type" => "integer"},
        "transducer" => %{"type" => "string"},
        "status" => %{"type" => "string", "enum" => Job.statuses()},
        "code" => %{
          "type" => "integer",
          "nullable" => true,
          "description" =>
            "HTTP status of the outcome: 200 on success, the downstream status when it refused, 504 downstream timeout, 502 other transport failure"
        },
        "token" => %{"type" => "object"},
        "result" => %{"type" => "object", "nullable" => true},
        "queued_at" => %{"type" => "string", "format" => "date-time"},
        "started_at" => %{"type" => "string", "format" => "date-time", "nullable" => true},
        "finished_at" => %{"type" => "string", "format" => "date-time", "nullable" => true}
      }
    }
  end

  # PRD PR-06: the policy label a target must carry before this version changes it.
  defp label_sentence(%Transducer{} = t) do
    case Actuator.Versions.current(t) do
      %{label: label} when is_binary(label) ->
        " Changes are sent only to targets carrying the policy label `#{label}`; GET /labels/#{label} decodes it."

      _ ->
        ""
    end
  end
end
