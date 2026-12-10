defmodule AshOperations do
  @moduledoc """
  The declared-operation core: declare what a provider's
  API offers, get one policy-gated generic Ash action per operation, and let one
  transport module hold the only HTTP client for that provider.

      operations do
        provider :acme
        transport MyApp.Provider.Proxy
        spec "priv/vendor/acme/api-reference.json"
        spec_sha256 "dbbbdff8…"
        disclosure_gate MyApp.Extraction.Gate

        operation :upload_file, :post, "/files/upload" do
          request :multipart
          reconcile_with :list_files
          discloses? true
          param :file, :map, in: :part, allow_nil?: false
        end

        operation :list_files, :get, "/files" do
          param :name_contains, :string, as: "nameContains"
        end
      end

  Every operation becomes `action <name>, :map` plus a code interface of the
  same name. The action returns the provider's decoded body.

  ## What the core guarantees

    * **One HTTP client per provider.** The `transport` is the only module that
      speaks HTTP for the provider. Operations never carry a
      credential: `Verifiers.Declaration` refuses a param shaped like one.
    * **The spec is pinned.** With `spec` set, every operation's method and path
      must exist in the vendored OpenAPI document, whose sha-256 must equal
      `spec_sha256` (`Verifiers.SpecResolves`). Editing the file without the pin,
      declaring an endpoint the provider does not publish, or sending a list
      query param another way than the spec's `style` and `explode`, fails
      compilation.
      A provider without a published spec declares `documented_at` per operation
      instead.
    * **Ambiguity is explicit.** A non-idempotent operation that times out or
      gets a 5xx is never re-sent; it fails with reason `:ambiguous`. Every
      non-idempotent operation must name the read it is reconciled through
      (`reconcile_with`) or opt out with `reconcile_with :none`.
      `AshOperations.Reconcile` runs that read.
    * **Disclosure is gated.** An operation marked `discloses? true` takes a
      required `disclosure_ref` argument and calls the section's
      `disclosure_gate` before any byte leaves; a refusal sends nothing.
    * **Effects are declared.** `effect` (`:read` or `:write`, defaulted from the
      method) is carried into telemetry.
    * **Only live calls go out.** A call reads its execution context from the action's
      context (`context: %{execution_context: :live}`). Outside `:live` the section's
      `stub` answers, or the call fails with reason `:effect_refused`. A missing, unknown
      or unreadable context is refused, stub or not: it is never assumed live
      (`AshOperations.ExecutionContext`).
    * **The transport sees the call.** `meta.call` carries the action's actor, its
      tenant and the values of its `in: :context` params, so a transport can choose a
      per-call destination or credential (`c:AshOperations.Http.config/1`) without
      any of it becoming a request field.

  The core names no host module: the host supplies the transport, the stub, the gate
  and the resource's policies. That keeps it promotable to a package.
  """

  alias AshOperations.{Operation, Param}

  @param %Spark.Dsl.Entity{
    name: :param,
    describe: "One input to the operation: an action argument and one request field.",
    target: Param,
    args: [:name, :type],
    identifier: :name,
    schema: [
      name: [type: :atom, required: true, doc: "The action argument name (snake_case)."],
      type: [type: :any, required: true, doc: "The Ash type of the argument."],
      as: [type: :string, doc: "The provider's own name for the field. Defaults to `name`."],
      in: [
        type: {:one_of, [:query, :path, :body, :part, :context]},
        default: :query,
        doc: """
        Where the value goes: a query parameter, a `{placeholder}` path segment,
        a top-level JSON body field, or a multipart part. A `:part` value is a
        string, or `%{content: binary, filename: String.t(), content_type: String.t()}`
        for a file. A `:context` value never goes on the wire: the transport reads
        it from `meta.call.context_params` (to pick a per-call base URL or
        credential, say).
        """
      ],
      explode: [
        type: :boolean,
        default: true,
        doc: """
        For an `in: :query` param with a list value. `true` repeats the key once
        per element (`?ids=a&ids=b`, OpenAPI `style: form, explode: true`).
        `false` sends one value, the elements joined with commas (`?ids=a,b`,
        `style: form, explode: false`); each element is encoded, the commas
        between them are not. An element that itself holds a comma cannot be
        told apart from the separator, so the call is refused and nothing is
        sent: the action fails with reason `:bad_request` and `provider_code`
        `"invalid_query_param:<name>"`. That is deliberately stricter than
        RFC 6570, which would send the element's comma as `%2C` beside the
        literal separator: a provider that decodes the query before splitting
        still reads two elements. `explode: false` on any other location, or on
        a type that is not `{:array, type}`, fails compilation.
        """
      ],
      allow_nil?: [type: :boolean, default: true, doc: "Whether the argument may be omitted."],
      default: [type: :any, doc: "Default argument value."],
      constraints: [type: :keyword_list, default: [], doc: "Ash type constraints."],
      description: [type: :string, doc: "Argument description."],
      sensitive?: [
        type: :boolean,
        default: false,
        doc: "Marks the argument sensitive, so Ash redacts it from inspect output."
      ]
    ]
  }

  @operation %Spark.Dsl.Entity{
    name: :operation,
    describe: "A provider operation; becomes one generic action of the same name.",
    target: Operation,
    args: [:name, :method, :path],
    identifier: :name,
    transform: {Operation, :transform, []},
    entities: [params: [@param]],
    schema: [
      name: [type: :atom, required: true, doc: "The generated action's name."],
      method: [
        type: {:one_of, [:get, :post, :put, :patch, :delete]},
        required: true,
        doc: "The HTTP method."
      ],
      path: [
        type: :string,
        required: true,
        doc: "Path relative to the transport's base URL; `{param}` placeholders allowed."
      ],
      description: [type: :string, doc: "The generated action's description."],
      request: [
        type: {:one_of, [:json, :multipart, :none]},
        doc: "Request body encoding. Defaults to `:json` for post, put and patch, else `:none`."
      ],
      response: [
        type: {:one_of, [:json, :binary, :none]},
        default: :json,
        doc: """
        `:json` decodes with floats as `Decimal`. `:binary`
        returns `%{"content" => binary, "content_type" => type}`. `:none`
        returns `%{}`.
        """
      ],
      timeout: [
        type: :pos_integer,
        default: 15_000,
        doc: "Receive timeout in milliseconds for one attempt."
      ],
      max_attempts: [
        type: :pos_integer,
        doc: """
        Attempts for this operation, the first included, in place of the transport's
        `max_attempts`. `1` sends once and never waits, for a caller that cannot hold
        what it holds across retries (a row lock, a request a person is waiting on).
        """
      ],
      idempotent?: [
        type: :boolean,
        doc: """
        Whether re-sending is safe after a timeout or 5xx. Defaults to true for
        get, put and delete, false for post and patch.
        """
      ],
      effect: [
        type: {:one_of, [:read, :write]},
        doc: "What the call does at the provider. Defaults to `:read` for get, else `:write`."
      ],
      reconcile_with: [
        type: :atom,
        doc: """
        The idempotent read operation that finds what an ambiguous call may have
        created, or `:none` to opt out. Required on non-idempotent operations.
        """
      ],
      discloses?: [
        type: :boolean,
        default: false,
        doc: """
        Whether the call sends data the host classifies (documents, personal
        data). Adds a required `disclosure_ref` argument and runs the section's
        `disclosure_gate` before anything is sent.
        """
      ],
      documented_at: [
        type: :string,
        doc: """
        For a provider with no published machine-readable spec: the URL of the
        documentation this operation was declared from. Ignored when the section
        has a `spec`.
        """
      ]
    ]
  }

  @operations %Spark.Dsl.Section{
    name: :operations,
    describe: "Declared provider operations, one generic action each.",
    schema: [
      provider: [
        type: :atom,
        required: true,
        doc: "The provider's name, carried into errors and telemetry."
      ],
      transport: [
        type: {:behaviour, AshOperations.Transport},
        required: true,
        doc: "The module that performs requests: the provider's only HTTP client."
      ],
      spec: [
        type: {:or, [:string, {:tuple, [:atom, :atom, :string]}]},
        doc: """
        Where the vendored OpenAPI 3.x JSON document lives: a path relative to
        the project root, or a `{:priv, otp_app, path}` tuple naming the file
        under that application's `priv` directory (a package's vendored spec).
        Every operation must exist in it, and a list query param it lists as an
        array must be declared with its `explode`.
        """
      ],
      spec_sha256: [
        type: :string,
        doc: "Lowercase hex sha-256 of the `spec` file. Required with `spec`."
      ],
      disclosure_gate: [
        type: {:behaviour, AshOperations.DisclosureGate},
        doc: "Consulted before every `discloses? true` operation sends anything."
      ],
      stub: [
        type: {:behaviour, AshOperations.Transport},
        doc: """
        What answers a call made in the `:scenario`, `:eval` or `:shadow` execution context,
        in place of `transport`. It receives the same built request and `meta` (with
        `meta.execution_context`) and must never reach outside the application. Without
        it, such a call fails with reason `:effect_refused`. It never answers a call whose
        context is missing, unknown or unreadable. See `AshOperations.ExecutionContext`.
        """
      ],
      telemetry_prefix: [
        type: {:list, :atom},
        default: [:operations, :request],
        doc: "Prefix of the `:start`, `:stop` and `:exception` span events."
      ]
    ],
    entities: [@operation]
  }

  use Spark.Dsl.Extension,
    sections: [@operations],
    transformers: [AshOperations.Transformers.AddOperationActions],
    verifiers: [
      AshOperations.Verifiers.Declaration,
      AshOperations.Verifiers.SpecResolves
    ]
end
