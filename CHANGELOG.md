# Changelog

## Unreleased

### Breaking changes

- Only live calls go out. A call reads its execution context from the action's context
  (`context: %{execution_context: :live}`; `AshOperations.ExecutionContext`). `:live` goes to the
  section's `transport`. `:scenario`, `:eval` and `:shadow` go to the section's new `stub` option,
  a module implementing `AshOperations.Transport` that answers from the request alone, or fail
  with the new reason `:effect_refused` and `provider_code` `"not_live"` when no stub is declared.
  A missing, unknown or unreadable context (`nil`, a value outside the four, a struct such as
  `%Ash.NotLoaded{}` or `%Ash.ForbiddenField{}`, an `{:error, _}`) fails with `:effect_refused`
  and `provider_code` `"execution_context_missing"`, `"execution_context_unknown"` or
  `"execution_context_unreadable"`, stub or not. Nothing is sent and neither the stub nor the
  disclosure gate is asked. `AshOperations.Error` has a new `execution_context` field, and the
  transport's `meta` a new `execution_context` key.

  **To upgrade**, pass `context: %{execution_context: :live}` on every call your live work makes,
  `AshOperations.Reconcile.find/5` included. A call without it is refused.

- Clear the `mix hex.audit` advisories: ash 3.39.1 (EEF-CVE-2026-126333, EEF-CVE-2026-135701, EEF-CVE-2026-137159, EEF-CVE-2026-140867) and yaml_elixir 2.13.0 (EEF-CVE-2026-140436).
- The installer's documentation helper moved out of the `Mix.Tasks` namespace, so generated task
  listings no longer show it as a task.
- The webhook ingress answers 408 when the body read times out. Bandit raises with an atom
  `plug_status` (`:request_timeout`); the status is now resolved with `Plug.Exception.status/1`.
- The minimum supported Elixir is now 1.20 (was 1.18).
- First extraction: the `operations` DSL, `AshOperations.Http` transport over `Req`, the shared
  retry table, typed errors, spec pinning, reconciliation, the disclosure gate and the webhook
  ingress plug.

### Added

- The deliveries surface (`AshOperations.A2ui.Deliveries`) says "Choose a delivery to see it here."
  in its detail card while no delivery is chosen, where the card drew every label with a dash. The
  text is the label `:delivery_no_record` (gettext domain `ash_operations_surfaces`). It uses the
  `no_record_text` option of ash_a2ui's `:detail` component (admin catalog 3.85); with an older
  `ash_a2ui` the option is left out and the surface is drawn as before
  (`AshOperations.A2ui.no_record_text?/0`). The basic catalog is unchanged. The locked `ash_a2ui`
  moves to a commit that has the option.

- A call names itself. `meta.correlation_id` (a UUID per call, beside `meta.call` and never taken
  from it) is on the request's telemetry (`:start`, `:stop`, `:exception`) and in a new
  `AshOperations.Error` field `correlation_id`, on every error the call returns, including the
  ones that send nothing (`:bad_request`, `:disclosure_refused`, `:not_configured`). A caller
  that already has an id passes it as `context: %{correlation_id: uuid}`; anything that is not a
  UUID fails the call with `:bad_request` and `provider_code` `"invalid_correlation_id"`, nothing
  sent. The provider's `x-request-id` response header is the `request_id` on the `:stop` event
  and on an error whose `classify/1` set none; a successful response map carries it too.
- `AshOperations.SignedLink.fetch/2`: fetches a provider's signed storage link (a presigned S3 or
  signed GCS URL) with no credentials and no headers of ours. `https` only, a caller allow-list
  checked before any request, no redirect, no retry, the body streamed under a byte cap, nothing
  logged. Errors are atoms: `:untrusted_host`, `:output_too_large`, `:expired`, `:download_failed`.
- `Verifiers.SpecResolves`: with a section `spec`, an `in: :query` param of a list type that the
  spec lists as an array must be sent the way the spec says: the spec's `style` is `form` and its
  `explode` equals the param's. Anything else fails compilation, naming the operation and the
  param. A param the spec does not list, or lists as a scalar, is not judged. `Spec.load/1`
  indexes each endpoint's array query params (path item and operation `parameters`, local `$ref`s
  followed); `Spec.query_array/4` reads them. A param described by `content` rather than
  `schema`, or whose schema reaches an array only through `allOf`, `oneOf` or `anyOf`, is not
  indexed, so it is not judged.
- `param`: an `explode` option (default `true`, one repeated key per element: `?ids=a&ids=b`).
  `explode: false` sends a list-valued query param as one value, its elements joined with commas
  (`?ids=a,b`, OpenAPI `style: form, explode: false`). The compiler refuses it on a param that is
  not `in: :query`.
- `param`: with `explode: false`, a list element that contains a comma is refused instead of
  reaching the provider as two elements. The action fails with reason `:bad_request`, as for an
  invalid path param, and `provider_code` `"invalid_query_param:<name>"`. Nothing is sent. This is
  deliberately stricter than RFC 6570, which would send the element's comma as `%2C` beside the
  literal separator: a provider that decodes the query before splitting still reads two elements.
- An argument that cannot go on the wire names itself: the action's `:bad_request` error carries
  `provider_code` `"invalid_path_param:<name>"`, `"invalid_query_param:<name>"` or
  `"invalid_part:<name>"` (the declared name, never the value). `AshOperations.Request.build/2`
  returns `{:error, {code, message}}` for it (was `{:error, message}`).
- A `nil` element in a list query param, either `explode`, is refused the same way
  (`"invalid_query_param:<name>"`, nothing sent); it went out as the string `"nil"`. Ash already
  refuses one when casting the argument, so only a param declared with `nil_items?: true`, or a
  direct `AshOperations.Request.build/2` call, reached the builder with one.
- `param`: with `explode: false`, the comma between a list's elements goes out unencoded
  (`?ids=a,b`, as OpenAPI serializes `style: form, explode: false`); it went out as `%2C`, which a
  provider that splits the raw query on the comma reads as one element. Each element is still
  encoded. `AshOperations.Http` now writes the query string itself rather than through `Req`'s
  `params:`, which decodes and re-encodes the whole query; every other param's bytes are
  unchanged. A transport whose `:req_options` carry `params:` now raises `ArgumentError` on a
  call, before anything is sent: `Req` would re-encode the query, separator included.
  `AshOperations.Transport.request()`'s query value may now be a list of strings, only
  for an `explode: false` param: a transport that implements `AshOperations.Transport` itself
  joins it with a literal comma.
- `param`: `explode: false` on a type that is not `{:array, type}` fails compilation. A string
  joined by the caller would bypass the separator check; Ash refuses a string for a list type.
- `operation`: a `max_attempts` option that takes the place of the transport's for that operation.
  `max_attempts 1` sends once and never waits, for a caller holding a lock or a person's request.
- `AshOperations.Webhook.Provider`: an optional `payload_shape/0` (`:object`, the default, or
  `:array`), for a provider that posts a batch of events as one top-level JSON array. The ingress
  answers 400 when the top-level value has the other shape.
- `AshOperations.Webhook.Signature.valid_ecdsa_sha256?/3`: verifies a base64 DER ECDSA signature
  over SHA-256 against any one of several public keys (base64 DER SubjectPublicKeyInfo or PEM),
  for providers that sign webhooks with a key pair rather than a shared secret.
- The transport sees the call: `meta.call` holds the action's `actor`, `tenant` and the values of
  its `in: :context` params. A new param location, `in: :context`, is an action argument that is
  never put on the wire.
- `AshOperations.Http`: an optional `config/1`, called with the operation's metadata instead of
  `config/0` when a transport defines it, so the base URL and credential can depend on the call. It
  may refuse with `{:error, reason}` or `{:error, {reason, code}}`. A transport defining neither
  `config/0` nor `config/1` no longer compiles.
- `AshOperations.Http`: an optional `sign/3` callback receives the exact body bytes sent and
  returns extra headers. A JSON body is now encoded by the transport rather than by Req's `json:`
  option, with the same encoder and the same default `content-type` and `accept` headers, so the
  bytes on the wire are unchanged.
- `AshOperations.Http`: a `redirect` config key (default `true`, Req's behaviour). `false` leaves
  a 3xx unfollowed, failing with reason `:bad_request` and its status.

- `AshOperations.Resources.Delivery`: a resource macro a host instantiates on its own base
  resource, giving the inbound webhook delivery record (provider, endpoint, delivery id, event
  type, subject, signature verdict, follow-up state, timestamps; no body, no headers) with
  `record` (idempotent on `(provider, dedup_key)`), `mark_followed_up`, `awaiting_follow_up` and
  `volume_report`.
- `AshOperations.Resources.Delivery` options and functions, asked for by its first host:
  `settle_changes:` layers host changes on `mark_followed_up` so a host's follow-up is that one
  settle path instead of a hand-written action; `subject_required?: true` makes `subject_id`
  mandatory; `recorded?/2` reports whether a `(provider, dedup_key)` is stored. Settling a
  delivery that is no longer `received` is a no-op that returns the stored row. The migration
  defaults for adopting the macro on an existing table are documented.
- `AshOperations.A2ui.Deliveries`: an optional ash_a2ui surface over the delivery resource (table
  with search, facets and range filter, detail, per-provider report, and an optional "Reconcile
  now" row action over a host-named action). ash_a2ui is an optional dependency; the package
  compiles and tests without it (`ASH_OPERATIONS_NO_A2UI=1`).
- `AshOperations.Gettext` and `AshOperations.Surfaces.Labels`: the surface labels as an
  `ash_operations_surfaces` gettext domain, English shipped.
