# AshOperations

<!-- package-card:overview:start -->

Declare a provider's HTTP operations on an Ash resource: one generic action per operation, a spec pinned at compile time, one retry table and typed errors.

- **Status:** early. Git only. The v0.1.0 tag is behind main, and the execution context change there is breaking.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a schema or a type. Operations, params and a pinned API description are declared and checked at compile time. A fixed table decides what is retried.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

Declare a provider's HTTP operations on an Ash resource. Each one becomes a generic Ash action and a code interface
function, so an outbound call takes your actor, your tenant and your resource's policies like any other action.

```elixir
defmodule Acme.Api do
  use AshOperations.Http

  @impl true
  def config do
    case System.get_env("ACME_API_KEY") do
      key when key in [nil, ""] -> {:error, :not_configured}
      key -> {:ok, %{base_url: "https://api.acme.example", auth: {:bearer, key}}}
    end
  end
end

defmodule Acme.Widgets do
  use Ash.Resource, domain: Acme.Domain, extensions: [AshOperations]

  operations do
    provider :acme
    transport Acme.Api
    spec "priv/vendor/acme/openapi.json"
    spec_sha256 "306e2a51a9d8342ef381e377ea9b3b585694a094d8cf2048b9571336e1e2461b"

    operation :list_widgets, :get, "/widgets" do
      param :name_contains, :string, as: "nameContains"
    end

    operation :create_widget, :post, "/widgets" do
      reconcile_with :list_widgets
      param :name, :string, in: :body, allow_nil?: false
    end
  end

  resource do
    require_primary_key? false
  end
end

case Acme.Widgets.create_widget(%{name: "sprocket"},
       actor: actor,
       context: %{execution_context: :live}
     ) do
  {:ok, body} ->
    {:ok, body}

  {:error, error} ->
    case AshOperations.Error.reason(error) do
      :ambiguous ->
        AshOperations.Reconcile.find(Acme.Widgets, :create_widget, %{name_contains: "sprocket"}, & &1["data"],
          actor: actor,
          context: %{execution_context: :live}
        )

      :rate_limited -> :snooze
      _ -> :fail
    end
end
```

## Why declare operations

- **One HTTP client per provider.** A transport module holds the only `Req` call and reads its secrets in
  `config/0`, at call time. A param named like a credential fails compilation.
- **A pinned spec.** Point at a vendored OpenAPI 3.x JSON file and its sha-256. A method and path the document does
  not publish, or an edited file without a new pin, fails compilation.
- **One retry table.** 429 honours `Retry-After`. A non-idempotent call that times out or gets a 5xx is never
  re-sent and fails `:ambiguous`. A wait over the cap is reported, not slept.
- **Only live calls go out.** A call without `execution_context: :live` is answered by your stub or refused.

## Installation

Not on Hex. Pin a commit; the old `v0.1.0` tag predates much of this page:

```elixir
def deps do
  [{:ash_operations, github: "lukegalea/ash_operations", ref: "11e18d701e64cb4c91fa0f51625ffbadad4dba52"}]
end
```

It needs Elixir 1.20 or later; CI runs OTP 27 and 28. A package that pins another commit of `ash_operations` needs
`override: true` on your entry.

Add `import_deps: [:ash_operations]` to `.formatter.exs` so the DSL formats without parentheses. With
[Igniter](https://hexdocs.pm/igniter) in your project, `mix ash_operations.install` does that and writes a
commented provider example.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_a2ui` | A table, detail and report screen over the webhooks you received. | optional dependency | [code](lib/ash_operations/a2ui/deliveries.ex) |
| `ash_operations_github` | Ready-made declarations for reading GitHub repository rules and branch protection. | joined by the host, or by the other package | [code](lib/ash_operations.ex) |
| `ash_compliance` | Evidence collected from a provider through the same declared, policy-checked calls. | joined by the host, or by the other package | [code](lib/ash_operations.ex) |
| `igniter` | An install task that adds the formatter entry and an example provider. | optional dependency | [code](lib/mix/tasks/ash_operations.install.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`operations` section](lib/ash_operations.ex) | DSL on a resource: one generic action per operation |
| [`use AshOperations.Http`](lib/ash_operations/http.ex) | behaviour: the provider's only HTTP client |
| [`AshOperations.DisclosureGate`](lib/ash_operations/disclosure_gate.ex) | behaviour: your say before classified data is sent |
| [`AshOperations.Reconcile`](lib/ash_operations/reconcile.ex) | function: find what an ambiguous call may have created |
| [`AshOperations.Webhook.Ingress`](lib/ash_operations/webhook/ingress.ex) | plug: verifies a provider's webhook and hands it to you |
| [`AshOperations.SignedLink`](lib/ash_operations/signed_link.ex) | function: fetch a signed storage link with no credentials |
| [`AshOperations.Resources.Delivery`](lib/ash_operations/resources/delivery.ex) | macro: the received-webhook record on your resource |
| [`AshOperations.A2ui.Deliveries`](lib/ash_operations/a2ui/deliveries.ex) | optional ash_a2ui surface over that record |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

A worked example that CI runs: [`test/ash_operations_test.exs`](test/ash_operations_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- It ships no provider declarations. You write them, or use a package that does.
- It never re-sends a non-idempotent call, and it does not resolve an ambiguous one by itself.
- It runs no jobs. Snoozing, retrying later and de-duplicating webhooks are your code.
- A live call needs `context: %{execution_context: :live}`; anything else is stubbed or refused.
- A disclosure gate is yours to write. The library only asks it.
- The vendored API description must be OpenAPI 3.x as JSON.

<!-- package-card:limits:end -->

## Guides

- [Getting started](documentation/tutorials/getting-started.md): a provider from transport to call.
- [Operator surfaces](documentation/tutorials/operator-surfaces.md): the delivery record and the screen over it.
- [DSL reference](documentation/dsls/DSL-AshOperations.md): every option.
- [Usage rules](usage-rules.md) and [changelog](CHANGELOG.md).

## Development

See [CONTRIBUTING.md](https://github.com/lukegalea/ash_operations/blob/main/CONTRIBUTING.md) for the checks CI runs, and [SECURITY.md](https://github.com/lukegalea/ash_operations/blob/main/SECURITY.md) to report a problem.

## Licence

MIT. See [LICENSE](https://github.com/lukegalea/ash_operations/blob/main/LICENSE).
