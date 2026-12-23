<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# AshRules

<!-- package-card:overview:start -->

Rules as data for Ash: declare predicates once, then ask them of one record or of a whole set. Missing data is always unknown, never a pass.

- **Status:** early. 0.x and git only. The test suite holds every evaluator to the same answers.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a rule, a decision table or a constraint. It decides from facts. It never calls a model and never reads an unconfirmed observation.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

Declare the predicates once:

```elixir
defmodule MyApp.Compliance.Rules do
  use AshRules

  fact_schema do
    fact :status, :atom, one_of: [:active, :suspended]
    fact :jurisdiction, :atom
    fact :has_valid_kyc, :boolean, missing: :unknown
  end

  rule "active regulated customer requires valid KYC",
    id: "kyc.valid_required",
    severity: :medium do
    when_requires has(:customer, :status, :active),
                  has(:customer, :jurisdiction, :regulated)
    fails_when neg(:customer, :has_valid_kyc, true)
    outcome :noncompliant, gap: "kyc.valid_required"
  end
end
```

Evaluate them **per subject** — with an outcome and full provenance:

```elixir
{:ok, result} =
  AshRules.evaluate(MyApp.Compliance.Rules, [
    {:customer, :status, :active},
    {:customer, :jurisdiction, :regulated}
  ])

result.overall
#=> :unknown
```

No `has_valid_kyc` fact was supplied, so the answer is `:unknown`. It is not a violation and it is not a pass:
missing data never becomes either.

Evaluate them **over a set** — the same predicates, compiled into Ash queries
over the fact table, partitioning subjects three ways:

```elixir
predicates = [
  has(var(:s), :status, :active),
  neg(var(:s), :has_valid_kyc, true)
]

{:ok, membership} =
  AshRules.membership(MyApp.Compliance.Rules, predicates, fact_resource_or_triples)

membership.in      #=> subjects an admitted fact puts in
membership.out     #=> subjects an admitted fact puts out
membership.unknown #=> subjects no fact decides — never folded either way
```

A saved filter, a segment and a bulk selection are all that call. A compliance rule uses the same predicates, so a
filter and a rule cannot disagree about what "active" means.

## Why rules as data

A rule in a controller is found by reading code. A rule here is a value: it can be hashed, stored, compared, shown to
the person who approves it, and run again years later with the same answer. A rule set compiles to an immutable bundle
with a content hash, and every result names the hash that produced it.

Three words matter when you read a result:

- **in**: a fact says the predicate holds.
- **out**: a fact says it does not.
- **unknown**: no fact decides it. Count these and act on them; they are work to do.

## Installation

Not yet on Hex. As a git dependency:

```elixir
defp deps do
  [
    {:ash_rules, github: "lukegalea/ash_rules"}
  ]
end
```

Wongi.Engine is an **optional** dependency. Add `{:wongi_engine, "~> 0.9"}` to
your own deps to get the Rete adapter; without it, everything else works and
`AshRules.Evaluator.Wongi` is a stub returning
`{:error, :wongi_not_available}`. `AshRules.Evaluator.Direct` — the default —
needs nothing beyond `ash`, `spark` and `jason`.

There is no Igniter installer task (no `Mix.Tasks.AshRules.Install`) and
`.formatter.exs` exports no `locals_without_parens`, so formatter wiring for
the DSL is the host's own.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `wongi_engine` | A Rete engine for incremental re-evaluation, with the same answers as the default evaluator. | optional dependency | [code](lib/ash_rules/evaluator/wongi.ex) |
| `ash_compliance` | Control catalogs compiled into rule bundles, with findings and an evaluation log. | joined by the host, or by the other package | [code](lib/ash_rules/ir.ex) |
| `ash_judgments` | Rules and filters over facts that a model observed and a table or a person admitted. | joined by the host, or by the other package | [code](lib/ash_rules/evaluator/set.ex) |
| `ash_agent_tools` | Coding agents that list your rule sets and try facts against them without writing anything. | development and tests | [code](lib/ash_rules/info.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`use AshRules`](lib/ash_rules/dsl.ex) | DSL: fact schemas and rules |
| [`AshRules.evaluate/3`, `membership/4`](lib/ash_rules.ex) | functions: one subject, or a set |
| [`AshRules.Evaluator`](lib/ash_rules/evaluator.ex) | behaviour, for another engine |
| [`AshRules.Standings`](lib/ash_rules/standings.ex) | membership-change events |
| [`AshRules.Replay`](lib/ash_rules/replay.ex) | what a changed rule set would have decided |
| [`AshRules.Describe`](lib/ash_rules/describe.ex) | a rule in plain sentences, computed from the rule |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

- [See why a control is breached](https://github.com/lukegalea/ash_enterprise/blob/main/docs/journeys/en/see_why_a_control_is_breached.md)

![Findings in ash_enterprise: a row with missing evidence reads "cannot evaluate", and is never shown as compliant](documentation/assets/findings-explanations.png)

A worked example that CI runs: [`test/set_membership_property_test.exs`](test/set_membership_property_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- It returns membership changes as events and starts nothing itself. Acting on them is the host's code.
- It stores nothing. Keeping bundles, facts and findings is the host's job, or `ash_compliance`'s.
- A set expression is a conjunction over one subject. There is no `or` across subjects yet.
- A subject with no facts at all cannot be listed from a fact table. Join your own resource to find it.
- No installer: you add formatter wiring for the DSL yourself.

<!-- package-card:limits:end -->

## Guides

- [How it fits together](documentation/topics/how-it-fits-together.md): the layers, the three evaluators, what a
  result holds and how it is tested.
- [Rules and fact schemas](documentation/topics/rules-and-fact-schemas.md): the DSL, absence, variables, metadata.
- [Evaluators](documentation/topics/evaluators.md): the behaviour, the engines and the parity contract.
- [Standing queries](documentation/topics/standing-queries.md): events when membership changes.
- [What it refuses](documentation/topics/what-it-refuses.md): every refusal, word for word.
- [Lesson 17 of the tutorial](https://github.com/lukegalea/ash_enterprise/blob/main/tutorial/17_rules.livemd): rules in
  a running application.

## Contributing

Issues and PRs at [github.com/lukegalea/ash_rules](https://github.com/lukegalea/ash_rules).
`mix compile --warnings-as-errors`, `mix test`, `mix format --check-formatted`
and `mix credo --strict` must pass; CI runs all four.

## Licence

MIT.
