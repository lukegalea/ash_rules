<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# Change Log

All notable changes to this project will be documented in this file.
See [Conventional Commits](https://conventionalcommits.org) for commit guidelines.

<!-- changelog -->

## [Unreleased]

Requires Elixir 1.20 or later.

Nothing has been released yet. Everything below is the initial body of work.

### Breaking Changes:

- Open names are strings; the IR never makes an atom (AST-193, Iron Law 10).
  Fact names, `one_of` values, dependencies, variable names and the values of
  `:atom` facts are strings in the compiled IR, the decoded IR and every
  result. Closed vocabularies (types, ops, outcomes, severities, combining,
  absence semantics, cardinality) stay atoms. Content hashes and the wire
  format are unchanged, and a compiled bundle now equals its decoded copy term
  for term (apart from subjects, which travel as JSON). This replaces the
  AST-34 entries below: `AshRules.Ir.UnseenAtom`,
  `AshRules.Ir.Fact.decode_literal/2` and `AshRules.Ir.Fact.open_name/1` are
  gone. What a downstream maintainer changes:
  - **Inputs keep working.** The DSL (`fact`, `has`, `neg`, `var`),
    `Fact.new/3`, `Var.new/1`, `Predicate.new/4`, `Bundle.new/3` and
    `AshRules.Facts.prepare/2` (so every evaluator and `membership`) accept an
    atom wherever an open name goes, and an atom value for an `:atom` fact, and
    convert them with `Atom.to_string/1`. They also accept strings now. Rule
    modules and fact producers compile and evaluate as before.
  - **Struct fields that were atoms are strings.** `Fact.name`, `Fact.one_of`
    (`[String.t()] | nil`), `Fact.dependencies`, `Predicate.name`, `Var.name`,
    and a predicate's literal value on an `:atom` fact. Match on
    `%Fact{name: "status"}`, not `%Fact{name: :status}`.
  - **Results carry strings.** `Requirement.bindings` maps are keyed by the
    variable name as a string (`[%{"account" => :checking}]`, was
    `[%{account: :checking}]`), and a bound `:atom` value is a string.
    `consumed_facts`, `probed_facts`, `missing_facts` and `Result.missing_facts`
    hold `{subject, "status", "active"}` (was `{subject, :status, :active}`).
    `derived_facts` (`{rule_id, :finding, n}`) and subjects are unchanged.
  - **Working memory is string-keyed.** `AshRules.Facts.triple()` is
    `{term(), String.t(), term()}`; `Facts.t().by_predicate` is keyed by string,
    and `Facts.t().triples` holds the converted triples.
    `Facts.any_fact?/3`, `Facts.with_predicate/2`, `FactSchema.fetch/2` and
    `FactSchema.declares?/2` accept a string or an atom name.
  - **`:atom` facts hold strings.** `Fact.valid_value?/2` and
    `Fact.valid_literal?/2` accept a string for an `:atom` fact and refuse an
    atom (convert first with the new `Fact.cast_value/2`) and `nil` (which used
    to pass as an atom). `Fact.decode_value/2` returns the string for an
    `:atom` fact (was an atom or an `UnseenAtom`), still refusing a string
    outside `one_of`, and converts an atom it is given. Replace
    `Fact.decode_literal/2` with `Fact.decode_value/2`, and drop any handling
    of `UnseenAtom`. `:atom` keeps its name as a type (wire `"atom"`); it now
    means "a symbolic name, held as a string".
  - **Decoder fact types are string-keyed.** `Predicate.from_json/2` and
    `Rule.from_json/2`'s `fact_types` map is keyed by the predicate name as a
    string (`%{"status" => fact}`, was `%{status: fact}`).
  - **`one_of` may constrain `:string` facts.** The DSL and the verifiers
    accept `fact :answer, :string, one_of: ["yes", "no"]`; `one_of` on any
    other non-`:atom` type is still refused, now with the message "one_of
    constrains `:atom` and `:string` facts".
  - **Messages spell names as strings.** Verifier, decoder and working-memory
    refusals inspect names as strings: `predicate "status"`, `variable
    "account"`, `fact "flag" is declared more than once`, `one_of: ["active",
    "suspended"]`, and the hint `fact "nonsense", :type`. Update tests that
    match on `:status`-style text.
  - **The set evaluator compares strings.** `Set.compile/2` converts names and
    an atom literal on an `:atom` fact, so `Set.t().subject` is
    `{:var, String.t()}` and probes carry strings. On the resource path a fact
    table must store an `:atom` fact's value as a string (it had to store the
    atom before, which no string column could match).
  - **Wongi's live engine holds IR triples.** Triples asserted into or
    retracted from `AshRules.Evaluator.Wongi.engine/2`'s engine must use string
    predicate names and string `:atom` values. Its variables are atoms from a
    fixed pool made at compile time; a rule with more than 256 distinct
    variables is refused by the Wongi adapter.
  - **Joins against atom subjects stop matching.** A variable bound to an
    `:atom` fact's value (now a string) and used in a subject position only
    matches string subjects. If facts use atom subjects (`{:customer, ...}`)
    for entities that also appear as `:atom` values, emit string subjects.
  - **Added:** `AshRules.Ir.name/1`, `AshRules.Ir.Fact.normalize/1`,
    `AshRules.Ir.Fact.cast_value/2`, `AshRules.Ir.Predicate.normalize/2`.
    **Removed:** `AshRules.Ir.UnseenAtom`, `AshRules.Ir.Fact.decode_literal/2`,
    `AshRules.Ir.Fact.open_name/1`.

- The IR codec looks its closed vocabularies up by name (AST-34, Iron Law 10).
  Type, cardinality, absence semantics, outcome and combining are found in
  their closed sets, and a predicate name and a `one_of` value resolve against
  the bundle's fact schema, so an unknown string there is refused without
  making an atom. An unknown predicate or a value outside `one_of` is now
  refused while decoding, as a single message naming the rule, instead of by
  the verifiers. An unknown `combining` name is refused instead of decoding as
  `deny_overrides`. Bundles that decoded before decode to the same terms under
  the same content hashes.
- Runtime fact values make no atoms (AST-34, Iron Law 10).
  `AshRules.Ir.Fact.decode_value/2` decodes runtime values only: a string for
  an `:atom` fact with `one_of` resolves to the declared atom or is refused, and
  for an `:atom` fact without `one_of` it becomes the existing atom of that name,
  or else an `AshRules.Ir.UnseenAtom`, where it used to become a new atom.
  Evaluation results are unchanged for every value: an unseen value is present
  with a value no bundle says (so `has` on it does not match, `neg` does, and it
  is never missing), equal unseen values still join, `AshRules.Facts.prepare/2`
  turns it into the atom when one exists by evaluation time, and messages,
  ordering and JSON spell it as its name. Code that reads a decoded value itself
  sees the struct instead of an atom. Bundle admission decodes predicate
  literals through the new `AshRules.Ir.Fact.decode_literal/2`, the only path
  to `open_name/1`; pass the fact entry to `decode_value/2`, not its type, so
  `one_of` is checked.
- Removed: the `Standings.Dispatcher` behaviour and `dispatch/4`.
  `Standings.run` loses its dispatcher argument: `run(query, before,
  after, Dispatcher, opts)` is now `run(query, before, after, opts)`, and a
  call that passed only a dispatcher drops it. It returns the events only.
  Nothing in the package called a dispatcher for you, and nothing downstream
  implemented the behaviour. Migrate by handling the returned `{:ok, events}`
  in your own action (emit an Ash signal or notify from there).

### Bug Fixes:

- `AshRules.Info.bundle/1` refused a rule set module that nothing had loaded yet.
- The Wongi adapter's fixed pool of 256 variable names carries the Iron Law 10
  compile-time marker, so the law's interpolated-atom check passes with
  ash_agent_tools 9140b0dd (AST-193).

- The direct evaluator binds one variable in both positions of a `has` clause
  (`has(var(:s), :mirror, var(:s))`) only when the subject and the value are
  equal, as the Wongi adapter does; it used to take the value's binding.

- A valid outcome no longer decodes as unknown when nothing has loaded
  `AshRules.Outcome` yet.

### Documentation:

- README: the "how it fits" seam diagram, and screenshots from the reference
  integration (findings with explanations, rule-set layers, the evaluation
  audit trail), captured live from the `ash_enterprise` KYC demo.
- `LICENSES/MIT.txt` added alongside the root `LICENSE`, matching the
  first-party package convention; every documentation asset carries its
  `.license` sidecar.

### Features:

- `AshRules.Describe`: a rule or a bundle in plain, translatable sentences: when
  it applies, when it is not met, and what a missing fact does to it.
- Replay (`AshRules.Replay`, #15): re-evaluates recorded evaluations (their
  facts, overall outcome and bundle hash) under a candidate bundle and
  classifies each as `:now_fails`, `:changed`, `:still_passes`, `:unchanged`
  or `:unreproducible`, naming the rules whose outcome changed. A baseline
  run under the recorded bundle must reproduce the recorded outcome before a
  case is compared. A candidate rule that reads a predicate the recorded
  bundle did not declare makes the case `:unreproducible`, never a pass; so
  do missing facts, a missing outcome or bundle hash, and a recorded bundle
  that is not supplied. Pure: it reads only its arguments. Each case also
  answers by gap (`gaps`): the combined outcome of each gap's rules before and
  after, so a second failure shows when the overall outcome was already
  failing, and a rule over a fact nobody recorded leaves the other gaps
  readable.
- Standing queries (`AshRules.Standings`, S1-55): membership-change events
  over a watched set expression — `diff/2` yields one event per subject
  whose three-valued verdict changed (`:entered`, `:left`,
  `:became_unknown`, `:resolved_out`, each carrying its exact `from`/`to`),
  `unknown` never folded into `in` or `out`; `query/3` derives the
  expression's content-hashed identity; `run/4` is the derive-and-diff round
  trip and returns the events for the host to act on (`{:ok, []}` on an empty
  diff).
- The standing-query diff property: against partitions the set-equivalence
  properties already trust, the diff is exactly the per-subject partition
  change, and applying the events reconstructs the after partition exactly.
- Set evaluator (`AshRules.Evaluator.Set`, ADR 0048): IR predicates compiled
  into Ash queries over facts, partitioning subjects `in` / `out` / `unknown`
  — membership is three-valued, `unknown` never folds into either side.
  Runs over in-memory fact triples or any fact resource exposing `subject`,
  `predicate`, `value`; the compiled queries re-verify candidates with the
  IR's strict equality, so set matching is exactly rule matching. Exposed as
  `AshRules.membership/4` and `Set.compile/2` + `Set.membership/3`.
- The equivalence property (`AshRules.SetMembershipPropertyTest`): for
  randomly generated predicates and fact sets — empty and single-fact sets
  included — set membership equals the direct evaluator's per-subject
  outcome, on the facts path and on the compiled-query resource path.
- Serializable rule IR (`AshRules.Ir`): rules, fact schemas and bundles as plain
  data with a validated JSON codec and a SHA-256 content hash over canonical
  JSON.
- Outcome lattice (`AshRules.Outcome`): `compliant`, `noncompliant`,
  `not_applicable`, `unknown`, `error` — `unknown` and `error` never collapse to
  `compliant`.
- XACML-derived combining algorithms (`AshRules.Combining`): `deny_overrides`
  (default), `permit_overrides`, `first_applicable`, `only_one_applicable`,
  each covered by full truth tables.
- Spark DSL (`use AshRules`) compiling to the IR, exposed as `__bundle__` and
  `__rules__`, with compile-time verifiers for unknown predicates, type
  mismatches, unbound variables, missing outcomes/severities and missing
  combining metadata.
- `AshRules.Evaluator` behaviour with two adapters: `AshRules.Evaluator.Direct`
  (pure Elixir, deterministic, no dependencies) and `AshRules.Evaluator.Wongi`
  (compiles the IR to Wongi.Engine rules; only compiled when the optional
  dependency is present, `{:error, :wongi_not_available}` otherwise).
