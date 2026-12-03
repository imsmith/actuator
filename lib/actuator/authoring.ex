defmodule Actuator.Authoring do
  @moduledoc """
  The authoring environment: a policy document plus a catalog becomes a
  projection on every edit, and an accepted projection becomes a transducer.

  Colocated with the runtime for now (PRD §1.2, colocated case); the
  namespace is the seam for the later split into its own release.

  * `Actuator.Authoring.Catalog` loads the catalog directory.
  * `Actuator.Authoring.Document` parses the Markdown policy document.
  * `Actuator.Authoring.Template` derives request templates from OpenAPI operations.
  * `Actuator.Authoring.Derive` turns a document into statement, data model, net and diagnostics.
  * `Actuator.Authoring.Simulate` runs the generated net on a sample trigger.
  * `Actuator.Authoring.Session` composes the above into one projection and accepts it.
  """
end
